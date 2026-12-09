import 'package:flutter_test/flutter_test.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/connection_ui.dart';
import 'package:tetra_terminal/src/rust/api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('connected time: counts from the connect, gone when offline', () {
    final t0 = DateTime(2026, 12, 9, 6, 0, 0);
    expect(connectedFor(null, t0), '–');
    expect(connectedFor(t0, t0.add(const Duration(seconds: 42))), '42 s');
    expect(connectedFor(t0, t0.add(const Duration(minutes: 5, seconds: 3))), '5 min 03 s');
    expect(connectedFor(t0, t0.add(const Duration(hours: 2, minutes: 7, seconds: 59))), '2 h 07 min');
    expect(connectedFor(t0, t0.subtract(const Duration(seconds: 1))), '0 s');

    final m = TerminalModel(Settings());
    expect(m.connectedSince, isNull);
    m.handleEvent(const AppEvent.connected());
    final since = m.connectedSince!;
    expect(DateTime.now().difference(since).inSeconds, lessThan(2));
    m.handleEvent(const AppEvent.disconnected(reason: 'gone'));
    expect(m.connectedSince, isNull);
  });
}
