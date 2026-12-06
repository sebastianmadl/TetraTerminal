import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_update/app_update.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:poc_ptt/poc_ptt.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'version.dart';

/// The repository whose GitHub Releases carry the APKs (see release.yml).
const updateRepo = 'sebastianmadl/TetraTerminal';

/// How often the app looks for a new release by itself.
const updateCheckEvery = Duration(hours: 12);

/// Whether the automatic check runs now: always when the app starts, and
/// while it keeps running (back from the background) once [updateCheckEvery]
/// has passed since the last check.
bool checkIsDue({required bool appStart, required DateTime? last, required DateTime now}) =>
    appStart || last == null || now.difference(last) >= updateCheckEvery;

/// The Android builds that release.yml publishes. Android only installs an
/// update over the same kind: the split APKs carry a larger versionCode
/// (Flutter: ABI code * 1000 + build number), and only the PoC build has the
/// key service.
enum ApkKind { universal, arm64, arm32, poc }

/// Which release file updates the installed app, from its versionCode and
/// whether it is the PoC build. Null: no matching file is published (an
/// x86_64 split build).
ApkKind? installedKind({required int versionCode, required bool poc}) {
  if (poc) return ApkKind.poc;
  return switch (versionCode ~/ 1000) {
    0 => ApkKind.universal,
    1 => ApkKind.arm32,
    2 => ApkKind.arm64,
    _ => null,
  };
}

/// File name ending of [kind] in a release (TetraTerminal-1.6.9-android-arm64.apk).
String assetSuffix(ApkKind kind) => '-android-${kind.name}.apk';

/// Shown to the user, e.g. "Phone version · arm64".
String kindLabel(ApkKind? kind) => switch (kind) {
      ApkKind.poc => 'PoC radio version',
      ApkKind.arm64 => 'Phone version · arm64',
      ApkKind.arm32 => 'Phone version · 32-bit',
      ApkKind.universal => 'Phone version · universal',
      null => 'Test build',
    };

/// Semantic version as (major, minor, patch, pre-release).
(int, int, int, String)? parseVersion(String v) {
  final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?').firstMatch(v.trim());
  if (m == null) return null;
  return (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), m[4] ?? '');
}

/// True when [candidate] is a later version than [installed].
bool isNewer(String candidate, String installed) {
  final a = parseVersion(candidate), b = parseVersion(installed);
  if (a == null || b == null) return false;
  for (final (x, y) in [(a.$1, b.$1), (a.$2, b.$2), (a.$3, b.$3)]) {
    if (x != y) return x > y;
  }
  // 1.7.0 is later than 1.7.0-beta; two pre-releases compare as text.
  if (a.$4 == b.$4) return false;
  if (a.$4.isEmpty) return true;
  if (b.$4.isEmpty) return false;
  return a.$4.compareTo(b.$4) > 0;
}

class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size);
  final String name;
  final String url;
  final int size;
}

/// A GitHub Release, as far as the update needs it.
class Release {
  const Release({required this.version, required this.page, required this.notes, required this.assets});
  final String version;
  final String page;
  final String notes;
  final List<ReleaseAsset> assets;

  factory Release.fromJson(Map<String, dynamic> j) => Release(
        version: '${j['tag_name'] ?? ''}'.replaceFirst(RegExp('^v'), ''),
        page: '${j['html_url'] ?? 'https://github.com/$updateRepo/releases'}',
        notes: '${j['body'] ?? ''}',
        assets: [
          for (final a in (j['assets'] as List? ?? const []))
            if (a is Map) ReleaseAsset('${a['name']}', '${a['browser_download_url']}', (a['size'] as num?)?.toInt() ?? 0),
        ],
      );

  ReleaseAsset? apkFor(ApkKind kind) {
    for (final a in assets) {
      if (a.name.endsWith(assetSuffix(kind))) return a;
    }
    return null;
  }

  ReleaseAsset? get checksums {
    for (final a in assets) {
      if (a.name == 'SHA256SUMS.txt') return a;
    }
    return null;
  }

  /// The "What is new" part of the release text (release_notes.py), without
  /// the install guide.
  String get changes {
    final m = RegExp(r'^## What is new[^\n]*\n(.*?)(?=^## |^All versions:|\Z)', multiLine: true, dotAll: true).firstMatch(notes);
    return (m?[1] ?? '').trim();
  }
}

/// SHA-256 of [file] from a SHA256SUMS.txt (`<hash>  <name>` per line).
String? checksumOf(String sums, String file) {
  for (final line in const LineSplitter().convert(sums)) {
    final m = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
    if (m != null && m[2]!.trim() == file) return m[1]!.toLowerCase();
  }
  return null;
}

enum UpdateState { idle, checking, upToDate, available, downloading, installing, failed }

/// Android: looks for a newer GitHub Release, downloads the APK that fits the
/// installed build (phone universal / arm64 / arm32 or PoC), checks it
/// against SHA256SUMS.txt and hands it to the system installer.
class AppUpdater extends ChangeNotifier {
  AppUpdater._();
  static final instance = AppUpdater._();

  static bool get supported => !kIsWeb && Platform.isAndroid;

  UpdateState state = UpdateState.idle;
  Release? latest;
  BuildInfo? build;
  ApkKind? kind;
  double? progress;
  String? error;
  bool auto = true;
  DateTime? lastCheck;
  String? skipped;
  bool _loaded = false;

