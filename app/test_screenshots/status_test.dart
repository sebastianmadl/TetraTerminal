// Pre-coded status (status-msg): screens for review (not part of `flutter test`).
//   flutter test test_screenshots --update-goldens
// Output: test_screenshots/out/*.png. Fonts: Inter stands in for SF Pro.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/contacts.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/screens/messages_screen.dart';
import 'package:tetra_terminal/model/status.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/ui/theme.dart';

Future<void> _font(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    loader.addFont(File(f).readAsBytes().then((b) => ByteData.view(Uint8List.fromList(b).buffer)));
  }
  await loader.load();
}


Settings _settings() => Settings()
  ..language = 'de'
  ..serverUrl = 'https://brew.tmo.example/brew/'
  ..username = '2320997'
  ..issi = 2320997
  ..name = 'OE1SXM'
  ..talkgroups = [
    Talkgroup(91, '91 WW'),
    Talkgroup(9, 'TetraTMO Austria'),
    Talkgroup(232, 'TG 232'),
    Talkgroup(2320, 'TG 2320'),
    Talkgroup(23200, 'Tetra DMO-OE'),
  ]
  ..selectedGssi = 91
  ..profiles.first.label = 'TMO Austria';

TerminalModel _model() {
  final m = TerminalModel(_settings())..link = LinkState.online;
  m.contacts.radioIdForTest = {
    2635277: (callsign: 'DA6HFS', firstName: 'Holger'),
    3218010: (callsign: 'KJ5LZR', firstName: 'Chris'),
    4614241: (callsign: 'BA4SML', firstName: 'Tao'),
    3114810: (callsign: 'KM6NDV', firstName: 'Reynaldo A'),
    3204268: (callsign: 'KK7PXZ', firstName: 'Clif'),
  };
  final now = DateTime.now();
  DateTime ago(int s) => now.subtract(Duration(seconds: s));
  CallLogEntry e(int s, int issi, [int? dur]) => CallLogEntry(time: ago(s), issi: issi, kind: CallKind.groupHeard, gssi: 91, groupName: '91 WW', duration: Duration(seconds: dur ?? 0));
  m.callLog.entries.addAll([e(40, 2635277), e(70, 3218010, 24), e(100, 2635277, 6), e(110, 3218010, 4), e(130, 4614241), e(160, 3114810), e(190, 3204268)]);
  return m;
}

