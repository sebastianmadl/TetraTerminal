import 'dart:convert';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Talkgroup {
  Talkgroup(this.gssi, this.name, {this.scan = true, this.mcc = 0, this.mnc = 0, this.dgna = false, this.dgnaMode = 0, this.scanPriority = scanNormal});
  final int gssi;
  String name;

  /// Scanned groups are affiliated, so their calls are heard. The selected
  /// group is always affiliated.
  bool scan;

  /// Scan priority: a call on a group with a higher one is heard first and
  /// takes over from a lower one (same call priority; emergency still wins).
  /// The selected group always counts as high.
  int scanPriority;
  static const scanLow = 0, scanNormal = 1, scanHigh = 2;

  /// Multi Network: the group's network. 0/0 = the terminal's home network.
  int mcc;
  int mnc;
  bool get otherNetwork => mcc != 0 || mnc != 0;

  /// Given by the server per DGNA (Basestation mode); taken away the same way.
  bool dgna;

  /// SS-DGNA attachment mode as the server sent it, reported back unchanged.
  int dgnaMode;

  Map<String, dynamic> toJson() => {
        'gssi': gssi,
        'name': name,
        'scan': scan,
        if (otherNetwork) 'mcc': mcc,
        if (otherNetwork) 'mnc': mnc,
        if (dgna) 'dgna': true,
        if (dgna) 'dgnaMode': dgnaMode,
        if (scanPriority != scanNormal) 'scanPriority': scanPriority,
      };
  static Talkgroup fromJson(Map<String, dynamic> j) => Talkgroup(j['gssi'] as int, j['name'] as String,
      scan: j['scan'] as bool? ?? true, mcc: j['mcc'] as int? ?? 0, mnc: j['mnc'] as int? ?? 0, dgna: j['dgna'] as bool? ?? false, dgnaMode: j['dgnaMode'] as int? ?? 0, scanPriority: (j['scanPriority'] as int? ?? scanNormal).clamp(scanLow, scanHigh));
}

