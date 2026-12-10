import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/screens/settings_screen.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/glass.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/ui/theme.dart';

class _Secrets implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// What the model sent as PTT: (pressed, group, priority).
typedef Keyed = (bool, int?, int?);

(TerminalModel, List<Keyed>) _model({int? group = 91}) {
  SharedPreferences.setMockInitialValues({});
  Settings.secrets = _Secrets();
  final m = TerminalModel(Settings()
    ..talkgroups = [Talkgroup(91, '91 WW'), Talkgroup(92, 'Other')]
    ..selectedGssi = group)
    ..link = LinkState.online;
  final sent = <Keyed>[];
  m.pttSink = (pressed, g, priority) => sent.add((pressed, g, priority));
  return (m, sent);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  setUp(() => Settings.isPocDevice = () => false);
  tearDown(() => L.current = 'en');

  test('SOS held for 2 s keys the radio at emergency priority and keeps it keyed; 2 s again ends it', () {
    fakeAsync((a) {
      final (m, sent) = _model();

      // Let go too early: nothing happens.
      m.sosKeyDown();
      a.elapse(const Duration(milliseconds: 1900));
      expect(m.sosHoldSince, isNotNull);
      m.sosKeyUp();
      a.elapse(const Duration(seconds: 1));
      expect(m.sosActive, isFalse);
      expect(sent, isEmpty);
      expect(m.sosHoldSince, isNull);

      m.sosKeyDown();
      a.elapse(const Duration(seconds: 2));
      m.sosKeyUp();
      expect(m.sosActive, isTrue);
      expect(sent, [(true, 91, 15)]);
      m.handleEvent(const AppEvent.txGranted(callId: 'sos1'));
      expect(m.transmitting, isTrue);
      expect(m.liveStatus()['emergency'], isTrue);

      // The PTT key, the PTT button and tap-to-talk change nothing now.
      m.pttDown();
      m.pttUp();
      m.togglePtt();
      a.elapse(const Duration(seconds: 30));
      expect(sent, [(true, 91, 15)], reason: 'stays keyed, nothing is released or keyed twice');
      expect(m.transmitting, isTrue);

      // A short press of SOS does not end it either.
      m.sosKeyDown();
      a.elapse(const Duration(seconds: 1));
      m.sosKeyUp();
      expect(m.sosActive, isTrue);

      m.sosKeyDown();
      a.elapse(const Duration(seconds: 2));
      expect(m.sosActive, isFalse);
      expect(sent.last, (false, null, null));
      m.handleEvent(const AppEvent.txEnded(callId: 'sos1', preempted: false));
      a.elapse(const Duration(seconds: 10));
      expect(sent.length, 2, reason: 'no more keying once SOS is off');
      expect(m.liveStatus()['emergency'], isFalse);

      // PTT works as before.
      m.pttDown();
      expect(sent.last, (true, 91, null));
      m.dispose();
    });
  });

  test('PDC680: the radio\'s long press of the SOS key switches SOS at once, on and off', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      // The radio reports the key only on release: press and release come
      // together (DK7TD's log), then the long press.
      m.sosKeyDown();
      m.sosKeyUp();
      m.sosLongPress();
      expect(m.sosActive, isTrue, reason: 'no hold time of the app on top of the radio\'s');
      expect(sent, [(true, 91, 15)]);
      expect(m.sosHoldSince, isNull);
      m.handleEvent(const AppEvent.txGranted(callId: 'sos1'));
      a.elapse(const Duration(seconds: 5));
      expect(m.sosActive, isTrue);
      m.sosLongPress();
      expect(m.sosActive, isFalse);
      expect(sent.last, (false, null, null));
      m.dispose();
    });
  });

  test('SOS takes the channel again when it is lost, and keeps asking while it is busy', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      m.setSos(true);
      m.handleEvent(const AppEvent.txGranted(callId: 'a'));
      sent.clear();

      // Pre-empted by another emergency call.
      m.handleEvent(const AppEvent.txEnded(callId: 'a', preempted: true));
      a.elapse(const Duration(milliseconds: 400));
      expect(sent, [(true, 91, 15)]);
      // Refused while the other one talks: no denial card, asked again every 2 s.
      m.handleEvent(const AppEvent.txDenied(reason: '2635277 is talking'));
      expect(m.pttDenied, isNull);
      a.elapse(const Duration(seconds: 4));
      expect(sent.length, greaterThanOrEqualTo(3));
      expect(sent.every((k) => k == (true, 91, 15)), isTrue);
      m.handleEvent(const AppEvent.txGranted(callId: 'b'));
      final n = sent.length;
      a.elapse(const Duration(seconds: 10));
      expect(sent.length, n, reason: 'transmitting: nothing more to ask for');

      // Link lost: nothing is keyed while offline, and again once back online.
      m.handleEvent(const AppEvent.txEnded(callId: 'b', preempted: false));
      m.handleEvent(const AppEvent.disconnected(reason: 'connection closed'));
      a.elapse(const Duration(seconds: 10));
      expect(sent.length, n);
      expect(m.sosActive, isTrue);
      m.handleEvent(const AppEvent.connected());
      expect(sent.length, n + 1);
      m.setSos(false);
      m.dispose();
    });
  });

  test('the SOS priority is the one chosen in the settings', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      m.settings.sosPriority = 13;
      m.setSos(true);
      expect(sent, [(true, 91, 13)]);
      m.setSos(false);
      m.dispose();
    });
  });

  test('PTT held at normal priority when SOS comes on: released, then keyed as SOS', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      m.pttDown();
      m.handleEvent(const AppEvent.txGranted(callId: 'n'));
      m.setSos(true);
      expect(sent, [(true, 91, null), (false, null, null), (true, 91, 15)]);
      m.handleEvent(const AppEvent.txEnded(callId: 'n', preempted: false));
      m.handleEvent(const AppEvent.txGranted(callId: 's'));
      // Releasing the PTT key afterwards does not end the SOS transmission.
      m.pttUp();
      a.elapse(const Duration(seconds: 10));
      expect(sent.length, 3);
      expect(m.transmitting, isTrue);
      m.setSos(false);
      m.dispose();
    });
  });

  test('SOS needs a talkgroup, stays on it, and ends when going offline by hand', () {
    fakeAsync((a) {
      final (none, sentNone) = _model(group: null);
      none.setSos(true);
      expect(none.sosActive, isFalse);
      expect(sentNone, isEmpty);
      expect(none.toast, isNotNull);
      none.dispose();

      final (m, sent) = _model();
      m.setSos(true);
      m.selectGroup(92);
      a.flushMicrotasks();
      expect(m.selectedGssi, 91);
      m.goOffline();
      a.flushMicrotasks();
      expect(m.sosActive, isFalse);
      expect(sent.first, (true, 91, 15));
      a.elapse(const Duration(seconds: 5));
      m.dispose();
    });
  });

  test('an own SOS talkgroup: the radio moves there for the emergency call, and back afterwards', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      m.settings.sosGssi = 92;
      m.setSos(true);
      a.flushMicrotasks();
      expect(m.selectedGssi, 92);
      expect(sent, [(true, 92, 15)]);
      m.handleEvent(const AppEvent.txGranted(callId: 's'));
      // Still no way off the SOS group by hand.
      m.selectGroup(91);
      a.flushMicrotasks();
      expect(m.selectedGssi, 92);
      m.setSos(false);
      a.flushMicrotasks();
      expect(m.selectedGssi, 91);
      expect(sent.last, (false, null, null));

      // The SOS group is the selected one anyway: nothing to move.
      m.handleEvent(const AppEvent.txEnded(callId: 's', preempted: false));
      m.settings.sosGssi = 91;
      m.setSos(true);
      m.setSos(false);
      a.flushMicrotasks();
      expect(m.selectedGssi, 91);

      // No group selected, but an SOS group: SOS works.
      m.settings
        ..selectedGssi = null
        ..sosGssi = 92;
      sent.clear();
      m.setSos(true);
      a.flushMicrotasks();
      expect(m.sosActive, isTrue);
      expect(sent, [(true, 92, 15)]);
      m.setSos(false);
      a.elapse(const Duration(seconds: 5));
      m.dispose();
    });
  });

  testWidgets('SOS has its own settings page: talkgroup, priority, button and key', (t) async {
    final (m, _) = _model();
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: const SosSettings()),
    ));
    expect(find.text('SOS talkgroup'), findsOneWidget);
    expect(find.text('Selected talkgroup'), findsOneWidget);
    expect(find.text('SOS priority'), findsOneWidget);
    expect(find.text('SOS button on the radio screen'), findsOneWidget);

    await t.tap(find.text('SOS talkgroup'));
    await t.pumpAndSettle();
    await t.tap(find.text('Other · 92'));
    await t.pumpAndSettle();
    expect(m.settings.sosGssi, 92);
    expect(find.text('Other'), findsOneWidget);

    await t.tap(find.text('P13'));
    await t.pump();
    expect(m.settings.sosPriority, 13);
  });

  test('settings: priority 15 and the SOS key by default, saved; the P60 profile knows its SOS key', () async {
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    final d = await Settings.load();
    expect((d.sosPriority, d.sosKeyEnabled, d.pocSosKeyCode), (15, true, 0));
    d
      ..sosPriority = 12
      ..sosPressMs = 3500
      ..sosKeyEnabled = false
      ..setPocProfile(PocProfile.customId);
    expect(d.pocSosKeyCode, PocProfile.hyteraP60.sosKey);
    expect(PocProfile.hyteraP60.sosKey, 132);
    d.pocSosKeyCode = 301;
    await d.save();
    final l = await Settings.load();
    expect((l.sosPriority, l.sosKeyEnabled, l.pocSosKeyCode), (12, false, 301));
    expect(l.sosPressMs, 3500);
    expect(l.sosGssi, isNull);
    l.sosGssi = 9;
    await l.save();
    expect((await Settings.load()).sosGssi, 9);
  });

  testWidgets('iPhone: the PTT button stays above the floating tab bar, with and without the alarm bar', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    t.view.physicalSize = const Size(390, 844) * 2;
    t.view.devicePixelRatio = 2;
    t.view.padding = const FakeViewPadding(top: 47 * 2, bottom: 34 * 2);
    addTearDown(t.view.reset);
    final (m, _) = _model();
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
    ));
    await t.pump(const Duration(milliseconds: 400));
    final bar = t.getRect(find.byType(GlassTabBar));
    expect(t.getRect(find.text('PTT')).bottom, lessThan(bar.top));
    expect(t.getRect(find.byType(SosButton)).bottom, lessThan(bar.top));

    m.setSos(true);
    await t.pump();
    expect(find.byKey(const ValueKey('sos-banner')), findsOneWidget);
    expect(t.getRect(find.byType(SosButton)).bottom, lessThan(bar.top));
    // The alarm bar takes the status bar inset; the page below starts right under it.
    expect(t.getRect(find.byKey(const ValueKey('sos-banner'))).top, 0);
    m.setSos(false);
    await t.pump(const Duration(seconds: 3));
    await t.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
    m.dispose();
  });

  for (final (name, size) in [('phone', const Size(412, 915)), ('PoC radio', const Size(320, 533))]) {
    testWidgets('Android $name: the buttons sit right above the navigation bar, with and without the alarm bar', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      t.view.padding = const FakeViewPadding(top: 24 * 2, bottom: 24 * 2);
      addTearDown(t.view.reset);
      final (m, _) = _model();
      await t.pumpWidget(ChangeNotifierProvider.value(
        value: m,
        child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
      ));
      await t.pump(const Duration(milliseconds: 400));
      double gap() => t.getRect(find.byType(NavigationBar)).top - t.getRect(find.byType(SosButton)).bottom;
      expect(gap(), inInclusiveRange(0, 50), reason: 'no system inset is added a second time above the bar');
      m.setSos(true);
      await t.pump();
      expect(gap(), inInclusiveRange(0, 50));
      m.setSos(false);
      await t.pump(const Duration(seconds: 3));
      await t.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
      m.dispose();
    });
  }

  testWidgets('PoC radio: while the SOS key is held a bar runs on top, gone when let go, the alarm bar after 2 s', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    t.view.physicalSize = const Size(320, 533) * 2;
    t.view.devicePixelRatio = 2;
    t.view.padding = const FakeViewPadding(top: 24 * 2);
    addTearDown(t.view.reset);
    L.current = 'de';
    final (m, _) = _model();
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.dark), home: const HomeScreen()),
    ));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('sos-arming')), findsNothing);

    m.sosKeyDown();
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('sos-arming')), findsOneWidget);
    expect(find.text('SOS startet: weiter halten'), findsOneWidget);
    final bar = t.widget<LinearProgressIndicator>(find.descendant(of: find.byKey(const ValueKey('sos-arming')), matching: find.byType(LinearProgressIndicator)));
    expect(bar.value, closeTo(.5, .05));
    m.sosKeyUp();
    await t.pump();
    expect(find.byKey(const ValueKey('sos-arming')), findsNothing);
    expect(m.sosActive, isFalse);

    m.sosKeyDown();
    await t.pump();
    await t.pump(const Duration(milliseconds: 2100));
    expect(find.byKey(const ValueKey('sos-arming')), findsNothing);
    expect(find.byKey(const ValueKey('sos-banner')), findsOneWidget);
    m.sosKeyUp();
    m.setSos(false);
    await t.pump(const Duration(seconds: 3));
    await t.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
    m.dispose();
  });

  test('remote stop: SOS goes off, is not keyed again, and the server gets cleared:true', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      final acks = <bool>[];
      m.emergencyAckSink = acks.add;
      m.setSos(true);
      m.handleEvent(const AppEvent.txGranted(callId: 'c1'));
      expect((m.sosActive, m.transmitting), (true, true));
      sent.clear();

      m.handleEvent(const AppEvent.emergencyCleared(issi: 2040001, by: 'dispatch'));
      expect(m.sosActive, isFalse);
      expect(m.sosClearedAt, isNotNull);
      expect(sent, [(false, null, null)], reason: 'PTT let go, as on a normal release');
      expect(acks, [true]);

      // The transmission ends; nothing keys the radio again, not after 300 ms
      // and not on the two second retry.
      m.handleEvent(const AppEvent.txEnded(callId: 'c1', preempted: false));
      a.elapse(const Duration(seconds: 5));
      expect(sent, [(false, null, null)]);
      expect(m.sosClearedAt, isNotNull);
      a.elapse(const Duration(seconds: 4));
      expect(m.sosClearedAt, isNull, reason: 'the notice goes by itself');

      // No lock: SOS starts again by hand.
      m.sosKeyDown();
      a.elapse(m.sosHold);
      m.sosKeyUp();
      expect(m.sosActive, isTrue);
      expect(sent.last, (true, 91, 15));
      m.dispose();
    });
  });

  test('remote stop without an SOS: cleared:false, nothing shown; a hold running at that moment does not switch SOS back on', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      final acks = <bool>[];
      m.emergencyAckSink = acks.add;
      m.handleEvent(const AppEvent.emergencyCleared(issi: 2040001));
      expect(acks, [false]);
      expect((m.sosActive, m.sosClearedAt), (false, null));
      expect(sent, isEmpty);

      m.setSos(true);
      m.sosKeyDown(); // the user is ending it too
      a.elapse(const Duration(seconds: 1));
      m.handleEvent(const AppEvent.emergencyCleared(issi: 2040001, by: 'dispatch'));
      a.elapse(const Duration(seconds: 3));
      expect(m.sosActive, isFalse);
      expect(acks, [false, true]);
      m.dispose();
    });
  });

  test('a group call received at priority 15 is an emergency call, 14 is not', () {
    fakeAsync((a) {
      final (m, _) = _model();
      m.handleEvent(const AppEvent.groupTxStarted(gssi: 91, talker: 2040002, talkerName: null, priority: 15, emergency: true, callId: 'e1'));
      expect(m.groupActivity[91]!.emergency, isTrue);
      m.handleEvent(const AppEvent.groupTxEnded(gssi: 91, callId: 'e1', cause: 0));
      m.handleEvent(const AppEvent.groupTxStarted(gssi: 91, talker: 2040002, talkerName: null, priority: 14, emergency: false, callId: 'e2'));
      expect(m.groupActivity[91]!.emergency, isFalse);
      m.dispose();
    });
  });

  test('the hold time is a setting: 0.5 to 5 s, kept over a restart', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      m.settings.sosPressMs = 500;
      m.sosKeyDown();
      a.elapse(const Duration(milliseconds: 400));
      expect(m.sosActive, isFalse);
      a.elapse(const Duration(milliseconds: 150));
      expect(m.sosActive, isTrue);
      m.sosKeyUp();
      m.settings.sosPressMs = 5000;
      m.sosKeyDown();
      a.elapse(const Duration(milliseconds: 4900));
      expect(m.sosActive, isTrue);
      a.elapse(const Duration(milliseconds: 200));
      expect(m.sosActive, isFalse);
      m.sosKeyUp();
      expect(sent, isNotEmpty);
      m.dispose();
    });
    expect(Settings().sosPressMs, 2000);
    expect(Settings.validSosPress(100), 500);
    expect(Settings.validSosPress(99999), 5000);
    expect(Settings.validSosPress(1700), 1500);
    expect(Settings.validSosPress('x'), 2000);
    L.current = 'de';
    expect(secs(500), '0,5 s');
    L.current = 'en';
    expect((secs(500), secs(2000)), ('0.5 s', '2 s'));
  });

  testWidgets('the alarm bar and the status card show SOS while it is active', (t) async {
    L.current = 'de';
    final (m, _) = _model();
    await t.pumpWidget(ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(builder: (context) {
            final on = context.watch<TerminalModel>().sosActive;
            return Column(children: [if (on) const SosBanner(), const NowCard(), const SosButton()]);
          }),
        ),
      ),
    ));
    expect(find.byKey(const ValueKey('sos-banner')), findsNothing);
    expect(find.text('SOS'), findsOneWidget);

    // Held on the button for 2 s.
    final g = await t.startGesture(t.getCenter(find.byType(SosButton)));
    await t.pump(const Duration(milliseconds: 1000));
    expect(m.sosActive, isFalse);
    await t.pump(const Duration(milliseconds: 1100));
    await g.up();
    await t.pump();
    expect(m.sosActive, isTrue);
    expect(find.byKey(const ValueKey('sos-banner')), findsOneWidget);
    expect(find.text('SOS AKTIV'), findsOneWidget);
    expect(find.text('Wartet auf den Kanal auf 91 WW'), findsOneWidget);
    expect(find.text('SOS · wartet auf den Kanal'), findsOneWidget);

    m.handleEvent(const AppEvent.txGranted(callId: 's'));
    await t.pump();
    expect(find.text('Sendet auf 91 WW · P15'), findsOneWidget);
    expect(find.text('SOS · Du sprichst'), findsOneWidget);

    // Held on the alarm bar for 2 s: off again.
    final b = await t.startGesture(t.getCenter(find.byKey(const ValueKey('sos-banner'))));
    await t.pump(const Duration(milliseconds: 2100));
    await b.up();
    await t.pump();
    expect(m.sosActive, isFalse);
    expect(find.byKey(const ValueKey('sos-banner')), findsNothing);
    m.handleEvent(const AppEvent.txEnded(callId: 's', preempted: false));
    await t.pump(const Duration(seconds: 3));

    // Ended from the server: the bar goes, the card says so for a few seconds.
    m.emergencyAckSink = (_) {};
    m.setSos(true);
    await t.pump();
    expect(find.byKey(const ValueKey('sos-banner')), findsOneWidget);
    m.handleEvent(const AppEvent.emergencyCleared(issi: 2040001, by: 'dispatch'));
    await t.pump();
    expect(find.byKey(const ValueKey('sos-banner')), findsNothing);
    expect(find.byKey(const ValueKey('sos-cleared')), findsOneWidget);
    expect(find.text('Von der Leitstelle beendet'), findsOneWidget);
    await t.pump(const Duration(seconds: 9));
    expect(find.byKey(const ValueKey('sos-cleared')), findsNothing);
    await t.pumpWidget(const SizedBox());
    m.dispose();
  });
}
