import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/screens/messages_screen.dart';
import 'package:tetra_terminal/src/rust/api.dart';
import 'package:tetra_terminal/ui/theme.dart';

TerminalModel _model() {
  final s = Settings()
    ..issi = 2320997
    ..messageAlert = false
    ..talkgroups = [Talkgroup(91, 'Austria')];
  return TerminalModel(s)..link = LinkState.online;
}

Widget _app(TerminalModel m, Widget home) => ChangeNotifierProvider.value(
      value: m,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: home),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Settings.isPocDevice = () => false;
  });

  test('a stored group message keeps its group flag and sender; older entries read as private', () {
    final m = ChatMessage(peer: 91, outgoing: false, text: 'hi', status: MsgStatus.received, group: true, from: 2320972);
    final back = ChatMessage.fromJson(m.toJson());
    expect(back.group, isTrue);
    expect(back.from, 2320972);
    final old = ChatMessage.fromJson({'p': 2320972, 'o': false, 'x': 'hi', 's': 'received', 't': 0});
    expect(old.group, isFalse);
    expect(old.from, isNull);
  });

  test('a received group SDS is filed under the GSSI with its sender, a private one under the sender', () {
    final m = _model();
    m.handleEvent(const AppEvent.textReceived(from: 2320972, to: 4711, text: 'an alle', immediate: false));
    m.handleEvent(const AppEvent.textReceived(from: 2320415, to: 2320997, text: 'nur an dich', immediate: false));
    final g = m.messages.firstWhere((x) => x.text == 'an alle');
    expect((g.peer, g.group, g.from), (4711, true, 2320972));
    final p = m.messages.firstWhere((x) => x.text == 'nur an dich');
    expect((p.peer, p.group), (2320415, false));
    // A group that is not in the own list is still known as a group.
    expect(m.isGroupPeer(4711), isTrue);
    expect(m.isGroupPeer(2320415), isFalse);
    expect(conversationTitle(m, 4711), 'TG 4711');
  });

  test('sending: a typed GSSI is sent as a group message, an own talkgroup by itself', () {
    final m = _model();
    m.sendText(4711, 'gruppe', group: true);
    m.sendText(91, 'austria');
    m.sendText(2320972, 'privat');
    expect(m.messages.map((x) => (x.peer, x.group)).toList(), [(4711, true), (91, true), (2320972, false)]);
  });

  test('a text message takes a position report with it, when reports are on and wanted', () {
    Position fix() => Position(
        latitude: 47.85, longitude: 16.97, timestamp: DateTime(2026), accuracy: 5, altitude: 0, altitudeAccuracy: 0, heading: 0, headingAccuracy: 0, speed: 0, speedAccuracy: 0);
    bool sentWith(void Function(Settings s) set) {
      final m = _model();
      m.settings
        ..lipEnabled = true
        ..lipDestination = 200999;
      set(m.settings);
      m.location.last = fix();
      m.sendText(262993, 'wx');
      return m.location.lastSentAt != null;
    }

    expect(sentWith((s) {}), isTrue);
    expect(sentWith((s) => s.lipOnMessage = false), isFalse);
    expect(sentWith((s) => s.lipEnabled = false), isFalse);
    expect(sentWith((s) => s.lipDestination = 0), isFalse);
  });

  testWidgets('new message: the ISSI / GSSI choice decides what a typed number is', (t) async {
    final m = _model();
    await t.pumpWidget(_app(m, const NewMessageScreen(initialQuery: '4711')));
    expect(find.text('Write to 4711'), findsOneWidget);
    expect(find.text('Write to group 4711'), findsNothing);

    await t.tap(find.text('Group (GSSI)'));
    await t.pumpAndSettle();
    expect(find.text('Write to group 4711'), findsOneWidget);

    await t.tap(find.text('Write to group 4711'));
    await t.pumpAndSettle();
    expect(find.text('Group · GSSI 4711'), findsOneWidget);
    expect(find.text('To everyone in TG 4711 · no delivery report'), findsOneWidget);
  });

  testWidgets('group chat: the sender stands above the first of their messages in a row', (t) async {
    final m = _model();
    m.messages.addAll([
      ChatMessage(peer: 91, outgoing: false, text: 'eins', status: MsgStatus.received, group: true, from: 2320972),
      ChatMessage(peer: 91, outgoing: false, text: 'zwei', status: MsgStatus.received, group: true, from: 2320972),
      ChatMessage(peer: 91, outgoing: false, text: 'drei', status: MsgStatus.received, group: true, from: 2320415),
    ]);
    await t.pumpWidget(_app(m, const ConversationScreen(peer: 91, title: 'Austria', group: true)));
    await t.pump();
    expect(find.text('ISSI 2320972'), findsOneWidget);
    expect(find.text('ISSI 2320415'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