/// Where passwords live: iOS Keychain / Android Keystore in the app, one
/// entry per connection profile. Replaceable in tests (the plugin has no test
/// implementation).
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class KeychainSecretStore implements SecretStore {
  final _storage = const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// One server login: where to connect, as whom, and that server's groups.
class ConnectionProfile {
  ConnectionProfile({
    required this.id,
    this.label = '',
    this.serverUrl = '',
    this.username = '',
    this.password = '',
    this.issi = 0,
    this.name = '',
    this.insecureTls = false,
    this.basestation = false,
    this.controlUrl = '',
    this.controlTls = false,
    this.controlUsername = '',
    this.controlPassword = '',
    this.homeMcc = 0,
    this.homeMnc = 0,
    this.externalPrefix = '',
    this.userAgent = '',
    List<Talkgroup>? talkgroups,
    this.selectedGssi,
  }) : talkgroups = talkgroups ?? [];

  final String id;
  /// Shown in the list; empty = the server's host name.
  String label;
  String serverUrl;
  String username;
  /// Kept in the keychain, never in the preferences.
  String password;
  int issi;
  /// Talker name (SS-TPI mnemonic).
  String name;
  bool insecureTls;

  /// Log in as a Basestation (like FlowStation) instead of a Terminal. For a
  /// server whose operator lets this app in as a station.
  bool basestation;

  /// Basestation control channel (DGNA), only in Basestation mode: host or
  /// host:port, empty = the Brew host on port 9002.
  String controlUrl;
  bool controlTls;

  /// Login of `[control.users]`; empty = the Brew login.
  String controlUsername;

  /// Kept in the keychain; empty = the Brew password.
  String controlPassword;

  /// Multi Network (used only when the server offers `mni`): home network of
  /// this terminal. 0/0 = the server's own network.
  int homeMcc;
  int homeMnc;

  /// Digits the server's SIP route expects before an outside number (e.g. "9"). Empty = none.
  String externalPrefix;

  /// Optional `User-Agent` override, for testing against your own server (e.g.
  /// a User-Agent allow/deny list). Empty = the normal `TetraTerminal/<ver>`.
  String userAgent;

  List<Talkgroup> talkgroups;
  int? selectedGssi;

  /// Talkgroup the SOS emergency call goes to; null = the selected one.
  int? sosGssi;

  String get secretKey => 'brew.password.$id';
  String get controlSecretKey => 'brew.control.$id';

  String get displayName {
    if (label.trim().isNotEmpty) return label.trim();
    final host = Uri.tryParse(serverUrl.contains('://') ? serverUrl : 'http://$serverUrl')?.host ?? '';
    return host.isNotEmpty ? host : 'New connection';
  }

  bool get isConfigured => issi > 0 && serverUrl.isNotEmpty && username.isNotEmpty;

  ConnectionProfile copy({String? id}) => ConnectionProfile.fromJson(toJson(), id: id)
    ..password = password
    ..controlPassword = controlPassword;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'serverUrl': serverUrl,
        'username': username,
        'issi': issi,
        'name': name,
        'insecureTls': insecureTls,
        'basestation': basestation,
        'controlUrl': controlUrl,
        'controlTls': controlTls,
        'controlUsername': controlUsername,
        'homeMcc': homeMcc,
        'homeMnc': homeMnc,
        'externalPrefix': externalPrefix,
        'userAgent': userAgent,
        'talkgroups': talkgroups.map((t) => t.toJson()).toList(),
        'selectedGssi': selectedGssi,
        'sosGssi': sosGssi,
      };

  static ConnectionProfile fromJson(Map<String, dynamic> j, {String? id}) => ConnectionProfile(
        id: id ?? j['id'] as String? ?? 'p1',
        label: j['label'] ?? '',
        serverUrl: j['serverUrl'] ?? '',
        username: j['username'] ?? '',
        issi: j['issi'] ?? 0,
        name: j['name'] ?? '',
        insecureTls: j['insecureTls'] ?? false,
        basestation: j['basestation'] ?? false,
        controlUrl: j['controlUrl'] ?? '',
        controlTls: j['controlTls'] ?? false,
        controlUsername: j['controlUsername'] ?? '',
        homeMcc: j['homeMcc'] ?? 0,
        homeMnc: j['homeMnc'] ?? 0,
        externalPrefix: j['externalPrefix'] ?? '',
        userAgent: j['userAgent'] ?? '',
        talkgroups: ((j['talkgroups'] as List?) ?? []).map((e) => Talkgroup.fromJson(e as Map<String, dynamic>)).toList(),
        selectedGssi: j['selectedGssi'],
      )..sosGssi = j['sosGssi'];
}

class Settings {
  /// Set by tests; the app uses the platform keychain.
  static SecretStore secrets = KeychainSecretStore();

  /// Connection profiles; [active] is the one in use.
  List<ConnectionProfile> profiles = [ConnectionProfile(id: 'p1', serverUrl: 'https://brew.example.org/brew')];
  String activeId = 'p1';
  ConnectionProfile get active => profiles.firstWhere((p) => p.id == activeId, orElse: () => profiles.first);

  // The active profile's fields (the rest of the app reads these).
  String get serverUrl => active.serverUrl;
  set serverUrl(String v) => active.serverUrl = v;
  String get username => active.username;
  set username(String v) => active.username = v;
  String get password => active.password;
  set password(String v) => active.password = v;
  int get issi => active.issi;
  set issi(int v) => active.issi = v;
  String get name => active.name;
  set name(String v) => active.name = v;
  bool get insecureTls => active.insecureTls;
  set insecureTls(bool v) => active.insecureTls = v;
  /// The Basestation login mode is hidden: it does not get past the login on
  /// the server yet. The code stays; set this to bring the mode back.
  static bool basestationModeAvailable = false;
  bool get basestation => basestationModeAvailable && active.basestation;
  int get homeMcc => active.homeMcc;
  set homeMcc(int v) => active.homeMcc = v;
  int get homeMnc => active.homeMnc;
  set homeMnc(int v) => active.homeMnc = v;
  String get externalPrefix => active.externalPrefix;
  set externalPrefix(String v) => active.externalPrefix = v;
  List<Talkgroup> get talkgroups => active.talkgroups;
  set talkgroups(List<Talkgroup> v) => active.talkgroups = v;
  int? get selectedGssi => active.selectedGssi;
  set selectedGssi(int? v) => active.selectedGssi = v;
  int? get sosGssi => active.sosGssi;
  set sosGssi(int? v) => active.sosGssi = v;

