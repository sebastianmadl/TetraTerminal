import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/settings_screen.dart';
import 'package:tetra_terminal/ui/theme.dart';

void main() {
  testWidgets('LED test offers the PDC680 colour values above the P60 patterns', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    final m = TerminalModel(Settings());
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: const LedTestPage()),
    ));
    expect(m.ledTesting, isTrue, reason: 'the app keeps its hands off the LED while the test runs');
    for (var c = 1; c <= dmrLedColors; c++) {
      expect(find.byKey(ValueKey('led-color-$c')), findsOneWidget);
    }
    expect(dmrLedColors, greaterThanOrEqualTo(3), reason: '1 and 2 are known from the radio apps, orange has to be found');
    final colour = t.getTopLeft(find.byKey(const ValueKey('led-color-1'))).dy;
    expect(colour, lessThan(t.getTopLeft(find.text('DMR radios (PDC680)')).dy + 200));
    await t.tap(find.byKey(const ValueKey('led-color-2')));
    await t.pumpAndSettle();
    expect(find.text('This device has no DMR status LED for the app.'), findsOneWidget,
        reason: 'no PDC680 here, so the page says so instead of pretending');
  });

  testWidgets('LED test offers green flashes of several lengths for the PDC680', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: TerminalModel(Settings()),
      child: MaterialApp(theme: buildTheme(Brightness.light), home: const LedTestPage()),
    ));
    expect(dmrFlashMs, containsAll([50, 400]), reason: "the app's own idle flash and the radio app's flash");
    expect(dmrFlashMs.every((ms) => ms < dmrFlashPeriodMs), isTrue);
    for (final ms in dmrFlashMs) {
      expect(find.byKey(ValueKey('led-flash-$ms')), findsOneWidget);
    }
    expect(find.text('Green flash 100 ms every 2 s'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('led-flash-100')));
    await t.pumpAndSettle();
    expect(find.text('This device has no DMR status LED for the app.'), findsOneWidget);
  });
}
