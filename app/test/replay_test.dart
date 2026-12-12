import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/replay_ui.dart';
import 'package:tetra_terminal/screens/settings_screen.dart';
import 'package:tetra_terminal/screens/talkgroups_screen.dart';
import 'package:tetra_terminal/services/replay.dart';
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

typedef Keyed = (bool, int?, int?);

(TerminalModel, List<Keyed>) _model({int replay = 3}) {
  SharedPreferences.setMockInitialValues({});
  Settings.secrets = _Secrets();
  final m = TerminalModel(Settings()
    ..talkgroups = [Talkgroup(91, '91 WW'), Talkgroup(92, 'Other')]
    ..selectedGssi = 91)
    ..link = LinkState.online;
  m.setReplayCount(replay);
  final sent = <Keyed>[];
  m.pttSink = (pressed, g, priority) => sent.add((pressed, g, priority));
  return (m, sent);
}

ReplayClip _clip(String id, {int talker = 2320972}) => ReplayClip(callId: id, gssi: 91, talker: talker);

Int16List _frame([int v = 0]) => Int16List(480)..fillRange(0, 480, v);

/// One heard group transmission of [frames] frames on call [id].
void _over(TerminalModel m, String id, {int frames = 3, int gssi = 91, int talker = 2320972}) {
  m.handleEvent(AppEvent.groupTxStarted(gssi: gssi, talker: talker, talkerName: null, priority: 1, emergency: false, callId: id));
  m.handleEvent(AppEvent.audioFocus(callId: id));
  for (var i = 0; i < frames; i++) {
    m.handleEvent(AppEvent.audio(callId: id, pcm: _frame(i)));
  }
  m.handleEvent(AppEvent.groupTxEnded(gssi: gssi, callId: id, cause: 0));
  m.handleEvent(const AppEvent.audioFocus(callId: null));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  setUp(() => Settings.isPocDevice = () => false);
  tearDown(() => L.current = 'en');

  group('ReplayBuffer', () {
    test('off keeps nothing', () {
      final b = ReplayBuffer();
      b.started(_clip('a'));
      b.audio('a', _frame());
      b.ended('a');
      expect(b.clips, isEmpty);
    });

    test('a ring of the last N, newest first: the oldest is overwritten', () {
      final b = ReplayBuffer()..capacity = 2;
      for (final id in ['a', 'b', 'c']) {
        b.started(_clip(id));
        b.audio(id, _frame());
        b.ended(id);
      }
      expect(b.clips.map((c) => c.callId), ['c', 'b']);
    });

    test('frames are kept by reference, not copied', () {
      final b = ReplayBuffer()..capacity = 1;
      final f = _frame(7);
      b.started(_clip('a'));
      b.audio('a', f);
      b.ended('a');
      expect(identical(b.clips.single.frames.single, f), isTrue);
      expect(b.clips.single.length, const Duration(milliseconds: 60));
    });

    test('audio of a call never announced (private call) and silent overs are not kept', () {
      final b = ReplayBuffer()..capacity = 3;
      b.audio('private', _frame());
      b.ended('private');
      b.started(_clip('silent'));
      b.ended('silent');
      expect(b.clips, isEmpty);
    });

    test('kept up to 3 minutes per transmission', () {
      final b = ReplayBuffer()..capacity = 1;
      b.started(_clip('long'));
      for (var i = 0; i < 3100; i++) {
        b.audio('long', _frame()); // 3100 x 60 ms = 3:06
      }
      b.ended('long');
      expect(b.clips.single.length, ReplayBuffer.maxLength);
    });

    test('fewer slots trim the oldest; off drops everything', () {
      final b = ReplayBuffer()..capacity = 5;
      for (final id in ['a', 'b', 'c']) {
        b.started(_clip(id));
        b.audio(id, _frame());
        b.ended(id);
      }
      b.capacity = 2;
      expect(b.clips.map((c) => c.callId), ['c', 'b']);
      b.capacity = 0;
      expect(b.clips, isEmpty);
      expect(b.enabled, isFalse);
    });

    test('a dropped link keeps what was heard so far', () {
      final b = ReplayBuffer()..capacity = 2;
      b.started(_clip('a'));
      b.audio('a', _frame());
      b.endAll();
      expect(b.clips.single.callId, 'a');
    });
  });

  test('the setting is stored and defaults to off', () async {
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    expect((await Settings.load()).replayCount, 0);
    final s = Settings()..replayCount = 7;
    await s.save();
    expect((await Settings.load()).replayCount, 7);
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonDecode(prefs.getString(prefs.getKeys().single)!) as Map<String, dynamic>;
    await prefs.setString(prefs.getKeys().single, jsonEncode({...raw, 'replayCount': 99}));
    expect((await Settings.load()).replayCount, 10, reason: 'clamped');
  });

  test('the model keeps heard group overs only: not unheard scan calls, not private calls', () {
    final (m, _) = _model();
    _over(m, 'c1', talker: 2320972);
    // A call on another group that was not in focus (not heard).
    m.handleEvent(const AppEvent.groupTxStarted(gssi: 92, talker: 2629001, talkerName: null, priority: 1, emergency: false, callId: 'c2'));
    m.handleEvent(AppEvent.audio(callId: 'c2', pcm: _frame()));
    m.handleEvent(const AppEvent.groupTxEnded(gssi: 92, callId: 'c2', cause: 0));
    // Private call audio.
    m.handleEvent(const AppEvent.audioFocus(callId: 'p1'));
    m.handleEvent(AppEvent.audio(callId: 'p1', pcm: _frame()));
    expect(m.replay.clips.map((c) => c.callId), ['c1']);
    expect(m.replay.clips.single.frames.length, 3);
    expect(m.replay.clips.single.talker, 2320972);
    expect(m.replay.clips.single.groupName, '91 WW');
  });

  test('off: the model keeps nothing', () {
    final (m, _) = _model(replay: 0);
    _over(m, 'c1');
    expect(m.replay.clips, isEmpty);
  });

  test('replay plays and ends by itself; refused while a call is heard', () {
    fakeAsync((a) {
      final (m, _) = _model();
      _over(m, 'c1');
      final clip = m.replay.clips.single;
      expect(m.playReplay(clip), isTrue);
      expect(m.replaying, same(clip));
      a.elapse(const Duration(seconds: 1));
      expect(m.replaying, isNull);

      m.handleEvent(const AppEvent.groupTxStarted(gssi: 91, talker: 1, talkerName: null, priority: 1, emergency: false, callId: 'c2'));
      m.handleEvent(const AppEvent.audioFocus(callId: 'c2'));
      expect(m.playReplay(clip), isFalse);
      expect(m.replaying, isNull);
      m.dispose();
    });
  });

  test('live audio and PTT stop a replay', () {
    fakeAsync((a) {
      final (m, sent) = _model();
      // A long over, so the replay is still running when interrupted.
      _over(m, 'c1', frames: 100);
      final clip = m.replay.clips.single;

      m.playReplay(clip);
      m.handleEvent(const AppEvent.groupTxStarted(gssi: 91, talker: 1, talkerName: null, priority: 1, emergency: false, callId: 'c2'));
      m.handleEvent(const AppEvent.audioFocus(callId: 'c2'));
      expect(m.replaying, isNotNull, reason: 'only audio that is played stops it');
      m.handleEvent(AppEvent.audio(callId: 'c2', pcm: _frame()));
      expect(m.replaying, isNull);
      m.handleEvent(const AppEvent.groupTxEnded(gssi: 91, callId: 'c2', cause: 0));
      m.handleEvent(const AppEvent.audioFocus(callId: null));

      m.playReplay(clip);
      expect(m.replaying, isNotNull);
      m.pttDown();
      expect(sent.last.$1, isTrue);
      expect(m.replaying, isNull);
      m.dispose();
    });
  });

  testWidgets('Settings › Audio has the replay slider, off by default', (t) async {
    final (m, _) = _model(replay: 0);
    await t.pumpWidget(ChangeNotifierProvider.value(value: m, child: MaterialApp(theme: buildTheme(Brightness.light), home: const AudioSettings())));
    await t.scrollUntilVisible(find.text('Last transmissions'), 200);
    expect(find.text('Last transmissions'), findsOneWidget);
    expect(find.text('Off'), findsWidgets);
    m.setReplayCount(4);
    await t.pump();
    expect(m.replay.capacity, 4);
  });

  testWidgets('the replay button shows only with replay on; the sheet lists and plays', (t) async {
    final (m, _) = _model(replay: 0);
    Widget app() => ChangeNotifierProvider.value(
        value: m, child: MaterialApp(theme: buildTheme(Brightness.light), home: const Scaffold(body: SingleChildScrollView(child: LastTalkers()))));
    await t.pumpWidget(app());
    expect(find.byKey(const ValueKey('replay-button')), findsNothing);

    m.setReplayCount(5);
    _over(m, 'c1', talker: 2320972);
    await t.pump();
    expect(find.text('REPLAY · 1'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('replay-button')));
    await t.pumpAndSettle();
    expect(find.byType(ReplaySheet), findsOneWidget);
    expect(find.text('0:00'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('replay-c1')));
    await t.pump();
    expect(m.replaying?.callId, 'c1');
    await t.tap(find.byKey(const ValueKey('replay-c1')));
    await t.pump();
    expect(m.replaying, isNull);
    await t.pump(const Duration(seconds: 30)); // scan hold of the over runs out
  });
}