  int defaultPriority = 1;
  bool allowPreemption = true;

  /// Call priority of the SOS transmission (12..15; 15 = emergency call).
  int sosPriority = 15;

  /// How long the SOS button or key is held to switch the emergency mode, in
  /// ms: 500..5000 in steps of 500.
  int sosPressMs = 2000;
  static int validSosPress(Object? v) => v is int ? (v.clamp(500, 5000) / 500).round() * 500 : 2000;
  static const sosPriorities = [12, 13, 14, 15];

  /// Microphone trim in dB on top of the built-in level (-12..+12).
  double micGainDb = 0;
  /// Microphone level: automatic, or manual with [micGainDb] alone.
  bool micAuto = true;

  /// Diagnostics: save each transmission's microphone audio as WAV files.
  bool txCapture = false;

  /// Replay: how many received group transmissions are kept to hear again
  /// (0 = off, up to 10). Memory only.
  int replayCount = 0;

  /// Suppress background noise in own transmissions.
  bool noiseSuppression = false;

  /// Bring received speech to one level.
  bool rxLevel = true;

  /// Extra receive gain in dB (0..18), on top of the device volume.
  double rxGainDb = 0;

  /// Level the receive level control aims for, dB below full scale (rms).
  double rxTargetDb = -21;

  /// Highest receive peak, dB below full scale.
  double rxMaxDb = -3;

  /// Scan mode: also hear the groups marked for scanning. Off: only the selected group.
  bool scanMode = true;
  /// Scan: seconds the radio stays on a scanned group after its call ended (0 = not at all).
  int scanHoldSeconds = 15;

  /// Transmit buffer in ms (180..1020, default 240): voice held before sending starts.
  int txBufferMs = 240;

  /// Keep running in the background (hear calls with the screen locked).
  bool backgroundAudio = true;

  /// Loudspeaker (true) or earpiece / phone mode (false); headsets always win.
  bool speakerOut = true;
  /// 'system', 'en' or 'de'; null until the user was asked on the first start.
  String? language;
  /// The app asks on the first start (language, key service); off in tests.
  static bool firstStartPrompts = false;
  /// 'system', 'light' or 'dark'.
  String appearance = 'system';
  /// iOS: show the radio on the Lock Screen and in the Dynamic Island.
  bool liveActivity = true;
  /// Incoming private calls ring like a phone call, also on the lock screen.
  bool ringIncoming = true;

  /// Tone and notification for a received text message (SDS).
  bool messageAlert = true;

  /// Message, status and in-app ring tones go out like the radio audio (media
  /// volume, also in silent mode) instead of as notification sounds.
  bool alertsOverMedia = false;
  /// Answer a status sent to us with 0xFE00 "acknowledged" (status-msg).
  /// On by default since 1.9.1 (Sebastian 2026-12-07); stored under a new
  /// key so installs of 1.9.0 get the new default.
  bool statusAutoAck = true;
  /// Android: the chosen ring tone (content URI) and its name; null = the phone's ring tone.
  String? ringtoneUri;
  String? ringtoneName;
  /// PTT button: false = hold to talk, true = tap to start and tap to stop.
  bool pttToggle = false;
  /// Tap-to-talk (toggle mode) stops by itself
  /// after this many seconds; 0 = off.
  int pttAutoStopSeconds = 60;

  // LIP
  bool lipEnabled = false;
  int lipDestination = 0;
  int lipIntervalSeconds = 60;
  bool lipOnPtt = true;

