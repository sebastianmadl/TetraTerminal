import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/ui/theme.dart';

/// A 2.4" PoC radio (Hiroyasu): 240 x 320 logical pixels.
Future<TerminalModel> _open(WidgetTester t, Size size) async {
  SharedPreferences.setMockInitialValues({});
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final m = TerminalModel(Settings()
    ..issi = 2320997
    ..talkgroups = [Talkgroup(91, '91 WW')]
    ..selectedGssi = 91)
    ..link = LinkState.online;
  await t.pumpWidget(ChangeNotifierProvider.value(value: m, child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen())));
  await t.pump(const Duration(milliseconds: 400));
  return m;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  setUp(() => Settings.isPocDevice = () => false);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final size in const [Size(240, 320), Size(320, 427), Size(320, 480)]) {
    testWidgets('keypad on ${size.width.round()} x ${size.height.round()}: every key and the call button on screen, nothing overflows', (t) async {
      await _open(t, size);
      expect(t.takeException(), isNull, reason: 'radio tab');
      await t.tap(find.text('Calls'));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Keypad'));
      await t.pump(const Duration(milliseconds: 300));
      expect(t.takeException(), isNull);
      // Above the navigation bar, inside the screen.
      final bar = t.getTopLeft(find.byType(NavigationBar)).dy;
      for (final k in ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#']) {
        final r = t.getRect(find.text(k));
        expect(r.bottom, lessThanOrEqualTo(bar), reason: 'key $k');
        expect(r.left, greaterThanOrEqualTo(0));
        expect(r.right, lessThanOrEqualTo(size.width));
      }
      for (final k in ['2', '3', '2']) {
        await t.tap(find.text(k));
        await t.pump();
      }
      expect(find.text('232'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('240 x 320: TETRA / Phone is one button beside the number', (t) async {
    await _open(t, const Size(240, 320));
    await t.tap(find.text('Calls'));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('Keypad'));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('keypad-tiny')), findsOneWidget);
    expect(find.text('ISSI'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('keypad-mode')));
    await t.pump();
    expect(find.text('Phone number'), findsOneWidget);
    expect(t.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
