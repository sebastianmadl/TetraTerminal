import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/contacts.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/status.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/home_screen.dart';
import 'package:tetra_terminal/screens/messages_screen.dart';
import 'package:tetra_terminal/screens/status_ui.dart';
import 'package:tetra_terminal/screens/talkgroups_screen.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/l10n.dart';
import 'package:tetra_terminal/ui/theme.dart';

const _list = '{"list":[{"value":32769,"name":"Einsatzbereit","color":"green"},'
    '{"value":32770,"name":"Auf Anfahrt","color":"blue"}],"dispatch":[9001,9000]}';

TerminalModel _model({bool offered = true, bool list = true}) {
  SharedPreferences.setMockInitialValues({});
  final m = TerminalModel(Settings()
    ..issi = 2320997
    ..name = 'OE1SXM'
    ..messageAlert = false
    ..talkgroups = [Talkgroup(91, '91 WW')]
    ..selectedGssi = 91)
    ..link = LinkState.online;
  m.contacts.radioIdForTest = {2635277: (callsign: 'DA6HFS', firstName: 'Holger')};
  if (offered) m.handleEvent(const AppEvent.extensions(offered: ['emergency-clear', 'status-msg']));
  if (offered && list) m.handleEvent(const AppEvent.statusList(json: _list));
  return m;
}