  /// Send a position report right before every text message, so a service
  /// that answers by position (weather, nearest repeater) knows where we are.
  bool lipOnMessage = true;

  // Bluetooth PTT headset (Savox BTH-101)
  bool headsetEnabled = false;
  /// MAC like 00:15:BE:0F:12:26; empty = first paired "Savox…" device.
  String headsetAddress = '';

  // Hardware PTT of Android PoC radios (key code and/or radio broadcast)
  bool pocPttEnabled = false;

  /// Status LED of a PoC radio shows the radio's state (blink codes like a
  /// TETRA hand-held, see [TerminalModel.ledSignal]). On by default.
  bool pocLed = true;

  /// Seconds between two flashes while online and idle. The default is the
  /// rhythm of a Motorola MTP6650, measured from Sebastian's video
  /// (2026-12-09): a flash every 2.0 s; the others are 3, 5, 10 and 30 s.
  double pocLedIdleSeconds = ledIdleDefault;
  static const ledIdleDefault = 2.0;
  static const ledIdleChoices = [2.0, 3.0, 5.0, 10.0, 30.0];

  /// A stored interval snapped to the nearest choice (1.9.5 stored whole
  /// seconds, 1.9.6 anything from 0.2 to 30).
  static double validLedIdle(num? v) {
    if (v == null || v.isNaN) return ledIdleDefault;
    var best = ledIdleDefault;
    for (final c in ledIdleChoices) {
      if ((c - v).abs() < (best - v).abs()) best = c;
    }
    return best;
  }
  /// Device profile ([PocProfile.id]); 'custom' uses the fields below.
  String pocProfile = PocProfile.hyteraP60.id;
  bool get pocCustom => pocProfile == PocProfile.customId;

  /// Switches the device profile. The custom fields start with the values of
  /// the profile left behind, so only the differences need changing.
  void setPocProfile(String id) {
    if (id == PocProfile.customId && pocPttKeyCode == 0 && pocPttDownAction.isEmpty && knobNextKey == 0 && knobPrevKey == 0) {
      final from = PocProfile.byId(pocProfile) ?? PocProfile.hyteraP60;
      pocPttKeyCode = from.pttKey;
      pocPttDownAction = from.pttDownAction;
      knobNextKey = from.knobNextKey;
      knobPrevKey = from.knobPrevKey;
      pocSosKeyCode = from.sosKey;
    }
    pocProfile = id;
  }
  /// Android key code; 0 = none.
  int pocPttKeyCode = 0;
  /// Broadcast the radio sends on PTT press; release is derived ("down" -> "up").
  String pocPttDownAction = '';
  /// Bring the app to the front (and over the lock screen) on PTT.
  bool pocPttWake = false;
  /// Rotary knob key codes (next / previous talkgroup); 0 = none.
  int knobNextKey = 0;
  int knobPrevKey = 0;
  /// On a radio whose knob is the volume knob ([PocProfile.knobIsVolume]):
  /// the knob changes talkgroups instead. Off by default, so the volume stays.
  /// With a toggle key ([PocProfile.knobToggleKey]) this is only the mode the
  /// knob starts in: the key switches it at any time.
  bool knobForGroups = false;
  /// The knob switch (volume / talkgroups) answers with beeps instead of
  /// speech: 1 = volume, 2 = talkgroups. On by default: the PDC680 speaks
  /// with a Chinese voice (DK7TD).
  bool knobModeBeeps = true;

