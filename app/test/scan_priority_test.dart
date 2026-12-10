import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/screens/talkgroups_screen.dart';

void main() {
  test('scan priority is stored with the group, normal by default and not written', () {
    final normal = Talkgroup(91, 'Austria');
    expect(normal.scanPriority, Talkgroup.scanNormal);
    expect(normal.toJson().containsKey('scanPriority'), isFalse);
    final high = Talkgroup(9, 'Vienna', scanPriority: Talkgroup.scanHigh);
    expect(Talkgroup.fromJson(high.toJson()).scanPriority, Talkgroup.scanHigh);
    final low = Talkgroup(26200, 'TAC1', scanPriority: Talkgroup.scanLow);
    expect(Talkgroup.fromJson(low.toJson()).scanPriority, Talkgroup.scanLow);
    expect(Talkgroup.fromJson({'gssi': 1, 'name': 'x'}).scanPriority, Talkgroup.scanNormal, reason: 'older settings');
    expect(Talkgroup.fromJson({'gssi': 1, 'name': 'x', 'scanPriority': 7}).scanPriority, Talkgroup.scanHigh, reason: 'clamped');
  });

  test('labels for the form', () {
    expect([scanPriorityLabel(Talkgroup.scanHigh), scanPriorityLabel(Talkgroup.scanNormal), scanPriorityLabel(Talkgroup.scanLow)], ['High', 'Normal', 'Low']);
  });
}
