import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  setUp(() => Settings.isPocDevice = () => false);

  testWidgets('scan chip: green while scan is on and the channel is free, grey when off, plain while someone talks', (t) async {
    SharedPreferences.setMockInitialValues({});
    final m = TerminalModel(Settings()
      ..talkgroups = [Talkgroup(91, '91 WW'), Talkgroup(92, 'Other')]
      ..selectedGssi = 91
      ..scanMode = true)
      ..link = LinkState.online;
    await t.pumpWidget(ChangeNotifierProvider.value(
        value: m, child: MaterialApp(theme: buildTheme(Brightness.dark), home: const Scaffold(body: NowCard(picker: true)))));
    Color chipText() => t.widget<Text>(find.textContaining('Scan')).style!.color!;

    expect(find.byKey(const ValueKey('scan-chip-on')), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget, reason: 'the word stays, the colour is not the only sign');
    expect(chipText(), Tokens.online);
    final onWidth = t.getSize(find.byKey(const ValueKey('scan-chip-on'))).width;
    // Idle: the group number sits in the status line, below the name.
    expect(find.byKey(const ValueKey('now-tg')), findsOneWidget);
    expect(t.getTopLeft(find.text('TG 91')).dy, greaterThan(t.getBottomLeft(find.text('91 WW')).dy - 1));

    m.settings.scanMode = false;
    m.notifyListeners();
    await t.pump();
    expect(find.byKey(const ValueKey('scan-chip-on')), findsNothing);
    expect(find.text('Scan off'), findsNothing, reason: 'same word on and off, the capsule keeps its width');
    expect(find.text('Scan'), findsOneWidget);
    expect(t.widget<Text>(find.text('Scan')).semanticsLabel, 'Scan off');
    expect(t.getSize(find.byKey(const ValueKey('scan-chip'))).width, onWidth);
    expect(chipText(), isNot(Tokens.online));

    // Someone talks: the card is coloured, the chip stays white on it.
    m.settings.scanMode = true;
    m.handleEvent(const AppEvent.groupTxStarted(gssi: 91, talker: 2320972, talkerName: null, priority: 1, emergency: false, callId: 'c1'));
    m.handleEvent(const AppEvent.audioFocus(callId: 'c1'));
    m.notifyListeners();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('scan-chip-on')), findsNothing);
    expect(chipText(), Colors.white);
    expect(find.byKey(const ValueKey('now-tg')), findsNothing, reason: 'hidden while receiving');
    m.handleEvent(const AppEvent.groupTxEnded(gssi: 91, callId: 'c1', cause: 0));
    await t.pump(const Duration(seconds: 30));
  });
}