  /// The key codes handed to the PoC plugin. A custom profile passes its own;
  /// a radio the plugin knows ([PocProfile.builtIn]) passes none; any other
  /// profile passes its codes. A volume knob ([PocProfile.knobIsVolume]) with
  /// a toggle key is always passed with that key, [knobVolume] saying which
  /// mode it starts in; without a toggle key only while it changes groups.
  /// [callApi] and [pocAudio] come from the profile ([PocProfile.callApi],
  /// [PocProfile.pocAudio]); a custom profile uses neither.
  ({int ptt, String downAction, int knobNext, int knobPrev, int sos, bool sosLong, int knobToggle, bool knobVolume, bool callApi, bool pocAudio}) get pocKeys {
    if (pocCustom) {
      return (ptt: pocPttKeyCode, downAction: pocPttDownAction, knobNext: knobNextKey, knobPrev: knobPrevKey, sos: pocSosKeyCode, sosLong: false, knobToggle: 0, knobVolume: false, callApi: false, pocAudio: false);
    }
    final p = PocProfile.byId(pocProfile) ?? PocProfile.hyteraP60;
    if (p.builtIn) return (ptt: 0, downAction: '', knobNext: 0, knobPrev: 0, sos: 0, sosLong: false, knobToggle: 0, knobVolume: false, callApi: p.callApi, pocAudio: p.pocAudio);
    final toggle = p.knobIsVolume ? p.knobToggleKey : 0;
    final knob = !p.knobIsVolume || knobForGroups || toggle != 0;
    return (
      ptt: p.pttKey,
      downAction: p.pttDownAction,
      knobNext: knob ? p.knobNextKey : 0,
      knobPrev: knob ? p.knobPrevKey : 0,
      sos: p.sosKey,
      sosLong: p.sosLongPress,
      knobToggle: toggle,
      knobVolume: toggle != 0 && !knobForGroups,
      callApi: p.callApi,
      pocAudio: p.pocAudio,
    );
  }
  /// The radio's SOS key switches the emergency mode (held for [sosPressMs]).
  bool sosKeyEnabled = true;
  /// Android key code of the SOS key in a custom profile; 0 = none.
  int pocSosKeyCode = 0;
  /// Android: the on-screen PTT button (off on radios with a hardware PTT).
  bool showPttButton = true;
  /// The round SOS and loudspeaker buttons next to the PTT.
  bool showSosButton = true;
  bool showSpeakerButton = true;

  /// Speak the talkgroup name when the knob changes it (device language).
  bool announceGroup = true;

  bool get isConfigured => active.isConfigured;

  List<int> get affiliatedGroups => talkgroups.where((t) => (scanMode && t.scan) || t.gssi == selectedGssi).map((t) => t.gssi).toList();

  /// Groups whose network differs from the home network.
  List<Talkgroup> get groupsOfOtherNetworks => talkgroups.where((t) => t.otherNetwork && !(t.mcc == homeMcc && t.mnc == homeMnc)).toList();

  /// A new, unused profile id.
  String newProfileId() {
    var n = profiles.length + 1;
    while (profiles.any((p) => p.id == 'p$n')) {
      n++;
    }
    return 'p$n';
  }

  /// Removes a profile and its password. The last profile stays.
  Future<void> removeProfile(ConnectionProfile p) async {
    if (profiles.length <= 1) return;
    profiles.remove(p);
    if (activeId == p.id) activeId = profiles.first.id;
    try {
      await secrets.delete(p.secretKey);
      await secrets.delete(p.controlSecretKey);
    } catch (_) {}
  }

  static const _key = 'settings.v1';

  /// An Android device with a small screen (PoC radios such as the Hytera
  /// P60, 3.5 inch): lower than the compact layout's limit. Replaceable in tests.
  static bool Function() isPocDevice = () {
    if (defaultTargetPlatform != TargetPlatform.android) return false;
    final v = PlatformDispatcher.instance.views.firstOrNull;
    return v != null && v.physicalSize.height / v.devicePixelRatio < pocScreenHeight;
  };

  /// Logical screen height under which an Android device counts as a PoC radio
  /// (the same limit as the compact layout).
  static const pocScreenHeight = 700.0;

  /// PoC radio: the question to switch on the background key service was asked.
  bool keyServiceAsked = false;

  /// First start on a PoC radio with the hardware keys in use: ask once to
  /// switch on the background key service ([enabled] = it already is).
  bool shouldAskKeyService({required bool enabled}) => pocPttEnabled && !keyServiceAsked && !enabled && isPocDevice();

