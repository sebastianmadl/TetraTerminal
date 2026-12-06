import 'package:fake_async/fake_async.dart';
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
      ..sosKeyEnabled = false
      ..setPocProfile(PocProfile.customId);
    expect(d.pocSosKeyCode, PocProfile.hyteraP60.sosKey);
    expect(PocProfile.hyteraP60.sosKey, 132);
    d.pocSosKeyCode = 301;
    await d.save();
    final l = await Settings.load();
    expect((l.sosPriority, l.sosKeyEnabled, l.pocSosKeyCode), (12, false, 301));
    expect(l.sosGssi, isNull);
    l.sosGssi = 9;
    await l.save();
    expect((await Settings.load()).sosGssi, 9);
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
    await t.pumpWidget(const SizedBox());
    m.dispose();
  });
}
