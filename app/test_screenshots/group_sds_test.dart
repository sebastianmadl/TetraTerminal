// Group SDS: planned screens for review (not part of `flutter test`).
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
import 'package:tetra_terminal/ui/glass.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/contacts.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/screens/messages_screen.dart';
import 'package:tetra_terminal/screens/settings_screen.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/theme.dart';

Future<void> _font(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    loader.addFont(File(f).readAsBytes().then((b) => ByteData.view(Uint8List.fromList(b).buffer)));
  }
  await loader.load();
}

Settings _settings() => Settings()
  ..serverUrl = 'https://brew.tmo.example/brew/'
  ..username = '2320997'
  ..issi = 2320997
  ..name = 'OE1XYZ Mobile'
  ..talkgroups = [
    Talkgroup(91, 'Austria'),
    Talkgroup(9, 'Vienna local'),
    Talkgroup(2324, 'TetraPack DACH', mcc: 901, mnc: 1638),
    Talkgroup(777, 'Parrot', scan: false),
  ]
  ..selectedGssi = 91
  ..profiles.first.label = 'TMO Austria'
  ..profiles.addAll([
    ConnectionProfile(id: 'p2', label: 'Lab BS1', serverUrl: 'https://10.0.0.5:9000/brew/', username: 'lab', issi: 2320901, talkgroups: [Talkgroup(1, 'Test')]),
    ConnectionProfile(id: 'p3', serverUrl: 'https://core.tetrapack.example/brew/', username: '2629977', issi: 2629977),
  ]);