  /// Defaults for a PoC radio: hardware PTT instead of the on-screen buttons,
  /// and audio set for its loudspeaker and microphone.
  void applyPocDefaults() {
    pocPttEnabled = true;
    showPttButton = false;
    showSosButton = false;
    showSpeakerButton = false;
    rxLevel = true;
    rxTargetDb = -13;
    rxMaxDb = -8;
    noiseSuppression = true;
  }

  static Future<Settings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final s = Settings();
    final raw = prefs.getString(_key);
    if (raw == null) {
      // First start on a PoC radio: set up for its hardware keys and small screen.
      if (isPocDevice()) s.applyPocDefaults();
      return s;
    }
    final j = jsonDecode(raw) as Map<String, dynamic>;
    s
      ..defaultPriority = j['defaultPriority'] ?? 1
      ..allowPreemption = j['allowPreemption'] ?? true
      ..micGainDb = (j['micGainDb'] as num?)?.toDouble() ?? 0
      ..micAuto = j['micAuto'] ?? true
      ..txCapture = j['txCapture'] ?? false
      ..replayCount = ((j['replayCount'] ?? 0) as int).clamp(0, 10)
      ..noiseSuppression = j['noiseSuppression'] ?? false
      ..rxLevel = j['rxLevel'] ?? true
      ..rxGainDb = (j['rxGainDb'] as num?)?.toDouble() ?? 0
      ..rxTargetDb = (j['rxTargetDb'] as num?)?.toDouble() ?? -21
      ..rxMaxDb = (j['rxMaxDb'] as num?)?.toDouble() ?? -3
      ..scanMode = j['scanMode'] ?? true
      ..scanHoldSeconds = j['scanHangSeconds'] ?? 15
      ..txBufferMs = ((j['txBufferMs'] ?? 240) as int).clamp(180, 1020)
      ..backgroundAudio = j['backgroundAudio'] ?? true
      ..speakerOut = j['speakerOut'] ?? true
      ..appearance = j['appearance'] ?? 'system'
      ..liveActivity = j['liveActivity'] ?? true
      ..ringIncoming = j['ringIncoming'] ?? true
      ..messageAlert = j['messageAlert'] ?? true
      ..alertsOverMedia = j['alertMedia'] ?? false
      ..statusAutoAck = j['statusAck'] ?? true
      ..ringtoneUri = j['ringtoneUri']
      ..language = j['language']
      ..keyServiceAsked = j['keyServiceAsked'] ?? false
      ..ringtoneName = j['ringtoneName']
      ..pttToggle = j['pttToggle'] ?? false
      ..pttAutoStopSeconds = j['pttAutoStopSeconds'] ?? 60
      ..lipEnabled = j['lipEnabled'] ?? false
      ..lipDestination = j['lipDestination'] ?? 0
      ..lipIntervalSeconds = j['lipIntervalSeconds'] ?? 60
      ..lipOnPtt = j['lipOnPtt'] ?? true
      ..lipOnMessage = j['lipOnMessage'] ?? true
      ..headsetEnabled = j['headsetEnabled'] ?? false
      ..headsetAddress = j['headsetAddress'] ?? ''
      ..pocPttEnabled = j['pocPttEnabled'] ?? false
      ..pocLed = j['pocLed'] ?? true
      ..pocLedIdleSeconds = validLedIdle(j['pocLedIdle'] as num?)
      // Settings from before the profiles: taught keys stay as a custom profile.
      ..pocProfile = j['pocProfile'] ??
          ((j['pocPttKeyCode'] ?? 0) != 0 || (j['pocPttDownAction'] ?? '') != '' || (j['knobNextKey'] ?? 0) != 0 || (j['knobPrevKey'] ?? 0) != 0
              ? PocProfile.customId
              : PocProfile.hyteraP60.id)
      ..pocPttKeyCode = j['pocPttKeyCode'] ?? 0
      ..pocPttDownAction = j['pocPttDownAction'] ?? ''
      ..pocPttWake = j['pocPttWake'] ?? false
      ..knobNextKey = j['knobNextKey'] ?? 0
      ..knobPrevKey = j['knobPrevKey'] ?? 0
      ..knobForGroups = j['knobGroups'] ?? false
      ..knobModeBeeps = j['knobBeeps'] ?? true
      ..sosKeyEnabled = j['sosKeyEnabled'] ?? true
      ..pocSosKeyCode = j['pocSosKeyCode'] ?? 0
      ..sosPriority = sosPriorities.contains(j['sosPriority']) ? j['sosPriority'] : 15
      ..sosPressMs = validSosPress(j['sosPressMs'])
      ..showPttButton = j['showPttButton'] ?? true
      ..showSosButton = j['showSosButton'] ?? true
      ..showSpeakerButton = j['showSpeakerButton'] ?? true
      ..announceGroup = j['announceGroup'] ?? true;
    final list = j['profiles'] as List?;
    // Up to 1.3 there was one login stored flat; it becomes the first profile.
    s.profiles = list == null || list.isEmpty
        ? [ConnectionProfile.fromJson({...j, 'id': 'p1', 'serverUrl': j['serverUrl'] ?? 'https://brew.example.org/brew'})]
        : list.map((e) => ConnectionProfile.fromJson(e as Map<String, dynamic>)).toList();
    s.activeId = j['active'] as String? ?? s.profiles.first.id;
    // Passwords: keychain. Up to 1.3 the password sat in the preferences;
    // move it over once and drop it there.
    final legacy = j['password'] as String?;
    try {
      for (final p in s.profiles) {
        p.password = await secrets.read(p.secretKey) ?? '';
        p.controlPassword = await secrets.read(p.controlSecretKey) ?? '';
      }
      if (legacy != null && legacy.isNotEmpty) {
        s.profiles.first.password = legacy;
        await s.save(); // writes it to the keychain, drops it from the prefs
      }
    } catch (_) {
      s.profiles.first.password = legacy ?? '';
    }
    return s;
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    for (final p in profiles) {
      await secrets.write(p.secretKey, p.password);
      if (p.controlPassword.isEmpty) {
        await secrets.delete(p.controlSecretKey);
      } else {
        await secrets.write(p.controlSecretKey, p.controlPassword);
      }
    }
    await prefs.setString(
      _key,
      jsonEncode({
        'profiles': profiles.map((p) => p.toJson()).toList(),
        'active': activeId,
        'defaultPriority': defaultPriority,
        'allowPreemption': allowPreemption,
        'micGainDb': micGainDb,
        'micAuto': micAuto,
        'txCapture': txCapture,
        'replayCount': replayCount,
        'noiseSuppression': noiseSuppression,
        'rxLevel': rxLevel,
        'rxGainDb': rxGainDb,
        'rxTargetDb': rxTargetDb,
        'rxMaxDb': rxMaxDb,
        'scanMode': scanMode,
        'scanHangSeconds': scanHoldSeconds,
        'txBufferMs': txBufferMs,
        'backgroundAudio': backgroundAudio,
        'speakerOut': speakerOut,
        'appearance': appearance,
        'liveActivity': liveActivity,
        'ringIncoming': ringIncoming,
        'messageAlert': messageAlert,
        'alertMedia': alertsOverMedia,
        'statusAck': statusAutoAck,
        'ringtoneUri': ringtoneUri,
        'language': language,
        'keyServiceAsked': keyServiceAsked,
        'ringtoneName': ringtoneName,
        'pttToggle': pttToggle,
        'pttAutoStopSeconds': pttAutoStopSeconds,
        'lipEnabled': lipEnabled,
        'lipDestination': lipDestination,
        'lipIntervalSeconds': lipIntervalSeconds,
        'lipOnPtt': lipOnPtt,
        'lipOnMessage': lipOnMessage,
        'headsetEnabled': headsetEnabled,
        'headsetAddress': headsetAddress,
        'pocPttEnabled': pocPttEnabled,
        'pocLed': pocLed,
        'pocLedIdle': pocLedIdleSeconds,
        'pocProfile': pocProfile,
        'pocPttKeyCode': pocPttKeyCode,
        'pocPttDownAction': pocPttDownAction,
        'pocPttWake': pocPttWake,
        'knobNextKey': knobNextKey,
        'knobPrevKey': knobPrevKey,
        'knobGroups': knobForGroups,
        'knobBeeps': knobModeBeeps,
        'sosKeyEnabled': sosKeyEnabled,
        'pocSosKeyCode': pocSosKeyCode,
        'sosPriority': sosPriority,
        'sosPressMs': sosPressMs,
        'showPttButton': showPttButton,
        'showSosButton': showSosButton,
        'showSpeakerButton': showSpeakerButton,
        'announceGroup': announceGroup,
      }),
    );
  }
}

