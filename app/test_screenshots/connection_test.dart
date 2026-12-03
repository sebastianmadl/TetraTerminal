// Connection quality (bars in the pill, warning, sheet): screens for review (not part of `flutter test`).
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
  m.groupActivity[91] = GroupCallState(91, 2635277, null, 0, '7', since: ago(40));
  m.focusCallId = '7';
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


AppEvent _q({int? rtt, int missed = 0, int? jitter, int frames = 0, int late = 0, int stalls = 0}) =>
    AppEvent.linkQuality(rttMs: rtt, missed: missed, jitterMs: jitter, frames: frames, lateFrames: late, stalls: stalls);

/// A connection that got worse: the graph of the sheet.
void _history(TerminalModel m, List<int?> pings, {int? jitter, int late = 0, int stalls = 0}) {
  var missed = 0;
  for (final (i, ms) in pings.indexed) {
    missed = ms == null ? missed + 1 : 0;
    final last = i == pings.length - 1;
    m.handleEvent(_q(rtt: ms, missed: missed, jitter: last ? jitter : null, frames: last && jitter != null ? 100 : 0, late: last ? late : 0, stalls: last ? stalls : 0));
  }
}

const _fair = [52, 48, 55, 61, 49, 120, 230, 410, 380, 520, 640, 590, 300, 180, 250, 420, 610, 700, 520, 450, 430, 450];
const _poor = [60, 55, 300, 520, 640, 700, 810, null, 760, 690, 640];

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



  for (final (name, p, b, size, pings, sheet) in <(String, TargetPlatform, Brightness, Size?, List<int?>, bool)>[
    ('gut-iphone', TargetPlatform.iOS, Brightness.dark, null, [48, 52, 48], false),
    ('maessig-iphone-hell', TargetPlatform.iOS, Brightness.light, null, _fair, false),
    ('schlecht-iphone', TargetPlatform.iOS, Brightness.dark, null, _poor, false),
    ('schlecht-android', TargetPlatform.android, Brightness.dark, null, _poor, false),
    ('schlecht-poc', TargetPlatform.android, Brightness.dark, const Size(320, 533), _poor, false),
    ('details-iphone', TargetPlatform.iOS, Brightness.dark, null, _fair, true),
    ('details-iphone-hell', TargetPlatform.iOS, Brightness.light, null, _fair, true),
    ('details-android', TargetPlatform.android, Brightness.dark, null, _fair, true),
    ('details-poc', TargetPlatform.android, Brightness.dark, const Size(320, 533), _fair, true),
  ]) {
    testWidgets(name, (t) async {
      L.current = 'de';
      addTearDown(() => L.current = 'en');
      final m = _model();
      if (size != null) m.settings.pocPttEnabled = true;
      if (sheet) {
        m.handleEvent(const AppEvent.connected());
        m.handleEvent(const AppEvent.disconnected(reason: 'x'));
        m.handleEvent(const AppEvent.connected());
      }
      _history(m, pings, jitter: sheet ? 85 : (pings.length > 5 ? 70 : null), late: sheet ? 4 : (pings.length > 5 && pings.contains(null) ? 12 : 0), stalls: sheet ? 1 : 0);
      await _shot(t, 'verbindung-$name', m, const HomeScreen(), b: b, p: p, size: size, act: !sheet ? null : (t) async => t.tap(find.byType(LinkPill).first));
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    });
  }
}
