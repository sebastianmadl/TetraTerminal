import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/services/app_update.dart';

Release _release(String tag, List<String> files, {String body = ''}) => Release.fromJson({
      'tag_name': tag,
      'html_url': 'https://github.com/$updateRepo/releases/tag/$tag',
      'body': body,
      'assets': [
        for (final f in files) {'name': f, 'browser_download_url': 'https://example.invalid/$f', 'size': 1000},
      ],
    });

void main() {
  group('installed build', () {
    test('split APKs carry ABI code * 1000 + build number (Flutter), so they map to their own file', () {
      expect(installedKind(versionCode: 12, poc: false), ApkKind.universal);
      expect(installedKind(versionCode: 1012, poc: false), ApkKind.arm32);
      expect(installedKind(versionCode: 2012, poc: false), ApkKind.arm64);
    });

    test('the PoC build (with the key service) always stays on the PoC file', () {
      expect(installedKind(versionCode: 12, poc: true), ApkKind.poc);
    });

    test('an x86_64 split build has no release file', () {
      expect(installedKind(versionCode: 4012, poc: false), isNull);
    });
  });

  test('the automatic check runs at every app start; back from the background only every 12 hours', () {
    final now = DateTime(2026, 12, 6, 15);
    final justNow = now.subtract(const Duration(minutes: 1));
    expect(checkIsDue(appStart: true, last: justNow, now: now), isTrue);
    expect(checkIsDue(appStart: true, last: null, now: now), isTrue);
    expect(checkIsDue(appStart: false, last: justNow, now: now), isFalse);
    expect(checkIsDue(appStart: false, last: now.subtract(const Duration(hours: 11, minutes: 59)), now: now), isFalse);
    expect(checkIsDue(appStart: false, last: now.subtract(const Duration(hours: 12)), now: now), isTrue);
    expect(checkIsDue(appStart: false, last: null, now: now), isTrue);
  });

  group('versions', () {
    test('compares major, minor and patch as numbers', () {
      expect(isNewer('1.6.9', '1.6.8'), isTrue);
      expect(isNewer('1.6.10', '1.6.9'), isTrue);
      expect(isNewer('1.7.0', '1.6.12'), isTrue);
      expect(isNewer('2.0.0', '1.99.99'), isTrue);
      expect(isNewer('1.6.8', '1.6.8'), isFalse);
      expect(isNewer('1.6.7', '1.6.8'), isFalse);
      expect(isNewer('v1.6.9', '1.6.8'), isTrue);
    });

    test('a release is later than its pre-release, garbage is never newer', () {
      expect(isNewer('1.7.0', '1.7.0-beta.1'), isTrue);
      expect(isNewer('1.7.0-beta.1', '1.7.0'), isFalse);
      expect(isNewer('latest', '1.6.8'), isFalse);
    });
  });

  group('release', () {
    const files = [
      'SHA256SUMS.txt',
      'TetraTerminal-1.6.9-android-arm32.apk',
      'TetraTerminal-1.6.9-android-arm64.apk',
      'TetraTerminal-1.6.9-android-poc.apk',
      'TetraTerminal-1.6.9-android-universal.apk',
      'TetraTerminal-1.6.9-ios-unsigned.ipa',
    ];

    test('picks the APK of the installed kind', () {
      final r = _release('v1.6.9', files);
      expect(r.version, '1.6.9');
      expect(r.apkFor(ApkKind.poc)!.name, 'TetraTerminal-1.6.9-android-poc.apk');
      expect(r.apkFor(ApkKind.arm64)!.name, 'TetraTerminal-1.6.9-android-arm64.apk');
      expect(r.apkFor(ApkKind.arm32)!.name, 'TetraTerminal-1.6.9-android-arm32.apk');
      expect(r.apkFor(ApkKind.universal)!.name, 'TetraTerminal-1.6.9-android-universal.apk');
      expect(r.checksums!.name, 'SHA256SUMS.txt');
    });

    test('a release without the matching file offers nothing', () {
      expect(_release('v1.6.9', ['TetraTerminal-1.6.9-ios-unsigned.ipa']).apkFor(ApkKind.poc), isNull);
    });

    test('checksum lookup reads sha256sum output', () {
      final a = 'a' * 64, b = 'B' * 64;
      final sums = '$a  TetraTerminal-1.6.9-android-arm64.apk\n$b *TetraTerminal-1.6.9-android-poc.apk\n';
      expect(checksumOf(sums, 'TetraTerminal-1.6.9-android-arm64.apk'), a);
      expect(checksumOf(sums, 'TetraTerminal-1.6.9-android-poc.apk'), 'b' * 64);
      expect(checksumOf(sums, 'TetraTerminal-1.6.9-android-arm32.apk'), isNull);
    });

    test('shows only the changelog part of the release text', () {
      const body = '## Which file do I need?\n\n| File | For |\n\n### Android\nDownload …\n\n'
          '## What is new in 1.6.9\n\n- Update reminder on Android.\n- Fix.\n\n'
          'All versions: [CHANGELOG.md](https://github.com/x/y/blob/main/CHANGELOG.md)\n';
      expect(_release('v1.6.9', files, body: body).changes, '- Update reminder on Android.\n- Fix.');
      expect(_release('v1.6.9', files, body: '## Which file do I need?\n').changes, '');
    });
  });
}
