import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poc_ptt/poc_ptt.dart';
import 'package:provider/provider.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/mic_test_page.dart';
import 'package:tetra_terminal/screens/settings_screen.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/ui/theme.dart';

void main() {
  tearDown(() => L.current = 'en');

  test('the tries cover every source in normal and call mode, then the two Hytera extras', () {
    final plain = micTries.where((t) => !t.callMode && !t.voip && !t.path0).map((t) => t.source).toList();
    final call = micTries.where((t) => t.callMode).map((t) => t.source).toList();
    expect(plain, [0, 1, 5, 6, 7, 9]);
    expect(call, [0, 1, 5, 6, 7, 9]);
    expect(micTries.where((t) => t.callMode).every((t) => t.mode == 3), isTrue);
    expect(micTries.where((t) => !t.callMode).every((t) => t.mode == 0), isTrue);
    final voip = micTries.singleWhere((t) => t.voip);
    final path0 = micTries.singleWhere((t) => t.path0);
    expect((voip.source, voip.mode), (1, 0), reason: 'the call app is tried with the plain microphone');
    expect((path0.source, path0.mode), (1, 0));
    // One recording per try: about half a minute in all, short enough to keep talking through.
    expect(micTries.length * micTryMillis, lessThanOrEqualTo(30000));
  });

  test('result lines: level, silence, Android muting and errors read differently', () {
    expect(micResultText(const MicTestResult(ok: true, peak: 34, level: 6, device: 'built-in')), '34 % peak, 6 % level, built-in');
    expect(micResultText(const MicTestResult(ok: true, peak: 0, level: 0, device: 'built-in')), 'only silence, built-in');
    expect(micResultText(const MicTestResult(ok: true, peak: 12, level: 2, silenced: true)), '12 % peak, 2 % level, silenced by Android');
    expect(micResultText(const MicTestResult(ok: false, error: 'IllegalStateException: recorder not initialized')),
        'Error: IllegalStateException: recorder not initialized');
    L.current = 'de';
    expect(micResultText(const MicTestResult(ok: true, peak: 0, device: 'built-in')), 'nur Stille, eingebaut');
  });

  test('a try counts as heard only with a real level that Android did not mute', () {
    expect(micHeard(const MicTestResult(ok: true, peak: 30)), isTrue);
    expect(micHeard(const MicTestResult(ok: true, peak: micHeardPeak - 1)), isFalse, reason: 'room noise is not speech');
    expect(micHeard(const MicTestResult(ok: true, peak: 30, silenced: true)), isFalse, reason: 'muted means zeros reach the app');
    expect(micHeard(const MicTestResult(ok: false, peak: 30)), isFalse);
  });

  test('big PTT row: who gets the key, and what to set when the radio keeps it', () {
    expect(bigPttText(null), "Not connected to the radio's call app");
    expect(bigPttText(null, waiting: true), '…');
    expect(bigPttText(const HyteraState('connecting', -1)), 'Call app: connecting');
    expect(bigPttText(const HyteraState('registered, big PTT: app', 0)), 'Goes to this app');
    expect(bigPttText(const HyteraState('registered, big PTT: unknown', -1)), 'Registered, the radio has not answered yet');
    final radio = bigPttText(const HyteraState('registered, big PTT: radio', 5));
    expect(radio, startsWith('Stays with the radio.'));
    expect(radio, contains('Third party first'), reason: 'the row says what to change');
    L.current = 'de';
    expect(bigPttText(const HyteraState('registered, big PTT: radio', 5)), contains('Drittanbieter zuerst'));
  });

  test('the model ignores PTT while the microphone test records', () {
    final m = TerminalModel(Settings());
    final sent = <bool>[];
    m.pttSink = (pressed, group, priority) => sent.add(pressed);
    m.setMicTesting(true);
    m.pttDown();
    expect(sent, isEmpty);
    m.setMicTesting(false);
    m.pttDown();
    expect(sent, [true]);
  });

  testWidgets('the PDC680 shows the big PTT row and the microphone test, the P60 does not', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    Future<void> show(String profile) async {
      final s = Settings()
        ..pocPttEnabled = true
        ..setPocProfile(profile);
      await t.pumpWidget(ChangeNotifierProvider.value(
        value: TerminalModel(s),
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const HardwareSettings()),
      ));
      await t.pumpAndSettle();
    }

    await show(PocProfile.hyteraPdc680.id);
    expect(find.byKey(const ValueKey('big-ptt')), findsOneWidget);
    expect(find.byKey(const ValueKey('mic-test')), findsOneWidget);
    expect(find.text(bigPttSetupHint), findsOneWidget, reason: 'the device row names both radio settings');

    await show(PocProfile.hyteraP60.id);
    expect(find.byKey(const ValueKey('big-ptt')), findsNothing);
    expect(find.byKey(const ValueKey('mic-test')), findsNothing);
  });

  testWidgets('PDC680: the knob row names the key above the PTT, the beep choice shows without switching to groups', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    final s = Settings()
      ..pocPttEnabled = true
      ..setPocProfile(PocProfile.hyteraPdc680.id);
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: TerminalModel(s),
      child: MaterialApp(theme: buildTheme(Brightness.light), home: const HardwareSettings()),
    ));
    await t.pumpAndSettle();
    expect(find.text('Otherwise the knob starts on volume. The key above the PTT switches between volume and talkgroups at any time'), findsOneWidget);
    expect(find.textContaining('below the PTT'), findsNothing, reason: 'the camera key is no longer used');
    expect(find.text('Beep instead of speech'), findsOneWidget, reason: 'the key switches the knob even while it starts on volume');
  });

  testWidgets('Run all records every try in turn, lists the results and holds the PTT meanwhile', (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (_) async => null);
    final m = TerminalModel(Settings());
    final asked = <MicTry>[];
    final testingDuringRun = <bool>[];
    Future<MicTestResult> fake(MicTry tr) async {
      asked.add(tr);
      testingDuringRun.add(m.micTesting);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      // Only the plain microphone in call mode hears anything.
      return tr.source == 1 && tr.callMode
          ? const MicTestResult(ok: true, peak: 40, level: 8, device: 'built-in', silenced: false)
          : const MicTestResult(ok: true, peak: 0, device: 'built-in', silenced: false);
    }

    await t.pumpWidget(ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: MicTestPage(run: fake)),
    ));
    expect(find.text('Run all'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('mic-run-all')));
    await t.pump();
    expect(m.micTesting, isTrue);
    for (var i = 0; i < micTries.length; i++) {
      await t.pump(const Duration(milliseconds: 20));
    }
    await t.pumpAndSettle();

    expect(asked, micTries, reason: 'every try once, in order');
    expect(testingDuringRun.every((x) => x), isTrue);
    expect(m.micTesting, isFalse, reason: 'PTT is free again afterwards');
    final callMic = micTries.indexWhere((x) => x.source == 1 && x.callMode);
    await t.scrollUntilVisible(find.byKey(ValueKey('mic-try-$callMic')), 100);
    expect(find.text('40 % peak, 8 % level, built-in'), findsOneWidget);
    expect(find.text('Mic, call mode'), findsOneWidget);
  });
}