/// A PoC radio whose keys are known, for the hardware PTT settings.
class PocProfile {
  const PocProfile(this.id, this.name,
      {required this.pttKey, this.pttDownAction = '', required this.knobNextKey, required this.knobPrevKey, this.sosKey = 0, this.sosLongPress = false, this.builtIn = false, this.knobIsVolume = false, this.knobToggleKey = 0, this.callApi = false, this.pocAudio = false});
  final String id;
  final String name;
  /// Android key code of the PTT key.
  final int pttKey;
  /// Broadcast on PTT press, where the radio sends one of its own.
  final String pttDownAction;
  /// Key codes of the channel knob, one per direction.
  final int knobNextKey;
  final int knobPrevKey;
  /// Android key code of the SOS (emergency) key; 0 = the radio has none.
  final int sosKey;
  /// The SOS key switches when the radio reports a long press, not after the
  /// app's hold time: the radio reports the key only when it is let go.
  final bool sosLongPress;
  /// The plugin knows this radio's firmware keys by itself (key broadcasts),
  /// so no codes are passed.
  final bool builtIn;
  /// The knob is the volume knob (Android volume keys): it starts on
  /// talkgroups only when [Settings.knobForGroups] is on, else the volume
  /// stays on it.
  final bool knobIsVolume;
  /// Key that switches a volume knob between volume and talkgroups at any
  /// time; 0 = none (then [Settings.knobForGroups] decides for good).
  final int knobToggleKey;
  /// The radio's own call app owns the big PTT key and hands it to a PoC app
  /// registered through its third-party interface (Hytera "dream" radios).
  final bool callApi;
  /// The radio's audio driver needs the "poc_status" mode before the
  /// microphone records (Hytera), whatever model name Android reports.
  final bool pocAudio;