TerminalModel _model() {
  final m = TerminalModel(_settings())
    ..link = LinkState.online
    ..extensions = ['dmo-position', 'mni']
    ..groupAccess = {777: GroupAccess.listen}
    ..networks = parseNetworks('{"this":{"mcc":232,"mnc":5},"networks":[{"mcc":901,"mnc":1638,"name":"TetraPack","up":true},{"mcc":901,"mnc":1234,"name":"Brew North","up":false}]}');
  m.contacts.radioIdForTest = {2320972: (callsign: 'OE1ABC', firstName: 'Anna'), 2629001: (callsign: 'DL2XY', firstName: 'Max'), 2320415: (callsign: 'OE3KLM', firstName: 'Karl')};
  m.contacts.contacts.addAll([Contact(2320901, 'BS1 Kahlenberg', note: 'Lab radio'), Contact(2320972, 'Anna (OE1ABC)'), Contact(2320500, 'Dispatch Vienna')]);
  final now = DateTime.now();
  DateTime ago(int min) => now.subtract(Duration(minutes: min));
  m.callLog.entries.addAll([
    CallLogEntry(time: ago(2), issi: 2320972, kind: CallKind.groupHeard, gssi: 91, groupName: 'Austria', duration: const Duration(seconds: 14)),
    CallLogEntry(time: ago(3), issi: 2320997, kind: CallKind.groupTalked, gssi: 91, groupName: 'Austria', duration: const Duration(seconds: 6)),
    CallLogEntry(time: ago(9), issi: 2629001, kind: CallKind.groupHeard, gssi: 2324, groupName: 'TetraPack DACH', duration: const Duration(seconds: 41)),
    CallLogEntry(time: ago(25), issi: 2320415, kind: CallKind.privateMissed),
    CallLogEntry(time: ago(48), issi: 2320500, kind: CallKind.privateIn, duration: const Duration(minutes: 2, seconds: 3)),
    CallLogEntry(time: ago(70), issi: 2320972, kind: CallKind.groupHeard, gssi: 9, groupName: 'Vienna local', duration: const Duration(seconds: 8), emergency: true),
    CallLogEntry(time: now.subtract(const Duration(days: 1, hours: 2)), issi: 2629001, kind: CallKind.groupHeard, gssi: 2324, groupName: 'TetraPack DACH', duration: const Duration(seconds: 22)),
    for (var i = 0; i < 6; i++)
      CallLogEntry(time: now.subtract(Duration(days: 1, hours: 3 + i)), issi: i.isEven ? 2320972 : 2629001, kind: CallKind.groupHeard, gssi: i.isEven ? 91 : 2324, groupName: i.isEven ? 'Austria' : 'TetraPack DACH', duration: Duration(seconds: 9 + 7 * i)),
  ]);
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


  TerminalModel groupModel() {
    final m = _model();
    m.contacts.contacts.add(Contact(2320415, 'Karl (OE3KLM)'));
    final now = DateTime.now();
    DateTime ago(int min) => now.subtract(Duration(minutes: min));
    m.messages.addAll([
      ChatMessage(peer: 2320972, outgoing: false, text: 'Bin am Kahlenberg, hörst du mich über BS2?', status: MsgStatus.received, time: ago(190)),
      ChatMessage(peer: 2320972, outgoing: true, text: 'Laut und klar, Signal 4/5', status: MsgStatus.delivered, time: ago(188)),
      ChatMessage(peer: 4711, outgoing: false, text: 'Test an alle in 4711', status: MsgStatus.received, group: true, from: 2629001, time: ago(60))..unread = true,
      ChatMessage(peer: 91, outgoing: false, text: 'Treffen heute 19 Uhr am Funkturm?', status: MsgStatus.received, group: true, from: 2320972, time: ago(14)),
      ChatMessage(peer: 91, outgoing: false, text: 'Bin dabei, bis später', status: MsgStatus.received, group: true, from: 2629001, time: ago(12)),
      ChatMessage(peer: 91, outgoing: true, text: 'Komme auch, bringe das Handfunkgerät mit', status: MsgStatus.networkAccepted, group: true, time: ago(9)),
      ChatMessage(peer: 91, outgoing: false, text: 'Super. Parkplatz ist oben frei.', status: MsgStatus.received, group: true, from: 2320415, time: ago(3)),
      ChatMessage(peer: 91, outgoing: false, text: 'Bitte TG 91 für die Anfahrt', status: MsgStatus.received, group: true, from: 2320415, time: ago(2))..unread = true,
    ]);
    return m;
  }

  // (prefix, platform, size, PoC)
  for (final (v, p, size, poc) in <(String, TargetPlatform, Size?, bool)>[
    ('iphone', TargetPlatform.iOS, null, false),
    ('android', TargetPlatform.android, null, false),
    ('poc', TargetPlatform.android, const Size(320, 533), true),
  ]) {
    TerminalModel mk() {
      final m = groupModel();
      if (poc) m.settings.pocPttEnabled = true;
      return m;
    }

    Future<void> de(WidgetTester t, String name, TerminalModel m, Widget home, {Future<void> Function(WidgetTester)? act, Brightness b = Brightness.light}) async {
      L.current = 'de';
      addTearDown(() => L.current = 'en');
      await _shot(t, '$v-$name', m, home, p: p, size: size, act: act, b: b);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    }

    testWidgets('$v 1 messages list', (t) async {
      await de(t, '1-nachrichten', mk(), const HomeScreen(initialTab: 3));
    });
    testWidgets('$v 2 new message, subscriber', (t) async {
      await de(t, '2-neu-issi', mk(), const NewMessageScreen(initialQuery: 'OE'));
    });
    testWidgets('$v 3 new message, group list', (t) async {
      await de(t, '3-neu-gssi', mk(), const NewMessageScreen(group: true));
    });
    testWidgets('$v 4 new message, typed GSSI', (t) async {
      await de(t, '4-neu-gssi-nummer', mk(), const NewMessageScreen(group: true, initialQuery: '4711'));
    });
    testWidgets('$v 5 group conversation', (t) async {
      await de(t, '5-gruppenchat', mk(), const ConversationScreen(peer: 91, title: 'Austria', group: true));
    });
    testWidgets('$v 6 group conversation dark', (t) async {
      await de(t, '6-gruppenchat-dunkel', mk(), const ConversationScreen(peer: 91, title: 'Austria', group: true), b: Brightness.dark);
    });
    testWidgets('$v 8 contacts, groups', (t) async {
      await de(t, '8-kontakte-gruppen', mk(), const HomeScreen(initialTab: 2), act: (t) async {
        await t.tap(find.text('Gruppen'));
      });
    });
    testWidgets('$v 7 radio, group menu', (t) async {
      await de(t, '7-funk-gruppenmenue', mk(), const HomeScreen(), act: (t) async {
        await t.tap(find.textContaining('Scan ·'));
      });
    });
  }
}
