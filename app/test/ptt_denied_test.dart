import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/ui/theme.dart';

TerminalModel _model() {
  SharedPreferences.setMockInitialValues({});
  final m = TerminalModel(Settings()
    ..talkgroups = [Talkgroup(91, '91 WW')]
    ..selectedGssi = 91)
    ..link = LinkState.online;
  m.contacts.radioIdForTest = {2635277: (callsign: 'DA6HFS', firstName: 'Holger')};
  return m;
}

Widget _card(TerminalModel m) => ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.dark), home: const Scaffold(body: Column(children: [NowCard()]))),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  tearDown(() => L.current = 'en');

  test('a busy group names the talker, other reasons have none', () {
    expect(PttDenial('2635277 is talking').talker, 2635277);
    expect(PttDenial('other party is talking').talker, isNull);
    expect(PttDenial('no talkgroup selected').talker, isNull);
    L.current = 'de';
    expect(PttDenial('no talkgroup selected').text, 'Keine Sprechgruppe gewählt');
    expect(PttDenial('private call not connected').text, 'Einzelruf nicht verbunden');
    expect(PttDenial('something new').text, 'something new');
  });

  testWidgets('PTT denied: the status card shows the callsign big for 3 s, no bar at the bottom', (t) async {
    L.current = 'de';
    final m = _model();
    await t.pumpWidget(_card(m));
    m.handleEvent(const AppEvent.txDenied(reason: '2635277 is talking'));
    await t.pump();
    expect(m.toast, isNull);
    expect(find.byKey(const ValueKey('ptt-denied')), findsOneWidget);
    expect(find.text('DA6HFS'), findsOneWidget);
    expect(find.text('2635277'), findsOneWidget);
    expect(find.text('PTT abgelehnt · Sprecher aktiv'), findsOneWidget);

    await t.pump(const Duration(milliseconds: 2900));
    expect(find.byKey(const ValueKey('ptt-denied')), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    expect(m.pttDenied, isNull);
    expect(find.byKey(const ValueKey('ptt-denied')), findsNothing);
  });

  testWidgets('another denial restarts the 3 s', (t) async {
    final m = _model();
    await t.pumpWidget(_card(m));
    m.handleEvent(const AppEvent.txDenied(reason: '2635277 is talking'));
    await t.pump(const Duration(seconds: 2));
    m.handleEvent(const AppEvent.txDenied(reason: 'no talkgroup selected'));
    await t.pump(const Duration(seconds: 2));
    expect(find.text('No talkgroup selected'), findsWidgets);
    expect(find.text('PTT denied'), findsOneWidget);
    await t.pump(const Duration(seconds: 1, milliseconds: 100));
    expect(find.byKey(const ValueKey('ptt-denied')), findsNothing);
  });
}