Widget _app(TerminalModel m, Widget home) => ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.dark), home: home),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in ['com.llfbandit.record/messages', 'flutter_pcm_sound/methods', 'dev.fluttercommunity.plus/wakelock_plus']) {
    messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  tearDown(() => L.current = 'en');

  test('the list: bad entries are skipped, unknown colours are none, broken JSON is no list', () {
    final l = StatusList.parse('{"list":[{"value":32769,"name":"A","color":"pink","x":1},{"value":1,"name":"too low"},'
        '{"value":61440,"name":"too high"},{"value":32770,"name":"  "},{"value":32771,"name":"${'x' * 50}"}],"dispatch":[9001,"9",0],"new":true}')!;
    expect(l.entries.map((e) => e.value), [0x8001, 0x8003]);
    expect(l.entries.first.color, StatusColor.none);
    expect(l.entries.last.name.length, 40);
    expect(l.dispatch, [9001]);
    expect(StatusList.parse('{broken'), isNull);
    expect(StatusList.parse('{}')!.isEmpty, isTrue);
  });

  test('"Set status" only with the offer, a list on this connection, and a non-empty list', () {
    expect(_model(offered: false).canSetStatus, isFalse);
    expect(_model(list: false).canSetStatus, isFalse);
    final m = _model();
    expect(m.canSetStatus, isTrue);
    m.handleEvent(const AppEvent.statusList(json: '{"list":[],"dispatch":[9001]}'));
    expect(m.canSetStatus, isFalse, reason: 'an empty list hides it');
    m.handleEvent(const AppEvent.statusList(json: _list));
    // Reconnect: the names stay, "Set status" waits for the new list.
    m.handleEvent(const AppEvent.connecting());
    m.handleEvent(const AppEvent.connected());
    expect(m.canSetStatus, isFalse);
    expect(m.statusName(0x8002), 'Auf Anfahrt');
    m.handleEvent(const AppEvent.statusList(json: _list));
    expect(m.canSetStatus, isTrue);
    m.handleEvent(const AppEvent.statusList(json: '{nope'));
    expect(m.statusList.entries, hasLength(2), reason: 'a broken list changes nothing');
  });

  test('names: list, reserved values, otherwise hex', () {
    final m = _model();
    expect(m.statusName(0x8001), 'Einsatzbereit');
    expect(m.statusName(0x9000), '0x9000');
    expect(m.statusName(0xFEFF), 'Call back request');
    expect(m.statusName(0xFE05), 'Not reachable');
    expect(m.statusName(0xFE07), 'Refused');
    L.current = 'de';
    expect(m.statusName(0xFEFC), 'Dringende Rückrufbitte');
  });

  test('sending files the status in its conversation and makes it the own status', () {
    final m = _model();
    final sent = <(int, int)>[];
    m.statusSink = (to, s) => sent.add((to, s));
    m.sendStatus(9001, 0x8002);
    expect(sent, [(9001, 0x8002)]);
    expect(m.myStatus!.statusValue, 0x8002);
    expect(m.myStatus!.peer, 9001);
    expect(m.myStatus!.statusState, StatusState.sent);
    m.handleEvent(const AppEvent.connecting());
    m.sendStatus(9001, 0x8001);
    expect(sent, hasLength(1), reason: 'not without a list on this connection');
  });

  test('answers: accepted, not reachable, refused; only from that address and within 30 s', () {
    final m = _model();
    m.statusSink = (_, __) {};
    m.sendStatus(9001, 0x8001);
    m.handleEvent(const AppEvent.statusAnswer(from: 9002, code: statusAck));
    expect(m.myStatus!.statusState, StatusState.sent);
    m.handleEvent(const AppEvent.statusAnswer(from: 9001, code: statusAck));
    expect(m.myStatus!.statusState, StatusState.accepted);
    m.sendStatus(2635277, 0x8002);
    m.handleEvent(const AppEvent.statusAnswer(from: 2635277, code: statusNotReachable));
    expect(m.myStatus!.statusState, StatusState.unreachable);
    m.sendStatus(2635277, 0x8001);
    m.handleEvent(const AppEvent.statusAnswer(from: 2635277, code: 0xFE07));
    expect(m.myStatus!.statusState, StatusState.refused);
    // Too late: an old status keeps "sent".
    m.messages.add(ChatMessage(peer: 9000, outgoing: true, text: '', status: MsgStatus.sent, statusValue: 0x8001, time: DateTime.now().subtract(const Duration(seconds: 31))));
    m.handleEvent(const AppEvent.statusAnswer(from: 9000, code: statusAck));
    expect(m.messages.last.statusState, StatusState.sent);
  });

  testWidgets('a status for us: in the sender\'s conversation, unread, big over the card for 5 s', (t) async {
    final m = _model();
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8001, acked: false, assign: false));
    final msg = m.messages.last;
    expect((msg.peer, msg.statusValue, msg.unread, msg.group), (2635277, 0x8001, true, false));
    expect(m.statusShown?.status, 0x8001);
    await t.pumpWidget(_app(m, const Scaffold(body: Column(children: [NowCard()]))));
    expect(find.byKey(const ValueKey('status-shown')), findsOneWidget);
    expect(find.text('Einsatzbereit'), findsOneWidget);
    expect(find.text('Status from DA6HFS'), findsOneWidget);
    await t.pump(const Duration(seconds: 5, milliseconds: 100));
    expect(find.byKey(const ValueKey('status-shown')), findsNothing);
    // To a group: filed under the group with the sender.
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 91, status: 0x9000, acked: true, assign: false));
    expect((m.messages.last.peer, m.messages.last.from, m.messages.last.group), (91, 2635277, true));
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('a call back request waits on the Radio tab until called or dismissed', (t) async {
    final m = _model();
    int? called;
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: statusCallback, acked: false, assign: false));
    expect(m.statusShown, isNull);
    expect(m.callbackRequest?.from, 2635277);
    await t.pumpWidget(_app(m, Scaffold(body: TalkgroupsScreen(onCall: (i) => called = i))));
    expect(find.byKey(const ValueKey('callback-request')), findsOneWidget);
    await t.tap(find.text('Call'));
    await t.pump();
    expect(called, 2635277);
    expect(find.byKey(const ValueKey('callback-request')), findsNothing);
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: statusCallbackUrgent, acked: false, assign: false));
    await t.pump();
    expect(find.text('Urgent call back request'), findsOneWidget);
    await t.tap(find.byTooltip('Dismiss'));
    await t.pump();
    expect(m.callbackRequest, isNull);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('a status from the dispatcher is named "Dispatch" and becomes the own status; others do not', (t) async {
    final m = _model();
    m.statusSink = (_, __) {};
    m.sendStatus(9001, 0x8001);
    await t.pumpWidget(_app(m, const Scaffold(body: TalkgroupsScreen())));
    expect(t.widget<Text>(find.byKey(const ValueKey('my-status'))).data, 'Einsatzbereit');
    // From a radio (to us or to a group) or a reserved value: the own status stays.
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8002, acked: false, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 91, status: 0x8002, acked: true, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 9001, to: 2320997, status: statusCallback, acked: false, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 91, status: statusCallback, acked: true, assign: false));
    expect(m.myStatus!.statusValue, 0x8001);
    expect(m.messages.any((x) => x.setsOwnStatus), isFalse);
    // PDF 5.1: sender ISSI 9000 (in dispatch) sends 0x8002 to the app: our status now.
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 2320997, status: 0x8002, acked: false, assign: false));
    await t.pump();
    expect((m.messages.last.peer, m.messages.last.outgoing, m.messages.last.unread), (9000, false, true));
    expect(m.myStatus!.statusValue, 0x8002);
    expect(t.widget<Text>(find.byKey(const ValueKey('my-status'))).data, 'Auf Anfahrt');
    expect(find.text('Status from Dispatch'), findsOneWidget);
    expect(find.text('9000 · 0x8002'), findsOneWidget);
    expect(m.nameOf(9000), 'Dispatch');
    expect(m.nameOf(2635277), 'DA6HFS');
    expect(m.nameOf(4711), 'ISSI 4711');
    // Kept across a restart; our next own status wins again; a contact's name wins over "Dispatch".
    final back = ChatMessage.fromJson(jsonDecode(jsonEncode(m.messages.last.toJson())) as Map<String, dynamic>);
    expect(back.setsOwnStatus, isTrue);
    m.sendStatus(9001, 0x8001);
    expect(m.myStatus!.statusValue, 0x8001);
    // The dispatcher sends one to a group of ours: we follow, filed under the group.
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 91, status: 0x8002, acked: true, assign: false));
    expect((m.messages.last.peer, m.messages.last.group, m.messages.last.setsOwnStatus), (91, true, true));
    expect(m.myStatus!.statusValue, 0x8002);
    // A dispatch console (9001, not the server's sender address) sends to the
    // group: only shown, the server does not book it either.
    m.handleEvent(const AppEvent.statusReceived(from: 9001, to: 91, status: 0x8001, acked: true, assign: false));
    expect((m.messages.last.setsOwnStatus, m.myStatus!.statusValue), (false, 0x8002));
    // brew-server 26.12.40 marks what the dashboard assigns: the field decides,
    // whatever the sender address is.
    m.handleEvent(const AppEvent.statusReceived(from: 4711, to: 91, status: 0x8001, acked: false, assign: true));
    expect((m.messages.last.setsOwnStatus, m.myStatus!.statusValue), (true, 0x8001));
    m.handleEvent(const AppEvent.statusReceived(from: 4711, to: 2320997, status: statusCallback, acked: true, assign: true));
    expect(m.messages.last.setsOwnStatus, isFalse, reason: 'never a reserved value');
    // What we sent ourselves does not come back as an order.
    m.settings.issi = 9000;
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 91, status: 0x8002, acked: true, assign: true));
    expect(m.messages.last.setsOwnStatus, isFalse);
    m.settings.issi = 2320997;
    m.contacts.contacts.add(Contact(9000, 'LS Wien'));
    expect(m.nameOf(9000), 'LS Wien');
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('a status assigned by the dispatcher lights the PoC LED orange for 5 s', (t) async {
    final m = _model();
    m.settings.pocPttEnabled = true;
    const orange = (color: 'notice', on: 0, off: 0);
    const idle = (color: 'rx', on: 100, off: 9900);
    expect(m.ledSignal, idle);
    // From a radio, to a group, a reserved value: no notice.
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8002, acked: true, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 91, status: 0x8002, acked: true, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 2320997, status: statusCallback, acked: true, assign: false));
    expect((m.statusAssigned, m.ledSignal), (false, idle));
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 2320997, status: 0x8002, acked: true, assign: false));
    expect((m.statusAssigned, m.ledSignal), (true, orange));
    await t.pump(const Duration(seconds: 4));
    expect(m.ledSignal, orange);
    // A second one starts the 5 s again.
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 2320997, status: 0x8001, acked: true, assign: false));
    await t.pump(const Duration(seconds: 4));
    expect(m.ledSignal, orange);
    await t.pump(const Duration(seconds: 2));
    expect((m.statusAssigned, m.ledSignal), (false, idle));
    // Radio buttons off: the LED is not ours.
    m.handleEvent(const AppEvent.statusReceived(from: 9000, to: 2320997, status: 0x8002, acked: true, assign: false));
    m.settings.pocPttEnabled = false;
    expect(m.ledSignal, ledOff);
    await t.pump(const Duration(seconds: 6));
  });

  test('a status to us is acknowledged with 0xFE00 unless switched off; never answers, acked statuses or groups', () {
    final m = _model();
    final sent = <(int, int)>[];
    m.statusSink = (to, s) => sent.add((to, s));
    expect(Settings().statusAutoAck, isTrue, reason: 'on by default');
    m.settings.statusAutoAck = false;
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8001, acked: false, assign: false));
    expect(sent, isEmpty);
    m.settings.statusAutoAck = true;
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 91, status: 0x8001, acked: false, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8001, acked: true, assign: false));
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0xFE07, acked: false, assign: false));
    expect(sent, isEmpty);
    m.handleEvent(const AppEvent.statusReceived(from: 2635277, to: 2320997, status: 0x8002, acked: false, assign: false));
    expect(sent, [(2635277, statusAck)]);
    expect(m.messages.where((x) => x.outgoing), isEmpty, reason: 'the acknowledgement is no own status');
  });

  test('status messages and their answers are stored; the list per connection profile', () async {
    final msg = ChatMessage(peer: 9001, outgoing: true, text: '', status: MsgStatus.delivered, statusValue: 0x8002)..statusAnswer = statusAck;
    final back = ChatMessage.fromJson(jsonDecode(jsonEncode(msg.toJson())) as Map<String, dynamic>);
    expect((back.statusValue, back.statusAnswer, back.statusState), (0x8002, statusAck, StatusState.accepted));
    final m = _model();
    await Future<void>.delayed(Duration.zero);
    final key = 'status.v1.${m.settings.activeId}';
    expect(StatusList.parse((await SharedPreferences.getInstance()).getString(key)!)!.entries, hasLength(2));
    m.statusList = const StatusList();
    await m.loadStatusList();
    expect(m.statusName(0x8001), 'Einsatzbereit');
  });

  testWidgets('variant A: own status under the callsign, a tap opens the list, a tap sends to the first dispatch address', (t) async {
    final m = _model(list: false);
    final sent = <(int, int)>[];
    m.statusSink = (to, s) => sent.add((to, s));
    await t.pumpWidget(_app(m, const Scaffold(body: TalkgroupsScreen())));
    expect(find.byKey(const ValueKey('my-status')), findsNothing, reason: 'nothing without the list');
    m.handleEvent(const AppEvent.statusList(json: _list));
    await t.pump();
    expect(find.text('Set status'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('my-status')));
    await t.pumpAndSettle();
    expect(find.byType(StatusSheet), findsOneWidget);
    expect(find.text('Dispatch · 9001'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('status-32770')));
    await t.pumpAndSettle();
    expect(sent, [(9001, 0x8002)]);
    expect(find.byType(StatusSheet), findsNothing);
    expect(find.text('Auf Anfahrt'), findsOneWidget);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('variant C: the flag in a conversation sends to that peer, the status shows as a chip', (t) async {
    final m = _model();
    final sent = <(int, int)>[];
    m.statusSink = (to, s) => sent.add((to, s));
    await t.pumpWidget(_app(m, const ConversationScreen(peer: 2635277, title: 'DA6HFS')));
    await t.tap(find.byTooltip('Send status'));
    await t.pumpAndSettle();
    expect(find.text('DA6HFS · 2635277'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('status-32769')));
    await t.pumpAndSettle();
    expect(sent, [(2635277, 0x8001)]);
    expect(find.byType(StatusBubble), findsOneWidget);
    m.handleEvent(const AppEvent.statusAnswer(from: 2635277, code: statusNotReachable));
    await t.pump();
    expect(find.text('not reachable'), findsOneWidget);
    // No offer: no flag.
    m.handleEvent(const AppEvent.connecting());
    await t.pump();
    expect(find.byTooltip('Send status'), findsNothing);
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('the Messages tab has the flag only with status-msg', (t) async {
    final m = _model(offered: false);
    await t.pumpWidget(_app(m, const Scaffold(body: MessagesScreen())));
    expect(find.byTooltip('Set status'), findsNothing);
    m.handleEvent(const AppEvent.extensions(offered: ['status-msg']));
    m.handleEvent(const AppEvent.statusList(json: _list));
    await t.pump();
    expect(find.byTooltip('Set status'), findsOneWidget);
  });
}