  String get installedVersion => (build?.versionName.isNotEmpty ?? false) ? build!.versionName : appVersion;
  bool get busy => state == UpdateState.checking || state == UpdateState.downloading;
  bool get hasUpdate => latest != null && isNewer(latest!.version, installedVersion);

  Future<void> load() async {
    if (_loaded || !supported) return;
    _loaded = true;
    final p = await SharedPreferences.getInstance();
    auto = p.getBool('update.auto') ?? true;
    final t = p.getInt('update.lastCheck');
    lastCheck = t == null ? null : DateTime.fromMillisecondsSinceEpoch(t);
    skipped = p.getString('update.skipped');
    try {
      build = await AppUpdatePlatform.info();
      kind = installedKind(versionCode: build!.versionCode, poc: await PocPtt.keyServiceAvailable());
    } catch (e) {
      error = '$e';
    }
    unawaited(_cleanDownloads());
    notifyListeners();
  }

  /// Reads the build info again (e.g. after the user allowed installs).
  Future<BuildInfo?> refreshBuild() async {
    build = await AppUpdatePlatform.info();
    return build;
  }

  /// Opens Android's "Install unknown apps" page for this app.
  Future<void> allowInstall() => AppUpdatePlatform.allowInstall();

  Future<void> setAuto(bool on) async {
    auto = on;
    notifyListeners();
    (await SharedPreferences.getInstance()).setBool('update.auto', on);
  }

  /// Automatic check. At every app start ([appStart]); back from the
  /// background at most every [updateCheckEvery]. Returns the release to
  /// remind about, or null.
  Future<Release?> due({bool appStart = false}) async {
    if (!supported) return null;
    await load();
    if (!auto || busy) return null;
    if (!checkIsDue(appStart: appStart, last: lastCheck, now: DateTime.now())) return null;
    await check();
    final r = latest;
    if (r == null || !hasUpdate || r.version == skipped || kind == null) return null;
    return r;
  }

  /// Asks GitHub for the newest release (pre-releases and drafts are left out).
  Future<void> check() async {
    await load();
    state = UpdateState.checking;
    error = null;
    notifyListeners();
    try {
      final j = jsonDecode(await _get('https://api.github.com/repos/$updateRepo/releases/latest'));
      latest = Release.fromJson(j as Map<String, dynamic>);
      lastCheck = DateTime.now();
      (await SharedPreferences.getInstance()).setInt('update.lastCheck', lastCheck!.millisecondsSinceEpoch);
      state = hasUpdate ? UpdateState.available : UpdateState.upToDate;
    } catch (e) {
      error = '$e';
      state = UpdateState.failed;
    }
    notifyListeners();
  }

  /// "Skip this version": no reminder until a later one comes out.
  Future<void> skip(String version) async {
    skipped = version;
    (await SharedPreferences.getInstance()).setString('update.skipped', version);
  }

  /// Downloads and installs the update. Returns false when Android must
  /// first allow installs from this app (the settings page is opened).
  Future<bool> install() async {
    final r = latest, k = kind;
    if (r == null || k == null) return true;
    final info = await AppUpdatePlatform.info();
    if (!info.canInstall) {
      await AppUpdatePlatform.allowInstall();
      return false;
    }
    final asset = r.apkFor(k);
    if (asset == null) {
      error = 'No ${assetSuffix(k).substring(1)} in release ${r.version}';
      state = UpdateState.failed;
      notifyListeners();
      return true;
    }
    state = UpdateState.downloading;
    progress = 0;
    error = null;
    notifyListeners();
    try {
      final sums = r.checksums == null ? null : await _get(r.checksums!.url);
      final want = sums == null ? null : checksumOf(sums, asset.name);
      if (want == null) throw 'No checksum for ${asset.name}';
      final file = await _download(asset, (p) {
        progress = p;
        notifyListeners();
      });
      final got = (await sha256.bind(file.openRead()).first).toString();
      if (got != want) {
        await file.delete();
        throw 'Checksum mismatch, download discarded';
      }
      state = UpdateState.installing;
      notifyListeners();
      await AppUpdatePlatform.install(file.path);
    } catch (e) {
      error = '$e';
      state = UpdateState.failed;
      notifyListeners();
    }
    return true;
  }

  Future<Directory> _dir() async => Directory('${(await getTemporaryDirectory()).path}/updates');

  /// Old downloads go once the app runs again (after the update or a cancel).
  Future<void> _cleanDownloads() async {
    try {
      final d = await _dir();
      if (await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }

  HttpClient _client() => HttpClient()
    ..userAgent = userAgent
    ..connectionTimeout = const Duration(seconds: 15);

  Future<String> _get(String url) async {
    final client = _client();
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final res = await req.close().timeout(const Duration(seconds: 20));
      final body = await res.transform(utf8.decoder).join();
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      return body;
    } finally {
      client.close();
    }
  }

  Future<File> _download(ReleaseAsset asset, void Function(double) onProgress) async {
    final dir = await _dir();
    await dir.create(recursive: true);
    final file = File('${dir.path}/${asset.name}');
    final client = _client();
    try {
      final res = await (await client.getUrl(Uri.parse(asset.url))).close();
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final total = res.contentLength > 0 ? res.contentLength : asset.size;
      final sink = file.openWrite();
      var got = 0;
      await for (final chunk in res) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress(got / total);
      }
      await sink.close();
      return file;
    } finally {
      client.close();
    }
  }
}