Future<void> _shot(WidgetTester t, String name, TerminalModel m, Widget home, {Brightness b = Brightness.light, TargetPlatform p = TargetPlatform.iOS, Future<void> Function(WidgetTester)? act, Size? size}) async {
  debugDefaultTargetPlatformOverride = p;
  t.view.physicalSize = (size ?? const Size(390, 844)) * 2;
  t.view.devicePixelRatio = 2;
  t.view.padding = size != null ? const FakeViewPadding(top: 24 * 2) : const FakeViewPadding(top: 47 * 2, bottom: 34 * 2);
  final key = GlobalKey();
  await t.pumpWidget(RepaintBoundary(
    key: key,
    child: ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: b == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
        builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true), child: child!),
        home: home,
      ),
    ),
  ));
  await t.pump(const Duration(milliseconds: 400));
  if (act != null) {
    await act(t);
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
  }
  await expectLater(find.byKey(key), matchesGoldenFile('out/$name.png'));
  debugDefaultTargetPlatformOverride = null;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    // Plugins have no test implementation: answer every channel with null.
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus', 'flutter.baseflow.com/geolocator']) {
      messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
    }
    for (final ch in ['dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle', 'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.isEnabled']) {
      messenger.setMockMessageHandler(ch, (_) async => const StandardMessageCodec().encodeMessage(<Object?>[false]));
    }
    const inter = '/usr/share/fonts/opentype/inter';
    await _font('CupertinoSystemText', ['$inter/Inter-Regular.otf', '$inter/Inter-Medium.otf', '$inter/Inter-SemiBold.otf', '$inter/Inter-Bold.otf']);
    await _font('CupertinoSystemDisplay', ['$inter/InterDisplay-Regular.otf', '$inter/InterDisplay-Medium.otf', '$inter/InterDisplay-SemiBold.otf', '$inter/InterDisplay-Bold.otf']);
    final mf = '${Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter'}/bin/cache/artifacts/material_fonts';
    await _font('Roboto', ['$mf/Roboto-Regular.ttf', '$mf/Roboto-Medium.ttf', '$mf/Roboto-Bold.ttf']);
    await _font('MaterialIcons', ['$mf/MaterialIcons-Regular.otf']);
    final home = Platform.environment['HOME'];
    final cup = Directory('$home/.pub-cache/hosted/pub.dev').listSync().whereType<Directory>().firstWhere((d) => d.path.contains('cupertino_icons-'));
    await _font('packages/cupertino_icons/CupertinoIcons', ['${cup.path}/assets/CupertinoIcons.ttf']);
  });



  const listJson = '{"list":[{"value":32769,"name":"Einsatzbereit","color":"green"},{"value":32770,"name":"Auf Anfahrt","color":"blue"},'
      '{"value":32771,"name":"Am Einsatzort","color":"yellow"},{"value":32772,"name":"Sprechwunsch","color":"none"},'
      '{"value":32773,"name":"Nicht einsatzbereit","color":"red"},{"value":32774,"name":"Pause","color":"none"}],"dispatch":[9001,9000]}';

  const poc = Size(320, 533);
  Future<void> run(WidgetTester t, String name, Widget home, {Size? size, Future<void> Function(WidgetTester)? act, void Function(TerminalModel)? prep, bool mine = true}) async {
    L.current = 'de';
    addTearDown(() => L.current = 'en');
    final m = _model();
    m.settings.messageAlert = false;
    m.pttSink = (a, b, c) {};
    m.statusSink = (_, __) {};
    if (size != null) {
      m.settings.pocPttEnabled = true;
      m.settings.showPttButton = false;
    }
    m.handleEvent(const AppEvent.extensions(offered: [extStatusMsg]));
    m.handleEvent(const AppEvent.statusList(json: listJson));
    m.contacts.contacts.add(Contact(9001, 'Leitstelle'));
    if (mine) {
      final at = DateTime.now().subtract(const Duration(minutes: 4));
      m.messages.add(ChatMessage(peer: 9001, outgoing: true, text: '', status: MsgStatus.delivered, statusValue: 0x8002, time: at)..statusAnswer = statusAck);
    }
    prep?.call(m);
    await _shot(t, name, m, home, b: Brightness.dark, p: size != null ? TargetPlatform.android : TargetPlatform.iOS, size: size, act: act);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 6));
  }

  Future<void> tapTitle(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('my-status')));
    await t.pump(const Duration(milliseconds: 500));
  }

  void chat(TerminalModel m) {
    final now = DateTime.now();
    DateTime ago(int min) => now.subtract(Duration(minutes: min));
    m.messages.insertAll(0, [
      ChatMessage(peer: 9001, outgoing: true, text: '', statusValue: 0x8001, status: MsgStatus.delivered, time: ago(42))..statusAnswer = statusAck,
      ChatMessage(peer: 9001, outgoing: false, text: 'Bitte nach Wiener Neustadt, Florianiplatz 1', status: MsgStatus.received, time: ago(9)),
    ]);
    m.messages.addAll([
      ChatMessage(peer: 2635277, outgoing: false, text: '', statusValue: 0x8003, status: MsgStatus.received, time: ago(2))..unread = true,
      ChatMessage(peer: 2635277, outgoing: true, text: '', statusValue: 0x8004, status: MsgStatus.failed, time: ago(1))..statusAnswer = statusNotReachable,
    ]);
  }

  testWidgets('a', (t) async {
    await run(t, 'status-a1-funk-iphone', const HomeScreen());
    await run(t, 'status-a2-blatt-iphone', const HomeScreen(), act: tapTitle);
    await run(t, 'status-a3-funk-poc', const HomeScreen(), size: poc);
    await run(t, 'status-a4-blatt-poc', const HomeScreen(), size: poc, act: tapTitle);
    await run(t, 'status-a5-ohne-status-iphone', const HomeScreen(), mine: false);
  });
  testWidgets('c', (t) async {
    await run(t, 'status-c1-nachrichten-iphone', const HomeScreen(initialTab: 3), prep: chat);
    await run(t, 'status-c2-leitstelle-iphone', const ConversationScreen(peer: 9001, title: 'Leitstelle'), prep: chat);
    await run(t, 'status-c3-blatt-unterhaltung-iphone', const ConversationScreen(peer: 2635277, title: 'DA6HFS'), prep: chat, act: (t) async {
      await t.tap(find.byTooltip('Status senden'));
      await t.pump(const Duration(milliseconds: 500));
    });
  });
  testWidgets('eingang', (t) async {
    await run(t, 'status-e1-eingang-iphone', const HomeScreen(), prep: (m) => m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8003, acked: false, assign: false)));
    await run(t, 'status-e2-rueckruf-iphone', const HomeScreen(), prep: (m) => m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: statusCallback, acked: false, assign: false)));
    await run(t, 'status-e3-eingang-poc', const HomeScreen(), size: poc, prep: (m) => m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 91, status: 0x8003, acked: true, assign: false)));
  });
}
