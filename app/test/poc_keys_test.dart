import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/ui/l10n.dart';

void main() {
  test('P60: the plugin knows its keys, no codes are passed', () {
    final s = Settings();
    expect(s.pocProfile, PocProfile.hyteraP60.id);
    expect(s.pocKeys, (ptt: 0, downAction: '', knobNext: 0, knobPrev: 0, sos: 0, sosLong: false, knobToggle: 0, knobVolume: false, callApi: false, pocAudio: false),
        reason: 'the P60 gets its audio mode by model name, its PTT by broadcast');
  });

  test('PDC680: key 300 above the PTT switches the knob at any time, the camera key 301 stays free, SOS 305', () {
    final s = Settings()..setPocProfile(PocProfile.hyteraPdc680.id);
    expect(PocProfile.all.map((p) => p.name), contains('Hytera PDC680'));
    expect(s.pocKeys, (ptt: 0, downAction: '', knobNext: 24, knobPrev: 25, sos: 305, sosLong: true, knobToggle: 300, knobVolume: true, callApi: true, pocAudio: true),
        reason: 'the big PTT comes through the call app; the knob starts on volume, 300 switches it to talkgroups');
    s.knobForGroups = true;
    expect(s.pocKeys, (ptt: 0, downAction: '', knobNext: 24, knobPrev: 25, sos: 305, sosLong: true, knobToggle: 300, knobVolume: false, callApi: true, pocAudio: true),
        reason: 'clockwise 24 = next group from the start; 300 switches to volume and back');
    expect([s.pocKeys.ptt, s.pocKeys.knobToggle], isNot(contains(301)), reason: 'DK7TD wants the camera key back');
  });

  test('the knob mode starts over only when its key or start mode changes', () {
    final s = Settings()..setPocProfile(PocProfile.hyteraPdc680.id);
    final m = TerminalModel(s)..syncKnobStart();
    expect(m.knobVolume, isTrue, reason: 'starts on volume');
    m.knobVolume = false; // the radio's key switched it to talkgroups
    m.syncKnobStart();
    expect(m.knobVolume, isFalse, reason: 'another settings change keeps what the key chose');
    s.knobForGroups = true;
    m.syncKnobStart();
    expect(m.knobVolume, isFalse);
    m.knobVolume = true;
    s.knobForGroups = false;
    m.syncKnobStart();
    expect(m.knobVolume, isTrue, reason: 'new start mode: volume');
  });

  test('PDC680: big PTT through the call app, microphone in the PoC audio mode', () {
    final s = Settings()..setPocProfile(PocProfile.hyteraPdc680.id);
    expect((s.pocKeys.callApi, s.pocKeys.pocAudio), (true, true));
    s.knobForGroups = true;
    expect((s.pocKeys.callApi, s.pocKeys.pocAudio), (true, true), reason: 'independent of the knob');
  });

  testWidgets('knob mode is spoken in the app language, with English as the fallback', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    final said = <(String, String?, String?)>[];
    final m = TerminalModel(Settings()..knobModeBeeps = false)..speakIn = (text, {language, fallback}) async => said.add((text, language, fallback));
    final was = L.current;
    addTearDown(() => L.current = was);
    L.current = 'de';
    m.onKnobMode(true);
    m.onKnobMode(false);
    L.current = 'en';
    m.onKnobMode(true);
    expect(said, [('Lautstärke', 'de', 'Volume'), ('Gruppe', 'de', 'Talkgroup'), ('Volume', 'en', 'Volume')],
        reason: 'a German word must not reach an English voice (DK7TD: announcement not understandable)');
    expect(m.knobVolume, isTrue);
  });

  testWidgets('knob mode beeps by default: once for volume, twice for talkgroups', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    final beeps = <int>[];
    var spoken = 0;
    final m = TerminalModel(Settings())
      ..beep = ((n) async => beeps.add(n))
      ..speakIn = (text, {language, fallback}) async => spoken++;
    m.onKnobMode(true);
    m.onKnobMode(false);
    expect(beeps, [1, 2]);
    expect(spoken, 0, reason: 'the PDC680 speaks Chinese (DK7TD), so beeps are the default');
  });

  test('the beep choice is stored', () async {
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    expect((await Settings.load()).knobModeBeeps, true);
    await (Settings()..knobModeBeeps = false).save();
    expect((await Settings.load()).knobModeBeeps, false);
  });

  test('custom passes the keys taught, starting from the PDC680 codes', () {
    final s = Settings()
      ..setPocProfile(PocProfile.hyteraPdc680.id)
      ..setPocProfile(PocProfile.customId);
    expect(s.pocKeys, (ptt: 0, downAction: '', knobNext: 24, knobPrev: 25, sos: 305, sosLong: false, knobToggle: 0, knobVolume: false, callApi: false, pocAudio: false),
        reason: 'the Hytera call app, audio mode and SOS long press belong to the PDC680 profile only');
    s.pocPttKeyCode = 300;
    expect(s.pocKeys.ptt, 300);
  });

  test('the knob choice is stored', () async {
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    expect((await Settings.load()).knobForGroups, false);
    await (Settings()
          ..pocProfile = PocProfile.hyteraPdc680.id
          ..knobForGroups = true)
        .save();
    final back = await Settings.load();
    expect((back.pocProfile, back.knobForGroups), (PocProfile.hyteraPdc680.id, true));
  });
}

class _Secrets implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}
