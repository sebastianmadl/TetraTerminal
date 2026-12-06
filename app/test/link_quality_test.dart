import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/connection_ui.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/services/link_quality.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/ui/theme.dart';

AppEvent _q({int? rtt, int missed = 0, int? jitter, int frames = 0, int late = 0, int stalls = 0}) =>
    AppEvent.linkQuality(rttMs: rtt, missed: missed, jitterMs: jitter, frames: frames, lateFrames: late, stalls: stalls);

TerminalModel _model() {
  SharedPreferences.setMockInitialValues({});
  return TerminalModel(Settings()
    ..serverUrl = 'https://brew.example/brew/'
    ..username = '2320997'
    ..issi = 2320997
    ..talkgroups = [Talkgroup(91, '91 WW')]
    ..selectedGssi = 91)
    ..link = LinkState.online;
}

Widget _app(TerminalModel m) => ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus', 'flutter.baseflow.com/geolocator']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  tearDown(() => L.current = 'en');

  group('level', () {
    late DateTime now;
    late LinkQuality q;
    setUp(() {
      now = DateTime(2026, 12, 3, 12);
      q = LinkQuality(clock: () => now);
    });
    void ping(int? ms, {int missed = 0}) {
      now = now.add(const Duration(seconds: 2));
      q.add(rttMs: ms, missed: missed);
    }

    test('nothing measured: unknown', () {
      expect(q.level, isNull);
      expect(q.pingMs, isNull);
    });

    test('the usual round trip sets the level, with wide limits', () {
      for (final (ms, level) in [(30, 4), (124, 4), (125, 3), (249, 3), (250, 2), (499, 2), (500, 1), (3000, 1)]) {
        q = LinkQuality(clock: () => now);
        ping(ms);
        expect(q.level, level, reason: '$ms ms');
      }
    });

    test('one slow ping among fast ones does not change the level', () {
      for (final ms in [50, 60, 55, 52, 58, 54, 51, 57, 53, 56, 50, 54, 52, 57, 51, 55, 53, 56, 52, 54, 900]) {
        ping(ms);
      }
      expect(q.typicalMs, lessThan(60));
      expect(q.pingJitterMs, lessThan(LinkQuality.unevenMs));
      expect(q.level, 3, reason: 'the spike costs one bar at most');
      expect(q.pingMs, 900, reason: 'the figure is the last measurement');
    });

    test('a steady connection is very good however the voice arrived', () {
      // Sebastian's iPhone on 5G, 2026-12-03: ping 54 ms, 24 "drop-outs".
      for (var i = 0; i < 20; i++) {
        now = now.add(const Duration(seconds: 2));
        q.add(rttMs: 50 + i % 5, missed: 0, jitterMs: 90, frames: 30, late: 10, stalls: 2);
      }
      expect(q.level, 4);
      expect((q.latePercent, q.stalls), (33, 40), reason: 'still shown as figures');
    });

    test('pings that jump about lower the level', () {
      for (final ms in [60, 110, 50, 100, 55, 105]) {
        ping(ms);
      }
      expect(q.pingJitterMs, inInclusiveRange(40, 99));
      expect(q.level, 3);
      for (final ms in [60, 260, 70, 270, 60, 250]) {
        ping(ms);
      }
      expect(q.pingJitterMs, inInclusiveRange(100, 199));
      expect(q.level, 2);
      for (final ms in [400, 60, 420, 80, 450, 70, 430, 60]) {
        ping(ms);
      }
      expect(q.pingJitterMs, greaterThanOrEqualTo(200));
      expect(q.level, 1);
    });

    test('a ping without an answer: poor, two in a row: no answer', () {
      ping(50);
      ping(null, missed: 1);
      expect(q.level, 1);
      expect(q.pingMs, isNull);
      ping(null, missed: 2);
      expect(q.level, 0);
      ping(50);
      expect(q.level, 4);
    });

    test('no answer from the first ping on', () {
      ping(null, missed: 1);
      expect(q.level, 0);
    });

    test('voice figures cover the last minute, drop-outs five minutes', () {
      ping(50);
      q.add(rttMs: 50, missed: 0, jitterMs: 80, frames: 100, late: 50, stalls: 3);
      now = now.add(const Duration(seconds: 50));
      ping(50);
      expect((q.voiceJitterMs, q.latePercent, q.stalls), (80, 50, 3));
      now = now.add(const Duration(seconds: 20));
      ping(50);
      expect((q.voiceJitterMs, q.latePercent, q.stalls), (null, null, 3));
      now = now.add(const Duration(minutes: 5));
      ping(50);
      expect(q.stalls, 0);
    });

    test('old measurements say nothing', () {
      ping(50);
      now = now.add(const Duration(seconds: 31));
      expect(q.level, isNull);
      expect(q.pingMs, isNull);
    });

    test('the graph keeps the last 30 pings', () {
      for (var i = 0; i < 40; i++) {
        ping(i);
      }
      expect(q.pings.length, LinkQuality.keep);
      expect(q.pings.last.ms, 39);
    });

    test('reconnects count connections lost by themselves, not those ended by hand', () {
      q.connected();
      expect(q.reconnects, 0);
      ping(50);
      q.disconnected();
      expect(q.level, isNull, reason: 'measurements of the old connection are gone');
      q.connected();
      expect(q.reconnects, 1);
      q.disconnected(byHand: true);
      q.connected();
      expect(q.reconnects, 1);
    });
  });

  test('the model shows the level only while online and notifies when it changes', () {
    final m = _model();
    var told = 0, measured = 0;
    m.addListener(() => told++);
    m.quality.addListener(() => measured++);
    m.handleEvent(_q(rtt: 50));
    expect((m.qualityLevel, m.weakConnection, told, measured), (4, false, 1, 1));
    m.handleEvent(_q(rtt: 60));
    expect((told, measured), (1, 2), reason: 'same level: only the figures are told');
    m.handleEvent(_q(missed: 1));
    expect((m.qualityLevel, m.weakConnection, told), (1, true, 2));
    m.handleEvent(const AppEvent.disconnected(reason: 'connection closed'));
    expect((m.qualityLevel, m.weakConnection), (null, false));
    m.handleEvent(const AppEvent.connected());
    expect(m.quality.reconnects, 0, reason: 'the first Connected event this model saw');
    m.handleEvent(const AppEvent.disconnected(reason: 'connection closed'));
    m.handleEvent(const AppEvent.connected());
    expect(m.quality.reconnects, 1);
  });

  testWidgets('the pill shows bars once measured and names a poor connection', (t) async {
    L.current = 'de';
    final m = _model();
    await t.pumpWidget(_app(m));
    expect(find.byType(SignalBars), findsNothing);
    expect(find.text('Online'), findsOneWidget);

    m.handleEvent(_q(rtt: 50));
    await t.pump();
    expect(t.widget<SignalBars>(find.byType(SignalBars)).level, 4);
    expect(find.text('Online'), findsOneWidget);
    expect(find.byKey(const ValueKey('weak-connection')), findsNothing);

    for (var i = 0; i < 4; i++) {
      m.handleEvent(_q(rtt: 1200));
    }
    await t.pump();
    expect(t.widget<SignalBars>(find.byType(SignalBars)).level, 1);
    expect(find.text('Schlecht'), findsOneWidget);
    expect(find.text('Online'), findsNothing);
    // The radio screen explains missing audio.
    expect(find.byKey(const ValueKey('weak-connection')), findsOneWidget);
    expect(find.text('Schwache Internetverbindung'), findsOneWidget);
    expect(find.textContaining('Ping 1200 ms · schwankt um '), findsOneWidget);

    m.handleEvent(_q(missed: 2));
    await t.pump();
    expect(find.text('Keine Antwort'), findsOneWidget);
    expect(find.text('Keine Antwort vom Server'), findsOneWidget);
  });

  for (final (name, platform, size) in [
    ('iPhone', TargetPlatform.iOS, const Size(390, 844)),
    ('Android phone', TargetPlatform.android, const Size(390, 844)),
    ('PoC radio', TargetPlatform.android, const Size(320, 533)),
  ]) {
    testWidgets('$name: the pill opens the sheet, the buttons stay in view', (t) async {
      debugDefaultTargetPlatformOverride = platform;
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      L.current = 'de';
      final m = _model();
      await t.pumpWidget(_app(m));
      m.handleEvent(_q(rtt: 350, jitter: 85, frames: 100, late: 4, stalls: 1));
      await t.pump();
      await t.tap(find.byType(LinkPill).first);
      await t.pumpAndSettle();

      expect(find.text('Verbindung: Mäßig'), findsOneWidget);
      expect(find.text('350 ms'), findsOneWidget);
      expect(find.text('4 %'), findsOneWidget);
      final screen = Offset.zero & size;
      final android = platform == TargetPlatform.android;
      for (final key in ['disconnect', if (android) 'quit']) {
        final r = t.getRect(find.byKey(ValueKey(key)));
        expect(screen.contains(r.topLeft) && screen.contains(r.bottomRight - const Offset(1, 1)), isTrue, reason: '$key at $r');
      }
      if (!android) expect(find.byKey(const ValueKey('quit')), findsNothing);
      expect(find.text(size.height < 600 ? 'Beenden' : 'App beenden'), android ? findsOneWidget : findsNothing);

      // New figures arrive while it is open.
      m.handleEvent(_q(rtt: 70));
      await t.pump();
      expect(find.text('70 ms'), findsOneWidget);
      expect(find.text('580 ms'), findsNothing, reason: 'the variation needs three pings');

      // Disconnect asks once, then closes the sheet.
      await t.tap(find.byKey(const ValueKey('disconnect')));
      await t.pumpAndSettle();
      expect(find.text('Vom Server trennen?'), findsOneWidget);
      if (android) {
        // The one answer sits in the middle of the sheet.
        final answer = find.text('Trennen').last;
        expect(t.widget<Text>(answer).textAlign, TextAlign.center);
        expect((t.getCenter(answer).dx - size.width / 2).abs(), lessThan(2));
      }
      await t.tap(find.text('Trennen').last);
      await t.pumpAndSettle();
      expect(m.link, LinkState.offline);
      expect(find.byType(ConnectionSheet), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
