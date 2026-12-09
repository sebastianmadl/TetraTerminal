import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/model/terminal_model.dart';
import 'package:tetra_terminal/src/rust/api.dart';

class _Secrets implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// The blink codes of a PoC radio's status LED (MTP6650 Feature User Guide,
/// appendix A, table 29; transmitting stays red).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  const red = (color: 'tx', on: 0, off: 0);
  const green = (color: 'rx', on: 0, off: 0);
  const orange = (color: 'notice', on: 0, off: 0);

  TerminalModel model() {
    SharedPreferences.setMockInitialValues({});
    return TerminalModel(Settings()
      ..issi = 2320997
      ..pocPttEnabled = true
      ..ringIncoming = false
      ..talkgroups = [Talkgroup(91, '91 WW')]
      ..selectedGssi = 91);
  }

  setUp(() {
    Settings.isPocDevice = () => false;
    for (final c in const ['tetra/call', 'com.llfbandit.record/messages']) {
      messenger.setMockMethodCallHandler(MethodChannel(c), (_) async => null);
    }
  });

  testWidgets('connection: off when disconnected, red when out of service, red blinking while connecting, green flash online', (t) async {
    final m = model();
    expect(m.ledSignal, ledOff, reason: 'disconnected by the user');
    m.wantOnlineForTest = true;
    expect(m.ledSignal, red, reason: 'out of service');
    m.handleEvent(const AppEvent.connecting());
    expect(m.ledSignal, (color: 'tx', on: 500, off: 500));
    m.link = LinkState.online;
    expect(m.ledSignal, (color: 'rx', on: 50, off: 1950), reason: 'a 50 ms flash every 2 s, as measured on an MTP6650');
    m.settings.pocLedIdleSeconds = 30;
    expect(m.ledSignal, (color: 'rx', on: 50, off: 29950));
    m.settings.pocLedIdleSeconds = 3;
    expect(m.ledSignal, (color: 'rx', on: 50, off: 2950));
    // Powering up: orange for 2 s, then the state of the connection.
    m.ledStartingForTest();
    expect(m.ledSignal, orange);
    await t.pump(const Duration(seconds: 3));
    expect(m.ledSignal, (color: 'rx', on: 50, off: 2950));
  });

  testWidgets('calls: green in use, red on transmit, orange blinking for an incoming call, orange for a refused PTT', (t) async {
    final m = model()..link = LinkState.online;
    const idle = (color: 'rx', on: 50, off: 1950);
    m.handleEvent(const AppEvent.groupTxStarted(gssi: 91, talker: 2635277, talkerName: null, priority: 1, emergency: false, callId: 'c1'));
    m.handleEvent(const AppEvent.audioFocus(callId: 'c1'));
    expect(m.ledSignal, green);
    // PTT while someone talks: orange for as long as the card shows it; the call heard wins.
    m.handleEvent(const AppEvent.txDenied(reason: '2635277 is talking'));
    expect(m.ledSignal, green);
    m.handleEvent(const AppEvent.groupTxEnded(gssi: 91, callId: 'c1', cause: 0));
    m.handleEvent(const AppEvent.audioFocus(callId: null));
    expect(m.ledSignal, orange);
    await t.pump(const Duration(seconds: 4));
    expect(m.ledSignal, idle);
    m.handleEvent(const AppEvent.txGranted(callId: 'me'));
    expect(m.ledSignal, red);
    m.handleEvent(const AppEvent.txEnded(callId: 'me', preempted: false));
    expect(m.ledSignal, idle);
    // A private call: blinking orange while it rings, green once connected; our own call out does not blink.
    PrivateCallInfo call(String state, {bool incoming = true}) => PrivateCallInfo(
        id: 'p1', peer: 2629001, peerName: null, number: null, incoming: incoming, state: state, duplex: true, hook: true, priority: 1, floor: 'idle');
    m.handleEvent(AppEvent.privateCall(call: call('ringing')));
    expect(m.ledSignal, (color: 'notice', on: 250, off: 250));
    m.handleEvent(AppEvent.privateCall(call: call('connected')));
    expect(m.ledSignal, green);
    m.handleEvent(const AppEvent.privateCallEnded(callId: 'p1', peer: 2629001, cause: 0));
    m.handleEvent(AppEvent.privateCall(call: call('ringing', incoming: false)));
    expect(m.ledSignal, idle);
    m.handleEvent(const AppEvent.privateCallEnded(callId: 'p1', peer: 2629001, cause: 0));
    await t.pump(const Duration(seconds: 4));
  });

  test('the LED can be switched off and needs the radio buttons; the choice is stored', () async {
    final m = model()..link = LinkState.online;
    m.settings.pocLed = false;
    expect(m.ledSignal, ledOff);
    m.settings
      ..pocLed = true
      ..pocPttEnabled = false;
    expect(m.ledSignal, ledOff);
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    final fresh = await Settings.load();
    expect((fresh.pocLed, fresh.pocLedIdleSeconds), (true, 2.0));
    await (Settings()
          ..pocLed = false
          ..pocLedIdleSeconds = 10)
        .save();
    final back = await Settings.load();
    expect((back.pocLed, back.pocLedIdleSeconds), (false, 10.0));
    // Only 2 (MTP6650), 3, 5, 10 and 30 s; what 1.9.5 and 1.9.6 stored snaps to the nearest.
    expect(Settings.ledIdleChoices, [2.0, 3.0, 5.0, 10.0, 30.0]);
    expect([for (final v in [10, null, 0.2, 1.5, 2.6, 4.5, 7, 99]) Settings.validLedIdle(v)], [10.0, 2.0, 2.0, 2.0, 3.0, 5.0, 5.0, 30.0]);
  });
}
