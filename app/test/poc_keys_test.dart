import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';

void main() {
  test('P60: the plugin knows its keys, no codes are passed', () {
    final s = Settings();
    expect(s.pocProfile, PocProfile.hyteraP60.id);
    expect(s.pocKeys, (ptt: 0, downAction: '', knobNext: 0, knobPrev: 0, sos: 0, knobToggle: 0));
  });

  test('PDC680: small key 300 is the PTT, SOS 305; the knob keeps the volume unless switched to groups', () {
    final s = Settings()..setPocProfile(PocProfile.hyteraPdc680.id);
    expect(PocProfile.all.map((p) => p.name), contains('Hytera PDC680'));
    expect(s.pocKeys, (ptt: 300, downAction: '', knobNext: 0, knobPrev: 0, sos: 305, knobToggle: 0), reason: 'volume knob left alone, camera key too');
    s.knobForGroups = true;
    expect(s.pocKeys, (ptt: 300, downAction: '', knobNext: 24, knobPrev: 25, sos: 305, knobToggle: 301),
        reason: 'clockwise 24 = next group; 301 below the PTT switches the knob to volume and back');
  });

  test('custom passes the keys taught, starting from the PDC680 codes', () {
    final s = Settings()
      ..setPocProfile(PocProfile.hyteraPdc680.id)
      ..setPocProfile(PocProfile.customId);
    expect(s.pocKeys, (ptt: 300, downAction: '', knobNext: 24, knobPrev: 25, sos: 305, knobToggle: 0));
    s.pocPttKeyCode = 301;
    expect(s.pocKeys.ptt, 301);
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