  static const customId = 'custom';
  static const hyteraP60 = PocProfile('hytera-p60', 'Hytera P60', pttKey: 142, knobNextKey: 292, knobPrevKey: 293, sosKey: 132, builtIn: true);
  /// Codes read out by DK7TD on his PDC680 (2026-12-09): SOS 305; the knob
  /// sends the volume keys 24 (clockwise) and 25. The big PTT comes through
  /// the call app's third-party interface (works since 1.9.12, DK7TD), so
  /// the small key above it (300, the PTT up to 1.9.12) switches the knob
  /// between volume and talkgroups, and the key below the PTT (301) keeps
  /// its camera (wish of Sebastian and DK7TD, 2026-12-10). "poc_status" is
  /// unknown to this radio's software but stays on, because the call app is
  /// told about each transmission along with it, which frees the microphone.
  /// The SOS key comes only when it is let go, press, long press and release
  /// within 40 ms (DK7TD's log, 2026-12-10), so the radio's long press
  /// switches SOS.
  static const hyteraPdc680 = PocProfile('hytera-pdc680', 'Hytera PDC680',
      pttKey: 0, knobNextKey: 24, knobPrevKey: 25, sosKey: 305, sosLongPress: true, knobIsVolume: true, knobToggleKey: 300, callApi: true, pocAudio: true);
  static const all = [hyteraP60, hyteraPdc680];

  static PocProfile? byId(String id) {
    for (final p in all) {
      if (p.id == id) return p;
    }
    return null;
  }

  static String nameOf(String id) => byId(id)?.name ?? 'Custom';
}
