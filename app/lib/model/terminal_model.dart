import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:poc_ptt/poc_ptt.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/audio_io.dart';
import '../services/call_alert.dart';
import '../services/link_quality.dart';
import '../services/live_status.dart';
import '../ui/l10n.dart';
import '../services/location_service.dart';
import '../services/ptt_input.dart';
import '../services/replay.dart';
import '../services/tx_capture_store.dart';
import '../src/rust/api.dart';
import 'contacts.dart';
import 'settings.dart';
import 'status.dart';

enum LinkState { offline, connecting, online }

/// Colour ('tx' red, 'rx' green, 'notice' orange, 'off') and blink times in
/// milliseconds (0 / 0 = steady) of a PoC radio's status LED.
typedef LedSignal = ({String color, int on, int off});
const LedSignal ledOff = (color: 'off', on: 0, off: 0);

/// Why the network or the core refused PTT. The core words a busy group as
/// "<ISSI> is talking" (tetra_core/src/calls.rs); that ISSI is [talker].
class PttDenial {
  PttDenial(this.reason, {DateTime? at})
      : at = at ?? DateTime.now(),
        talker = int.tryParse(RegExp(r'^(\d+) is talking$').firstMatch(reason)?.group(1) ?? '');
  final String reason;
  final DateTime at;
  final int? talker;

  /// The reason in the UI language (the core sends English text).
  String get text => switch (reason) {
        'other party is talking' => tr('Other party is talking'),
        'no talkgroup selected' => tr('No talkgroup selected'),
        'private call not connected' => tr('Private call not connected'),
        _ => reason,
      };
}

class GroupCallState {
  GroupCallState(this.gssi, this.talker, this.talkerName, this.priority, this.callId, {DateTime? since}) : since = since ?? DateTime.now();
  final int gssi;
  /// When the talker started (for the "talking for 0:12" timer).
  final DateTime since;
  final int talker;
  final String? talkerName;
  final int priority;
  final String callId;
  bool get emergency => priority >= 15;
}

/// What the server lets this terminal do on a group (`group-access`).
enum GroupAccess { open, listen, refused }

enum MsgStatus { sending, sent, networkAccepted, delivered, failed, received }

class ChatMessage {
  ChatMessage({required this.peer, required this.outgoing, required this.text, required this.status, this.localId, this.immediate = false, this.group = false, this.from, this.statusValue, DateTime? time})
      : time = time ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'p': peer,
        'o': outgoing,
        'x': text,
        's': status.name,
        't': time.millisecondsSinceEpoch,
        if (immediate) 'i': true,
        if (unread) 'u': true,
        if (group) 'g': true,
        if (from != null) 'f': from,
        if (statusValue != null) 'sv': statusValue,
        if (statusAnswer != null) 'sa': statusAnswer,
        if (setsOwnStatus) 'so': true,
      };

  /// A stored message. One that was still being sent when the app closed
  /// never got its answer: it shows as failed.
  static ChatMessage fromJson(Map<String, dynamic> j) {
    final status = MsgStatus.values.firstWhere((v) => v.name == j['s'], orElse: () => MsgStatus.received);
    return ChatMessage(
      peer: j['p'] as int,
      outgoing: j['o'] as bool? ?? false,
      text: j['x'] as String? ?? '',
      status: status == MsgStatus.sending ? MsgStatus.failed : status,
      immediate: j['i'] as bool? ?? false,
      group: j['g'] as bool? ?? false,
      from: j['f'] as int?,
      statusValue: j['sv'] as int?,
      time: DateTime.fromMillisecondsSinceEpoch(j['t'] as int? ?? 0),
    )
      ..unread = j['u'] as bool? ?? false
      ..statusAnswer = j['sa'] as int?
      ..setsOwnStatus = j['so'] as bool? ?? false;
  }

  final int peer; // ISSI or GSSI of the conversation
  /// Addressed to a group (GSSI): no delivery report, sender shown per message.
  final bool group;
  /// Sender of a received group message (in a private chat it is [peer]).
  final int? from;
  /// A pre-coded status (`status-msg`) instead of a text.
  final int? statusValue;
  /// The network's answer to a status we sent (0xFE00 to 0xFE1F), once it came.
  int? statusAnswer;
  final bool outgoing;
  final String text;
  final bool immediate;
  final int? localId;
  MsgStatus status;
  final DateTime time;

  /// A received message the user has not seen in its conversation yet.
  bool unread = false;

  /// A status the dispatcher (one of the server's dispatch addresses) sent
  /// to our ISSI: it becomes our own status, like one we set ourselves
  /// (Sebastian 2026-12-07).
  bool setsOwnStatus = false;

  bool get isStatus => statusValue != null;
  StatusState get statusState => statusStateOf(statusAnswer);
}

/// A network the server links to (Multi Network, `SERVICE_NETWORKS`).
class LinkedNetwork {
  const LinkedNetwork(this.mcc, this.mnc, this.name, {this.up = true, this.own = false});
  final int mcc;
  final int mnc;
  final String name;
  final bool up;
  /// The server's own network.
  final bool own;
  String get mni => '$mcc-$mnc';
}

class RemoteLocation {
  RemoteLocation(this.issi, this.location, this.reason) : time = DateTime.now();
  final int issi;
  final LocationInfo location;
  final int? reason;
  final DateTime time;
}

/// App-wide state over the Rust `TetraClient`.
class TerminalModel extends ChangeNotifier with WidgetsBindingObserver {
  TerminalModel(this.settings);

  Settings settings;
  final audio = AudioIO();
  final live = LiveStatus();
  final callAlert = CallAlert();
  /// Muted on the system call screen (iOS) during a full-duplex call.
  bool _callMuted = false;
  final contacts = ContactBook();
  final callLog = CallLog();

  /// The last received group transmissions, to hear them again (Settings ›
  /// Audio › Replay). Memory only.
  final replay = ReplayBuffer();

  /// The clip being replayed, and how far (0..1) for the replay sheet. The
  /// progress has its own listeners so playing never rebuilds the screens.
  ReplayClip? replaying;
  final replayProgress = ValueNotifier<double>(0);
  Timer? _replayTimer;
  int _replayFrame = 0;
  /// Open call log entries by call id, to set the duration when they end.
  final Map<String, CallLogEntry> _openLog = {};
  DateTime? _privateConnectedAt;

  /// Name to show for an ISSI (own contact, name sent by the radio, RadioID).
  /// One of the server's dispatch addresses (status list) without a name of
  /// its own reads "Dispatch": a status from there comes from the dispatcher.
  String nameOf(int issi, {String? sentName}) {
    final title = contacts.identity(issi, sentName: sentName).title;
    return title == 'ISSI $issi' && statusList.dispatch.contains(issi) ? tr('Dispatch') : title;
  }
  ({String title, String sub}) identityOf(int issi, {String? sentName}) => contacts.identity(issi, sentName: sentName);
  late final location = LocationService(
    (loc, reason) => _client?.sendLocation(to: settings.lipDestination, location: loc, reason: reason),
    onChange: notifyListeners,
  );

  TetraClient? _client;

  /// Basestation control channel (Basestation login mode only): DGNA.
  TetraControl? _control;
  bool controlOnline = false;
  String? controlError;
  LinkState link = LinkState.offline;
  String? lastError;

  /// Connection quality (ping, voice arrival). It tells its own listeners
  /// about every measurement; the model only when [LinkQuality.level] changes.
  final quality = LinkQuality();
  int? _qualityLevel;
  int _qualityWatchers = 0;

  /// The level to show: only while online.
  int? get qualityLevel => link == LinkState.online ? quality.level : null;

  /// The connection is poor enough to explain missing audio.
  bool get weakConnection => (qualityLevel ?? 4) <= 1;

  /// While the figures are on screen the core measures every 2 s.
  void watchQuality(bool on) {
    _qualityWatchers = (_qualityWatchers + (on ? 1 : -1)).clamp(0, 99);
    _client?.setFastProbe(fast: _qualityWatchers > 0);
  }

  /// The user wants to be online (connected and not disconnected by hand).
  bool _wantOnline = false;

  /// When the current connection to the server came up; null while not online.
  DateTime? connectedSince;

  /// Brew extensions the server offered on the current connection.
  List<String> extensions = const [];
  bool get multiNetwork => extensions.contains('mni');

  // ───────── pre-coded status (`status-msg`) ─────────

  /// The server's status list, kept per connection profile so old entries
  /// keep their names offline. Replaced by every list the server sends.
  StatusList statusList = const StatusList();

  /// A list came on the current connection: only then is "Set status" offered.
  bool statusListFresh = false;

  /// "Set status" is on offer: the server offered `status-msg`, sent its list
  /// on this connection, and the list is not empty.
  bool get canSetStatus => link == LinkState.online && extensions.contains(extStatusMsg) && statusListFresh && !statusList.isEmpty;

  /// Our own status with its message: the last one we sent, or a newer one
  /// the dispatcher assigned to us from the server.
  ChatMessage? get myStatus => messages.reversed.where((m) => m.isStatus && isUserStatus(m.statusValue!) && (m.outgoing || m.setsOwnStatus)).firstOrNull;

  /// Name of a status: from the list, the reserved ones by meaning, else hex.
  String statusName(int v) {
    final e = statusList.entry(v);
    if (e != null) return e.name;
    return switch (v) {
      statusEmergency => tr('Emergency'),
      statusCallback => tr('Call back request'),
      statusCallbackUrgent => tr('Urgent call back request'),
      statusAck => tr('Acknowledged'),
      statusNotReachable => tr('Not reachable'),
      _ when isStatusAnswer(v) => tr('Refused'),
      _ => statusHex(v),
    };
  }

  /// A status that came in, shown over the status card for [statusShowTime].
  ({int from, int to, int status, DateTime at})? statusShown;
  Timer? _statusShownTimer;
  static const statusShowTime = Duration(seconds: 5);

  /// A call back request that waits for the user (until called or dismissed).
  ({int from, bool urgent, DateTime at})? callbackRequest;

  void dismissCallback() {
    callbackRequest = null;
    notifyListeners();
  }

  /// Test hook: takes outgoing statuses instead of the core.
  @visibleForTesting
  void Function(int to, int status)? statusSink;

  void _sendStatus(int to, int status) {
    final sink = statusSink;
    if (sink != null) return sink(to, status);
    _client?.sendStatus(to: to, status: status);
  }

  /// Sends [status] to [to] (ISSI or GSSI) and files it in that conversation.
  void sendStatus(int to, int status) {
    if (!canSetStatus) return;
    HapticFeedback.selectionClick();
    messages.add(ChatMessage(peer: to, outgoing: true, text: '', status: MsgStatus.sent, statusValue: status, group: isGroupPeer(to)));
    _messagesChanged();
    // As with a text: the position first, so the network knows where the status comes from.
    if (settings.lipEnabled && settings.lipOnMessage && settings.lipDestination > 0) location.sendNow(LipReason.user);
    _sendStatus(to, status);
    unawaited(_saveStatusList());
    notifyListeners();
  }

  void _statusReceived(int from, int to, int status, bool acked, bool assign) {
    final peer = to == settings.issi ? from : to;
    // Assigned by the dispatcher from the server, to us or to a group of
    // ours: that is our status now. The server says so with `assign`
    // (brew-server 26.12.40); an older one is known by its sender address,
    // the last of the dispatch addresses. A status from a radio is only shown.
    final assigned = isUserStatus(status) && from != settings.issi && (assign || from == statusList.dispatch.lastOrNull);
    messages.add(ChatMessage(peer: peer, outgoing: false, text: '', status: MsgStatus.received, statusValue: status, group: peer != from, from: from)
      ..unread = openConversation != peer
      ..setsOwnStatus = assigned);
    if (assigned) _noteStatusAssigned();
    _messagesChanged();
    if (isCallbackRequest(status) && to == settings.issi) {
      callbackRequest = (from: from, urgent: status == statusCallbackUrgent, at: DateTime.now());
    } else {
      statusShown = (from: from, to: to, status: status, at: DateTime.now());
      _statusShownTimer?.cancel();
      _statusShownTimer = Timer(statusShowTime, () {
        statusShown = null;
        notifyListeners();
      });
    }
    HapticFeedback.mediumImpact();
    if (settings.messageAlert) {
      final group = settings.talkgroups.where((t) => t.gssi == peer).firstOrNull;
      final sender = nameOf(from);
      unawaited(callAlert.message(peer: peer, title: group != null ? '$sender · ${group.name}' : sender, text: '${tr('Status')}: ${statusName(status)}', assigned: assigned));
    }
    // Acknowledge only when the user wants it, never an answer, never when the
    // network answered already, and only for a status to us (TTR 001-01 11.2).
    if (settings.statusAutoAck && !acked && !isStatusAnswer(status) && to == settings.issi) _sendStatus(from, statusAck);
  }

  void _statusAnswer(int from, int code) {
    final cutoff = DateTime.now().subtract(statusAnswerWindow);
    final m = messages.reversed.where((m) => m.outgoing && m.isStatus && m.peer == from && m.statusAnswer == null && m.time.isAfter(cutoff)).firstOrNull;
    if (m == null) return;
    m.statusAnswer = code;
    m.status = code == statusAck ? MsgStatus.delivered : MsgStatus.failed;
    _messagesChanged();
  }

  /// How long an answer still belongs to a status (the core uses the same).
  static const statusAnswerWindow = Duration(seconds: 30);

  String get _statusKey => 'status.v1.${settings.activeId}';

  Future<void> loadStatusList() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_statusKey);
      statusList = (raw == null ? null : StatusList.parse(raw)) ?? const StatusList();
    } catch (_) {
      statusList = const StatusList();
    }
  }

  Future<void> _saveStatusList() async {
    try {
      await (await SharedPreferences.getInstance()).setString(_statusKey, jsonEncode(statusList.toJson()));
    } catch (_) {}
  }

  /// Group access from the server (`group-access`): groups that are not open
  /// to us, and with managed talkgroups the listed ones (null = not managed).
  Map<int, GroupAccess> groupAccess = const {};
  Set<int>? managedGroups;

  GroupAccess accessOf(Talkgroup t) {
    final a = groupAccess[t.gssi];
    if (a != null) return a;
    // Managed talkgroups: groups of another network are not checked against the list.
    if (managedGroups != null && !t.otherNetwork && !managedGroups!.contains(t.gssi)) return GroupAccess.refused;
    return GroupAccess.open;
  }

  /// May we talk on the selected group (PTT)? Emergency calls always pass.
  bool get mayTalkOnSelected {
    final g = _scanTalkGssi ?? settings.selectedGssi;
    final t = settings.talkgroups.where((t) => t.gssi == g).firstOrNull;
    return t == null || accessOf(t) == GroupAccess.open;
  }

  /// Multi Network: the server's own network first, then the linked ones.
  List<LinkedNetwork> networks = const [];

  String networkName(int mcc, int mnc) {
    if (mcc == 0 && mnc == 0) return tr('Home network');
    return networks.where((n) => n.mcc == mcc && n.mnc == mnc).firstOrNull?.name ?? '$mcc-$mnc';
  }

  /// Active transmissions per talkgroup.
  final Map<int, GroupCallState> groupActivity = {};
  String? myTxCallId;
  DateTime? myTxSince;
  PrivateCallInfo? privateCall;
  String? focusCallId;
  final List<ChatMessage> messages = [];
  final Map<int, RemoteLocation> locations = {};
  int _nextLocalId = 1;
  String? toast;

  /// The last PTT denial, shown over the status card for [deniedShowTime]
  /// (null when none is showing). [PttDenial.talker] is the ISSI holding the
  /// floor when the group was busy.
  PttDenial? pttDenied;
  Timer? _deniedTimer;
  static const deniedShowTime = Duration(seconds: 3);

  void _showDenied(String reason) {
    pttDenied = PttDenial(reason);
    _deniedTimer?.cancel();
    _deniedTimer = Timer(deniedShowTime, () {
      pttDenied = null;
      notifyListeners();
    });
  }

  void _clearDenied() {
    _deniedTimer?.cancel();
    pttDenied = null;
  }

  /// A dispatcher ended our SOS from the server (extension
  /// `emergency-clear`): when, shown over the status card for
  /// [sosClearedShowTime]. SOS can be started again by hand at once.
  DateTime? sosClearedAt;
  Timer? _sosClearedTimer;
  static const sosClearedShowTime = Duration(seconds: 8);

  void _clearSosCleared() {
    _sosClearedTimer?.cancel();
    sosClearedAt = null;
  }

  /// Test hook: takes the confirmation of a remote SOS stop instead of the core.
  void Function(bool cleared)? emergencyAckSink;

  /// The server ended our SOS. Switches it off (no re-keying after that),
  /// tells the user, and confirms to the server whether an SOS was on.
  void _emergencyCleared() {
    final was = sosActive;
    if (was) {
      // A hold running right now (the user was ending it too) must not
      // switch SOS on again when its time is up.
      sosKeyUp();
      setSos(false);
      sosClearedAt = DateTime.now();
      _sosClearedTimer?.cancel();
      _sosClearedTimer = Timer(sosClearedShowTime, () {
        sosClearedAt = null;
        notifyListeners();
      });
      HapticFeedback.vibrate();
    }
    final sink = emergencyAckSink;
    if (sink != null) {
      sink(was);
    } else {
      _client?.ackEmergencyClear(cleared: was);
    }
  }

  PttInput? _pttInput;
  StreamSubscription<PttInputEvent>? _pttSub;
  /// Hardware PTT device status for the UI (null = none configured).
  String? pttDeviceStatus;
  bool pttDeviceConnected = false;
  int? _headsetVolume;
  bool _swallowRelease = false;

  StreamSubscription<PocPttEvent>? _pocSub;
  bool _pocLearning = false;

  bool get transmitting => myTxCallId != null;

  @override
  void notifyListeners() {
    super.notifyListeners();
    // The widget always gets the status; the Live Activity runs while `live`.
    live.update(liveStatus());
    // Android: awake while the link is lost, so the reconnect runs locked too.
    unawaited(live.reconnectWake(_wantOnline && link != LinkState.online));
    _updateLed();
  }

  LedSignal _led = ledOff;

  /// What the status LED of a PoC radio shows now, with the blink codes of a
  /// TETRA hand-held (Motorola MTP6650 Feature User Guide, appendix A; the
  /// times are ours, the guide gives none). Transmitting stays red, as the
  /// radio's own firmware shows it (Sebastian 2026-12-08). First match wins:
  ///
  /// | red solid       | we transmit                                    |
  /// | orange blinking | an incoming private call rings                 |
  /// | green solid     | in use: a call is heard                        |
  /// | orange solid    | PTT refused, a status was assigned, app starts |
  /// | green flash     | online and idle, every [Settings.pocLedIdleSeconds] |
  /// | red blinking    | connecting to the server                       |
  /// | red solid       | out of service: wanted online, no connection   |
  /// | off             | disconnected, or the LED is switched off       |
  LedSignal get ledSignal {
    if (!settings.pocPttEnabled || !settings.pocLed) return ledOff;
    if (transmitting) return const (color: 'tx', on: 0, off: 0);
    final call = privateCall;
    if (call != null && call.incoming && call.state == 'ringing') return const (color: 'notice', on: 250, off: 250);
    if (heard != null || call?.state == 'connected') return const (color: 'rx', on: 0, off: 0);
    if (pttDenied != null || statusAssigned || _ledStarting) return const (color: 'notice', on: 0, off: 0);
    return switch (link) {
      LinkState.online => (color: 'rx', on: ledFlashMs, off: (settings.pocLedIdleSeconds * 1000).round() - ledFlashMs),
      LinkState.connecting => const (color: 'tx', on: 500, off: 500),
      LinkState.offline => _wantOnline ? const (color: 'tx', on: 0, off: 0) : ledOff,
    };
  }

  /// The LED test page is open: the app leaves the LED to it.
  bool ledTesting = false;

  void setLedTesting(bool on) {
    ledTesting = on;
    if (!on) _led = const (color: '', on: -1, off: -1); // forces the next update
    _updateLed();
  }

  /// The microphone test page is recording: PTT presses wait until it is done,
  /// so the test and a transmission never fight over the microphone.
  bool micTesting = false;

  void setMicTesting(bool on) {
    micTesting = on;
    notifyListeners();
  }

  /// Length of the idle flash: an MTP6650 lights in two frames of a 30 fps
  /// video, which a flash of 34 to 100 ms can do; 50 ms is Sebastian's
  /// estimate from watching it (2026-12-09).
  static const ledFlashMs = 50;

  /// The app has just started ("powering up"): orange for a moment.
  bool _ledStarting = false;
  Timer? _ledStartTimer;

  @visibleForTesting
  void ledStartingForTest() => _noteLedStart();
  @visibleForTesting
  set wantOnlineForTest(bool v) => _wantOnline = v;

  void _noteLedStart() {
    _ledStarting = true;
    _ledStartTimer?.cancel();
    _ledStartTimer = Timer(const Duration(seconds: 2), () {
      _ledStarting = false;
      notifyListeners();
    });
  }

  /// The dispatcher gave us a new status within the last [statusNoticeTime].
  bool statusAssigned = false;
  Timer? _statusAssignedTimer;
  static const statusNoticeTime = Duration(seconds: 5);

  void _noteStatusAssigned() {
    statusAssigned = true;
    _statusAssignedTimer?.cancel();
    _statusAssignedTimer = Timer(statusNoticeTime, () {
      statusAssigned = false;
      notifyListeners();
    });
    HapticFeedback.vibrate();
  }

  /// Status LED of a PoC radio: red while we transmit, green while we hear
  /// someone (the radio's own colours; Hytera firmware only, see poc_ptt).
  void _updateLed() {
    if (!PocPtt.supported || ledTesting) return;
    final want = ledSignal;
    if (want == _led) return;
    _led = want;
    unawaited(PocPtt.led(want.color, onMs: want.on, offMs: want.off));
  }

  String? _lastTalker;
  DateTime? _lastTalkerAt;

  /// What the Live Activity and the home screen widget show. Times are
  /// milliseconds since the epoch; `live` says whether the Live Activity runs.
  Map<String, Object?> liveStatus() {
    final selected = settings.talkgroups.where((t) => t.gssi == settings.selectedGssi).firstOrNull;
    final call = transmitting
        ? null
        : heard ?? groupActivity[settings.selectedGssi] ?? groupActivity.values.firstOrNull;
    final talker = transmitting ? tr('You') : sosActive ? 'SOS' : (call == null ? null : nameOf(call.talker, sentName: call.talkerName));
    final since = transmitting ? myTxSince : sosActive ? sosSince : call?.since;
    if (talker != null && !transmitting) {
      _lastTalker = talker;
      _lastTalkerAt = since;
    }
    return {
      'live': _wantOnline && settings.liveActivity,
      // Android: the live service then also runs as type location (LIP).
      'location': location.running && !location.ownService,
      'online': link == LinkState.online,
      'profile': settings.active.displayName,
      'server': settings.active.displayName,
      'group': call != null ? _groupName(call.gssi) : (selected?.name ?? (settings.selectedGssi != null ? 'TG ${settings.selectedGssi}' : tr('No talkgroup'))),
      'talker': talker,
      'talkerName': call == null ? null : contacts.nameBelow(call.talker, sentName: call.talkerName),
      'talkerSince': talker == null ? null : since?.millisecondsSinceEpoch,
      'transmitting': transmitting,
      'emergency': sosActive || (call?.emergency ?? false),
      'lastTalker': _lastTalker,
      'lastTalkerAt': _lastTalkerAt?.millisecondsSinceEpoch,
      'ownName': settings.name.trim().isEmpty ? null : settings.name.trim(),
      'ownIssi': settings.issi > 0 ? settings.issi : null,
      'canTalk': link == LinkState.online && (privateCall != null || (settings.selectedGssi != null && mayTalkOnSelected)),
      'txEndsAt': latchedTxEndsAt?.millisecondsSinceEpoch,
    };
  }
  int? get selectedGssi => settings.selectedGssi;

  /// The talker currently heard, for the status banner.
  GroupCallState? get heard => groupActivity.values.where((g) => g.callId == focusCallId).firstOrNull;

  // Scan: the group heard last stays the active one for a while after its
  // call ended, so an answer goes to where the call was.
  int? _scanGssi;
  Timer? _scanHold;

  /// The call that ran when the user picked a group by hand: the radio stays
  /// on the picked group instead of following that call.
  String? _scanIgnoredCall;
  GroupCallState? get _scanHeard {
    final h = heard;
    return h != null && h.callId == _scanIgnoredCall ? null : h;
  }

  /// The group the radio is on right now: the one heard, the scanned group
  /// still held after its call ([Settings.scanHoldSeconds]), else the selected one.
  int? get activeGssi => _scanHeard?.gssi ?? _scanGssi ?? settings.selectedGssi;

  /// A scanned group other than the selected one that PTT would answer on.
  int? get _scanTalkGssi {
    final g = _scanHeard?.gssi ?? _scanGssi;
    return g != null && g != settings.selectedGssi && settings.talkgroups.any((t) => t.gssi == g) ? g : null;
  }

  void _trackScan() {
    final h = _scanHeard;
    if (h != null) {
      _scanHold?.cancel();
      _scanHold = null;
      _scanGssi = h.gssi;
    } else if (_scanGssi != null && _scanHold == null) {
      final secs = settings.scanHoldSeconds;
      if (secs <= 0 || _scanGssi == settings.selectedGssi) {
        _scanGssi = null;
      } else {
        _scanHold = Timer(Duration(seconds: secs), () {
          _scanHold = null;
          _scanGssi = null;
          notifyListeners();
        });
      }
    }
  }

  void _endScanHold() {
    _scanHold?.cancel();
    _scanHold = null;
    _scanGssi = null;
  }

  Future<void> start() async {
    WidgetsBinding.instance.addObserver(this);
    _noteLedStart();
    callAlert
      ..onAnswer = (() => _client?.answer())
      ..onEnd = (() => _client?.hangup())
      ..onDtmf = dtmf
      ..onMute = (muted) {
        _callMuted = muted;
        _updateMic();
      }
      ..onAudio = _onCallAudio
      ..listen();
    unawaited(callAlert.toneRoute(media: settings.alertsOverMedia));
    // iOS asks once whether message notifications may be shown.
    if (settings.messageAlert && Settings.firstStartPrompts && defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(callAlert.messagePermission());
    }
    // Android 13+: the ongoing notification needs the notification permission.
    if (!kIsWeb && Platform.isAndroid && (settings.liveActivity || settings.ringIncoming)) unawaited(Permission.notification.request());
    contacts.addListener(notifyListeners);
    await contacts.load();
    await callLog.load();
    await loadMessages();
    await loadStatusList();
    unawaited(contacts.startRadioId());
    audio.speaker = settings.speakerOut;
    // Switched on the iOS call screen: the in-app buttons and the setting follow.
    audio.onSpeakerChanged = (on) {
      settings.speakerOut = on;
      notifyListeners();
      unawaited(settings.save());
    };
    audio.captureTx = settings.txCapture;
    replay.capacity = settings.replayCount;
    audio.noiseSuppression = settings.noiseSuppression;
    audio.rxLevel = settings.rxLevel;
    audio.rxGainDb = settings.rxGainDb;
    audio.rxTargetDb = settings.rxTargetDb;
    audio.rxMaxDb = settings.rxMaxDb;
    audio.onTxCapture = TxCaptureStore.save;
    // Hytera PoC radios: their audio driver takes a plugged speaker
    // microphone only in PoC mode (no-op on every other device).
    if (PocPtt.supported) audio.pocAudio = PocPtt.audio;
    await audio.init();
    audio.micGainDb = settings.micGainDb;
    audio.txAutoLevel = settings.micAuto;
    await _startPttInput();
    await _startPocPtt();
    if (settings.isConfigured) await connect();
  }

  Future<void> _startPttInput() async {
    await _stopPttInput();
    if (!settings.headsetEnabled) return;
    final input = BluetoothHeadsetPtt(address: settings.headsetAddress);
    _pttInput = input;
    pttDeviceStatus = tr('Headset connecting…');
    _pttSub = input.events.listen(_onPttInput);
    await input.start();
    notifyListeners();
  }

  /// Hardware PTT of Android PoC radios (key code and/or radio broadcast).
  Future<void> _startPocPtt() async {
    if (!PocPtt.supported) return;
    _pocSub ??= PocPtt.events.listen((e) {
      if (_pocLearning) return;
      switch (e) {
        case PocPttPress(:final pressed):
          _onPttInput(pressed ? PttPressed() : PttReleased());
        case PocPttKnob(:final step):
          stepTalkgroup(step);
        case PocPttKnobMode(:final volume):
          onKnobMode(volume);
        case PocPttSos(:final pressed):
          if (pressed) {
            // Show the app, so the bar that runs while the key is held is seen.
            unawaited(PocPtt.toFront());
            sosKeyDown();
          } else {
            sosKeyUp();
          }
        case PocPttSosLong():
          unawaited(PocPtt.toFront());
          sosLongPress();
        case PocPttLearned():
      }
    });
    if (!settings.pocPttEnabled) {
      await PocPtt.stop();
      return;
    }
    // A radio the plugin knows (P60) needs no key codes; see Settings.pocKeys.
    final keys = settings.pocKeys;
    syncKnobStart();
    await PocPtt.configure(
      keyCode: keys.ptt,
      downAction: keys.downAction,
      wake: settings.pocPttWake,
      knobNextKey: keys.knobNext,
      knobPrevKey: keys.knobPrev,
      sosKey: keys.sos,
      knobToggleKey: keys.knobToggle,
      knobVolume: keys.knobVolume,
      sosEnabled: settings.sosKeyEnabled,
      sosLongPress: keys.sosLong,
      hyteraCallApi: keys.callApi,
      pocAudio: keys.pocAudio,
    );
  }

  /// The knob sets the volume for now (toggled with the radio's key, see
  /// [PocProfile.knobToggleKey]); back to the start mode when the key or
  /// [Settings.knobForGroups] changes.
  bool knobVolume = false;
  (int, bool)? _knobSetup;

  /// Same rule as the native side: the knob starts over in its start mode
  /// only when its toggle key or the start mode changes.
  @visibleForTesting
  void syncKnobStart() {
    final keys = settings.pocKeys;
    if ((keys.knobToggle, keys.knobVolume) == _knobSetup) return;
    _knobSetup = (keys.knobToggle, keys.knobVolume);
    knobVolume = keys.knobVolume;
  }

  /// The on-screen PTT button (Android can hide it for radios with a hardware PTT).
  bool get showSoftPtt => defaultTargetPlatform != TargetPlatform.android || settings.showPttButton;

  /// Rotary knob: the next (+1) or previous (-1) talkgroup in the list, wrapping
  /// around. Not while we transmit.
  Future<void> stepTalkgroup(int step) async {
    final tgs = settings.talkgroups;
    if (tgs.isEmpty || transmitting) return;
    final i = tgs.indexWhere((t) => t.gssi == settings.selectedGssi);
    final next = tgs[((i < 0 ? 0 : i + step) % tgs.length + tgs.length) % tgs.length];
    // A bare number is read digit by digit, as on the air.
    if (settings.announceGroup) {
      final name = next.name.isEmpty ? '${next.gssi}'.split('').join(' ') : next.name;
      // App language; a voice for it missing, the name as it is in English.
      unawaited(speakIn(name, language: L.current, fallback: name));
    }
    await selectGroup(next.gssi);
  }

  /// Speaks the talkgroup name (replaced in tests).
  @visibleForTesting
  /// The radio's key switched the knob to volume ([volume]) or talkgroups:
  /// tick, then beep (1 = volume, 2 = talkgroups, [Settings.knobModeBeeps])
  /// or say which in the app's language.
  void onKnobMode(bool volume) {
    knobVolume = volume;
    unawaited(HapticFeedback.selectionClick());
    if (settings.knobModeBeeps) {
      unawaited(beep(volume ? 1 : 2));
    } else {
      final word = volume ? 'Volume' : 'Talkgroup';
      unawaited(speakIn(tr(word), language: L.current, fallback: word));
    }
    notifyListeners();
  }

  /// Speaks an app text in the app's language (it may differ from the
  /// device's); [fallback] (English) where the engine has no such voice.
  Future<void> Function(String text, {String? language, String? fallback}) speakIn = PocPtt.speak;
  Future<void> Function(int count) beep = PocPtt.beep;

  /// Moves a talkgroup to another place in the list (the knob follows this order).
  Future<void> moveTalkgroup(int from, int to) async {
    final tgs = settings.talkgroups;
    if (from < 0 || from >= tgs.length) return;
    final t = tgs.removeAt(from);
    tgs.insert(to.clamp(0, tgs.length), t);
    await saveTalkgroups();
  }

  /// Waits for the next hardware key press and returns its key code (null on
  /// timeout or [cancelPocPttLearn]). The key is not used while learning.
  Future<int?> learnPocPttKey({Duration timeout = const Duration(seconds: 15)}) async {
    if (!PocPtt.supported) return null;
    cancelPocPttLearn();
    final done = _learn = Completer<int?>();
    final sub = PocPtt.events.listen((e) {
      if (e is PocPttLearned && !done.isCompleted) done.complete(e.keyCode);
    });
    final timer = Timer(timeout, () {
      if (!done.isCompleted) done.complete(null);
    });
    _pocLearning = true;
    try {
      await PocPtt.learn(true);
      return await done.future;
    } finally {
      timer.cancel();
      await sub.cancel();
      if (identical(_learn, done)) {
        _learn = null;
        _pocLearning = false;
        await PocPtt.learn(false);
      }
    }
  }

  Completer<int?>? _learn;

  void cancelPocPttLearn() {
    final l = _learn;
    if (l != null && !l.isCompleted) l.complete(null);
  }

  Future<void> _stopPttInput() async {
    await _pttSub?.cancel();
    _pttSub = null;
    final input = _pttInput;
    _pttInput = null;
    if (input != null) {
      await input.stop();
      if (transmitting || _releaseTimer != null) pttUp();
    }
    pttDeviceStatus = null;
    pttDeviceConnected = false;
  }

  void _onPttInput(PttInputEvent e) {
    switch (e) {
      case PttPressed():
        if (link != LinkState.online) return;
        // Ringing incoming call: the press answers it instead of keying up.
        if (privateCall?.state == 'ringing') {
          _swallowRelease = true;
          answer();
          return;
        }
        pttDown();
        return;
      case PttReleased():
        if (_swallowRelease) {
          _swallowRelease = false;
          return;
        }
        pttUp();
        return;
      case PttVolume(:final level, :final max):
        if (_headsetVolume != null && _headsetVolume != level) toast = tr('Volume {0}/{1}', [level, max]);
        _headsetVolume = level;
      case PttDeviceStatus(:final connected, :final text):
        // Announce changes, not every retry.
        if (connected != pttDeviceConnected) toast = text;
        pttDeviceConnected = connected;
        pttDeviceStatus = text;
    }
    notifyListeners();
  }

  /// Android: the ongoing notification runs a foreground service, which keeps
  /// the app alive by itself. Silence would only hold the loudspeaker amplifier
  /// open, which hisses on some radios while the screen is locked.
  bool get _serviceKeepsAlive => defaultTargetPlatform == TargetPlatform.android && settings.liveActivity;

  /// iOS suspends the app in the background unless audio keeps it alive; the
  /// socket then dies quietly. In the background we keep the audio session
  /// playing (if enabled); back in front we reconnect if the link was lost.
  /// When the app is closed for good: deregister.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        audio.keepAlive(false);
        if (_wantOnline && link == LinkState.offline && settings.isConfigured) connect();
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        unawaited(saveMessages());
        // Stay reachable in the background while connected (see AudioIO.keepAlive).
        // Starts already on inactive: by the time the app is paused iOS no
        // longer lets it start playback.
        audio.keepAlive(_wantOnline && settings.backgroundAudio && !_serviceKeepsAlive);
      case AppLifecycleState.detached:
        live.end();
        if (_client != null) _client!.shutdown();
    }
  }

  List<GroupNetwork> get _groupNetworks =>
      [for (final t in settings.groupsOfOtherNetworks) GroupNetwork(gssi: t.gssi, mcc: t.mcc, mnc: t.mnc)];

  Future<void> connect() async {
    await disconnect();
    _wantOnline = true;
    final c = await TetraClient.connect(
      config: TerminalConfig(
        serverUrl: settings.serverUrl,
        username: settings.username,
        password: settings.password,
        issi: settings.issi,
        name: settings.name.isEmpty ? null : settings.name,
        groups: Uint32List.fromList(settings.affiliatedGroups),
        selectedGroup: settings.selectedGssi,
        defaultPriority: settings.defaultPriority,
        allowPreemption: settings.allowPreemption,
        insecureTls: settings.insecureTls,
        basestation: settings.basestation,
        userAgent: settings.active.userAgent.trim().isEmpty ? null : settings.active.userAgent.trim(),
        homeMcc: settings.homeMcc,
        homeMnc: settings.homeMnc,
        groupNetworks: _groupNetworks,
        txBufferMs: settings.txBufferMs,
      ),
    );
    _client = c;
    await _syncScanPriorities();
    if (_qualityWatchers > 0) c.setFastProbe(fast: true);
    unawaited(_pump(c));
    if (settings.basestation) await _startControl();
    if (settings.lipEnabled && settings.lipDestination > 0) {
      // PoC radios: the device's own GPS (their fused provider gives no fix).
      location.deviceGps = Settings.isPocDevice();
      // The live notification's service also serves the position (type
      // location), so there is no second notification; without it the
      // location updates bring their own.
      final own = !_serviceKeepsAlive;
      if (location.running && location.ownService != own) await location.stop();
      location.ownService = own;
      await location.start(Duration(seconds: settings.lipIntervalSeconds));
    } else {
      await location.stop();
    }
    await WakelockPlus.enable();
  }

  /// Android "Quit app": disconnects, ends the background service and closes
  /// the app. The only way out, since Back keeps it running.
  Future<void> quitApp() async {
    await goOffline();
    await saveMessages();
    await live.end();
    await callAlert.quit();
  }

  /// Disconnect by hand: stays offline until connected again.
  Future<void> goOffline() async {
    _wantOnline = false;
    if (sosActive) setSos(false);
    await disconnect();
    await location.stop();
  }

  Future<void> disconnect() async {
    final c = _client;
    _client = null;
    final ctl = _control;
    _control = null;
    controlOnline = false;
    controlError = null;
    if (ctl != null) await ctl.shutdown();
    // Location keeps running through a reconnect (see LocationService.start);
    // reports while offline go nowhere.
    await audio.stopMic();
    if (c != null) await c.shutdown();
    link = LinkState.offline;
    quality.disconnected(byHand: true);
    _qualityLevel = null;
    groupActivity.clear();
    _closeLog();
    groupAccess = const {};
    managedGroups = null;
    statusListFresh = false;
    final shown = callAlert.shown;
    if (shown != null) unawaited(callAlert.ended(shown));
    _callMuted = false;
    privateCall = null;
    myTxCallId = null;
    await WakelockPlus.disable();
    notifyListeners();
  }

  Future<void> _startControl() async {
    final p = settings.active;
    final TetraControl ctl;
    try {
      ctl = await TetraControl.connect(
        config: ControlConfig(
          brewUrl: p.serverUrl,
          controlUrl: p.controlUrl,
          tls: p.controlTls,
          insecureTls: p.insecureTls,
          username: p.controlUsername.isEmpty ? p.username : p.controlUsername,
          password: p.controlUsername.isEmpty && p.controlPassword.isEmpty ? p.password : p.controlPassword,
          issi: p.issi,
          groups: [for (final t in p.talkgroups.where((t) => t.dgna)) DgnaGroupInfo(gssi: t.gssi, mnemonic: t.name, attachmentMode: t.dgnaMode)],
          userAgent: p.userAgent.trim().isEmpty ? null : p.userAgent.trim(),
        ),
      );
    } catch (e) {
      controlError = '$e';
      notifyListeners();
      return;
    }
    _control = ctl;
    unawaited(() async {
      while (identical(_control, ctl)) {
        final e = await ctl.nextEvent();
        if (e == null || !identical(_control, ctl)) break;
        switch (e) {
          case ControlAppEvent_Connected():
            controlOnline = true;
            controlError = null;
          case ControlAppEvent_Disconnected(:final error):
            controlOnline = false;
            controlError = error;
          case ControlAppEvent_Dgna(:final group, :final attach):
            await applyDgna(group.gssi, group.mnemonic, group.attachmentMode, attach: attach);
        }
        notifyListeners();
      }
    }());
  }

  /// SS-DGNA from the control channel: an assigned group is added (and
  /// scanned, so it is affiliated); a deassigned one is removed if DGNA gave it.
  /// A group the user had already keeps being theirs.
  Future<void> applyDgna(int gssi, String? mnemonic, int attachmentMode, {required bool attach}) async {
    final i = settings.talkgroups.indexWhere((t) => t.gssi == gssi);
    if (attach) {
      if (i < 0) {
        settings.talkgroups.add(Talkgroup(gssi, mnemonic ?? 'TG $gssi', dgna: true, dgnaMode: attachmentMode));
      } else {
        final t = settings.talkgroups[i];
        t.scan = true;
        if (t.dgna) {
          t.dgnaMode = attachmentMode;
          if (mnemonic != null) t.name = mnemonic;
        }
      }
    } else if (i >= 0 && settings.talkgroups[i].dgna) {
      settings.talkgroups.removeAt(i);
    } else {
      return;
    }
    await saveTalkgroups();
  }

  Future<void> _pump(TetraClient c) async {
    while (identical(_client, c)) {
      final e = await c.nextEvent();
      if (e == null) break;
      _handle(e);
    }
  }

  @visibleForTesting
  void handleEvent(AppEvent e) => _handle(e);

  void _handle(AppEvent e) {
    switch (e) {
      case AppEvent_Audio(:final callId, :final pcm):
        if (callId != focusCallId) return;
        // Live traffic goes first: a replay stops.
        if (replaying != null) stopReplay();
        audio.play(pcm);
        if (replay.enabled) replay.audio(callId, pcm);
        return; // no rebuild per audio frame
      case AppEvent_Connecting():
        link = LinkState.connecting;
        // A new connection: "Set status" waits for its list.
        statusListFresh = false;
      case AppEvent_Connected():
        link = LinkState.online;
        connectedSince = DateTime.now();
        lastError = null;
        quality.connected();
        _sosKeyUp();
      case AppEvent_Disconnected(:final reason):
        link = LinkState.offline;
        connectedSince = null;
        lastError = reason;
        quality.disconnected();
        _qualityLevel = null;
        groupActivity.clear();
        _endScanHold();
        _closeLog();
        replay.endAll();
      case AppEvent_GroupTxStarted(:final gssi, :final talker, :final talkerName, :final priority, :final callId):
        groupActivity[gssi] = GroupCallState(gssi, talker, talkerName, priority, callId);
        _logStart(callId, CallLogEntry(time: DateTime.now(), issi: talker, kind: CallKind.groupHeard, gssi: gssi, groupName: _groupName(gssi), sentName: talkerName, emergency: priority >= 15));
        replay.started(ReplayClip(callId: callId, gssi: gssi, talker: talker, talkerName: talkerName, groupName: _groupName(gssi), emergency: priority >= 15));
        _trackScan();
      case AppEvent_GroupTxEnded(:final gssi, :final callId):
        if (groupActivity[gssi]?.callId == callId) groupActivity.remove(gssi);
        _trackScan();
        _logEnd(callId);
        replay.ended(callId);
      case AppEvent_TxGranted(:final callId):
        _sosKeyed = _sosAsked;
        _sosAsked = false;
        _clearDenied();
        myTxCallId = callId;
        myTxSince = DateTime.now();
        final g = settings.selectedGssi;
        if (privateCall == null && g != null) {
          _logStart('tx:$callId', CallLogEntry(time: myTxSince!, issi: settings.issi, kind: CallKind.groupTalked, gssi: g, groupName: _groupName(g)));
        }
        HapticFeedback.heavyImpact();
        _startMic();
      case AppEvent_TxDenied(:final reason):
        // SOS keeps asking for the channel: no denial card every two seconds.
        _sosAsked = false;
        if (sosActive) break;
        _clearLatch();
        HapticFeedback.vibrate();
        _showDenied(reason);
      case AppEvent_TxEnded(:final callId, :final preempted):
        if (myTxCallId == callId) {
          myTxCallId = null;
          _sosKeyed = false;
          _clearLatch();
        }
        _logEnd('tx:$callId');
        if (preempted) toast = tr('Transmission pre-empted by a higher priority call');
        _updateMic();
        // SOS: lost the channel (pre-empted, link dropped): take it again.
        // A moment later, so a lost link is known by then.
        if (sosActive && myTxCallId == null) Timer(const Duration(milliseconds: 300), _sosKeyUp);
      case AppEvent_PrivateCall(:final call):
        if (!_openLog.containsKey('pc:${call.id}')) {
          _privateConnectedAt = null;
          _logStart('pc:${call.id}', CallLogEntry(
              time: DateTime.now(), issi: call.peer, kind: call.incoming ? CallKind.privateMissed : CallKind.privateOut,
              sentName: call.number ?? call.peerName, emergency: call.priority >= 15));
        }
        if (call.state == 'connected' && _privateConnectedAt == null) {
          _privateConnectedAt = DateTime.now();
          if (call.incoming) _openLog['pc:${call.id}']?.kind = CallKind.privateIn;
        }
        privateCall = call;
        _alertCall(call);
        _updateMic();
      case AppEvent_PrivateCallEnded(:final callId):
        if (privateCall?.id == callId) privateCall = null;
        _callMuted = false;
        unawaited(callAlert.ended(callId));
        final e = _openLog.remove('pc:$callId');
        if (e != null && _privateConnectedAt != null) e.duration = DateTime.now().difference(_privateConnectedAt!);
        callLog.changed();
        _updateMic();
      case AppEvent_AudioFocus(:final callId):
        focusCallId = callId;
        _trackScan();
      case AppEvent_TextReceived(:final from, :final to, :final text, :final immediate):
        // Group messages are filed under the group, private ones under the sender.
        final peer = to == settings.issi ? from : to;
        messages.add(ChatMessage(peer: peer, outgoing: false, text: text, status: MsgStatus.received, immediate: immediate, group: peer != from, from: from)..unread = openConversation != peer);
        _messagesChanged();
        if (immediate) toast = tr('Flash message from {0}: {1}', [from, text]);
        if (settings.messageAlert) {
          final group = settings.talkgroups.where((t) => t.gssi == peer).firstOrNull;
          final sender = nameOf(from);
          unawaited(callAlert.message(peer: peer, title: group != null ? '$sender · ${group.name}' : sender, text: text));
        }
      case AppEvent_MessageStatus(:final localId, :final status):
        final m = messages.where((m) => m.localId == localId).firstOrNull;
        if (m != null) {
          final next = switch (status) {
            'sent' => MsgStatus.sent,
            'network_accepted' => MsgStatus.networkAccepted,
            'delivered' => MsgStatus.delivered,
            _ => MsgStatus.failed,
          };
          // Never downgrade (a late network report after delivery).
          if (m.status != MsgStatus.delivered) m.status = next;
          _messagesChanged();
        }
      case AppEvent_LocationReceived(:final from, :final location, :final reason):
        locations[from] = RemoteLocation(from, location, reason);
      case AppEvent_ServerError(:final kind):
        toast = kind == 1
            ? tr('Not allowed by the server (group blocked or receive only)')
            : tr('The server could not read a message from this app');
      case AppEvent_Extensions(:final offered):
        extensions = offered;
        if (!multiNetwork) networks = const [];
      case AppEvent_Networks(:final json):
        networks = parseNetworks(json);
      case AppEvent_GroupAccess(:final json):
        final (groups, listed) = parseGroupAccess(json);
        groupAccess = groups;
        managedGroups = listed;
      case AppEvent_EmergencyCleared():
        _emergencyCleared();
      case AppEvent_StatusList(:final json):
        final l = StatusList.parse(json);
        if (l == null) return;
        statusList = l;
        statusListFresh = true;
        unawaited(_saveStatusList());
      case AppEvent_StatusReceived(:final from, :final to, :final status, :final acked, :final assign):
        _statusReceived(from, to, status, acked, assign);
      case AppEvent_StatusAnswer(:final from, :final code):
        _statusAnswer(from, code);
      case AppEvent_SubscriberProfiles():
        break;
      case AppEvent_LinkQuality(:final rttMs, :final missed, :final jitterMs, :final frames, :final lateFrames, :final stalls):
        quality.add(rttMs: rttMs, missed: missed, jitterMs: jitterMs, frames: frames, late: lateFrames, stalls: stalls);
        // The screens show the level; the figures have their own listeners.
        if (quality.level == _qualityLevel) return;
        _qualityLevel = quality.level;
    }
    notifyListeners();
  }

  /// Rebuild after a change made outside the model (e.g. the call log).
  void refresh() => notifyListeners();

  String _groupName(int gssi) => settings.talkgroups.where((t) => t.gssi == gssi).firstOrNull?.name ?? 'TG $gssi';

  void _logStart(String key, CallLogEntry e) {
    _openLog[key] = e;
    callLog.add(e);
  }

  void _closeLog() {
    for (final k in _openLog.keys.toList()) {
      _logEnd(k);
    }
  }

  void _logEnd(String key) {
    final e = _openLog.remove(key);
    if (e == null) return;
    e.duration = DateTime.now().difference(e.time);
    callLog.changed();
  }

  bool get _micWanted => myTxCallId != null || (privateCall?.state == 'connected' && privateCall!.duplex && !_callMuted);

  /// An incoming private call rings like a phone call (see [CallAlert]).
  void _alertCall(PrivateCallInfo call) {
    if (!call.incoming) return;
    if (call.state == 'ringing') {
      if (!settings.ringIncoming || callAlert.shown == call.id) return;
      final name = call.number != null ? (call.peerName ?? tr('Phone')) : nameOf(call.peer, sentName: call.peerName);
      final sub = call.number ?? (name != 'ISSI ${call.peer}' ? 'ISSI ${call.peer}' : null);
      unawaited(callAlert.incoming(id: call.id, name: name, sub: sub, labels: [tr(call.priority >= 15 ? 'Emergency call' : 'Incoming call'), tr('Answer'), tr('Decline')], emergency: call.priority >= 15, duplex: call.duplex, ringtone: settings.ringtoneUri));
    } else if (call.state == 'connected') {
      unawaited(callAlert.connected(call.id));
    }
  }

  /// iOS: the system call screen hands the audio session over when the call is
  /// answered and takes it back afterwards. Either way the app's audio has to
  /// start again on the session as it is now.
  Future<void> _onCallAudio(bool active) async {
    await audio.resume();
    if (audio.micRunning) await audio.stopMic();
    _updateMic();
  }

  void _startMic() {
    if (audio.micRunning) return;
    final duplex = privateCall?.state == 'connected' && privateCall!.duplex;
    audio.startMic((pcm) => _client?.pushMicPcm(pcm: pcm), voiceProcessing: duplex).catchError((Object err) {
      toast = err.toString();
      notifyListeners();
    });
  }

  void _updateMic() {
    if (_micWanted) {
      _startMic();
    } else {
      audio.stopMic();
    }
  }

  void clearToast() => toast = null;

  /// The conversation on screen; its messages count as read when they arrive.
  int? openConversation;

  /// Unread received messages, of one conversation or of all.
  int unreadMessages([int? peer]) => messages.where((x) => x.unread && (peer == null || x.peer == peer)).length;

  /// The conversation with [peer] is on screen (or was left, [open] false).
  void conversationOpen(int peer, bool open) {
    if (open) {
      openConversation = peer;
    } else if (openConversation == peer) {
      openConversation = null;
    }
    var changed = false;
    for (final x in messages) {
      if (x.peer == peer && x.unread) {
        x.unread = false;
        changed = true;
      }
    }
    if (changed) {
      _messagesChanged();
      notifyListeners();
    }
  }

  // ───────── stored messages ─────────

  /// Messages are kept across restarts, per connection profile, newest
  /// [maxStoredMessages].
  static const maxStoredMessages = 500;
  String get _messagesKey => 'messages.v1.${settings.activeId}';
  String? _messagesDirty;
  Timer? _messagesTimer;

  Future<void> loadMessages() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_messagesKey);
      if (raw == null) return;
      messages
        ..clear()
        ..addAll((jsonDecode(raw) as List).map((e) => ChatMessage.fromJson(e as Map<String, dynamic>)));
      notifyListeners();
    } catch (_) {}
  }

  void _messagesChanged() {
    _messagesDirty = _messagesKey;
    _messagesTimer?.cancel();
    _messagesTimer = Timer(const Duration(seconds: 1), saveMessages);
  }

  Future<void> saveMessages() async {
    _messagesTimer?.cancel();
    final key = _messagesDirty;
    if (key == null) return;
    _messagesDirty = null;
    if (messages.length > maxStoredMessages) messages.removeRange(0, messages.length - maxStoredMessages);
    try {
      await (await SharedPreferences.getInstance()).setString(key, jsonEncode([for (final x in messages) x.toJson()]));
    } catch (_) {}
  }

  /// Removes the whole conversation with [peer].
  void deleteConversation(int peer) {
    messages.removeWhere((x) => x.peer == peer);
    _messagesChanged();
    notifyListeners();
  }

  // ───────── actions ─────────

  /// Replays a kept transmission through the receive chain. Refused while
  /// the channel is busy (a call heard, own transmission, private call); any
  /// live audio or PTT stops it. Fed a few frames ahead on a slow timer, so
  /// a replay costs no more than a live call.
  bool playReplay(ReplayClip clip) {
    if (heard != null || transmitting || privateCall != null || sosActive) {
      toast = tr('Channel busy: replay after the call');
      notifyListeners();
      return false;
    }
    _replayTimer?.cancel();
    replaying = clip;
    _replayFrame = 0;
    _replayEndsAt = null;
    replayProgress.value = 0;
    _replayTimer = Timer.periodic(replayTick, (_) => _replayFeed());
    _replayFeed();
    notifyListeners();
    return true;
  }

  /// Feed interval of a replay; each tick tops the player up to [replayAhead].
  static const replayTick = Duration(milliseconds: 120);
  static const replayAhead = AudioIO.sampleRate * 3 ~/ 10; // 300 ms

  void _replayFeed() {
    final c = replaying;
    if (c == null) return;
    final now = DateTime.now();
    if (_replayFrame < c.frames.length) {
      while (_replayFrame < c.frames.length && audio.queuedSamples < replayAhead) {
        audio.play(c.frames[_replayFrame++]);
      }
      replayProgress.value = _replayFrame / c.frames.length;
      // All fed: done once the player has played what it holds.
      if (_replayFrame >= c.frames.length) _replayEndsAt = now.add(Duration(microseconds: audio.queuedSamples * 1000000 ~/ AudioIO.sampleRate));
    } else if (!now.isBefore(_replayEndsAt ?? now)) {
      stopReplay();
    }
  }

  DateTime? _replayEndsAt;

  void stopReplay() {
    _replayTimer?.cancel();
    _replayTimer = null;
    if (replaying == null) return;
    replaying = null;
    replayProgress.value = 0;
    notifyListeners();
  }

  /// Settings › Audio › Replay: 0 (off) or how many transmissions to keep.
  void setReplayCount(int n) {
    settings.replayCount = n.clamp(0, ReplayBuffer.maxClips);
    replay.capacity = settings.replayCount;
    if (n == 0) stopReplay();
    notifyListeners(); // saved when the settings page is left
  }

  /// Where PTT press and release go instead of the server (tests).
  @visibleForTesting
  void Function(bool pressed, int? group, int? priority)? pttSink;

  void _ptt(bool pressed, {int? group, int? priority}) {
    if (pressed && replaying != null) stopReplay();
    final sink = pttSink;
    if (sink != null) return sink(pressed, group, priority);
    _client?.ptt(pressed: pressed, group: group, priority: priority);
  }

  void pttDown() {
    // SOS holds the PTT down by itself; the microphone test has the microphone.
    if (sosActive || micTesting) return;
    // Pressed again during the hang-over: just keep transmitting.
    if (_releaseTimer != null) {
      _releaseTimer!.cancel();
      _releaseTimer = null;
      if (myTxCallId != null) return;
    }
    // Scan: answering a call heard on another group moves the radio to that group.
    final answer = privateCall == null ? _scanTalkGssi : null;
    if (answer != null) unawaited(selectGroup(answer));
    _ptt(true, group: privateCall == null ? (answer ?? settings.selectedGssi) : null);
    if (settings.lipEnabled && settings.lipOnPtt) location.sendNow(LipReason.ptt);
  }

  // ───────── SOS (emergency mode) ─────────

  /// How long the SOS key or button is held to switch the emergency mode.
  Duration get sosHold => Duration(milliseconds: settings.sosPressMs);
  /// While the channel is not ours, SOS asks for it again this often.
  static const _sosRetry = Duration(seconds: 2);

  /// Emergency mode: the radio transmits on the SOS talkgroup
  /// ([Settings.sosGssi], else the selected one) without a break, at [Settings.sosPriority], until it is switched off again.
  bool sosActive = false;
  DateTime? sosSince;
  /// When the SOS key or button went down, while it is held (for the progress ring).
  DateTime? sosHoldSince;
  Timer? _sosHoldTimer;
  Timer? _sosRetryTimer;

  /// SOS key or button pressed: held for [sosHold] it switches the emergency
  /// mode on, or off again.
  void sosKeyDown() {
    if (_sosHoldTimer != null) return;
    sosHoldSince = DateTime.now();
    _sosHoldTimer = Timer(sosHold, () {
      _sosHoldTimer = null;
      sosHoldSince = null;
      setSos(!sosActive);
    });
    notifyListeners();
  }

  /// SOS key or button released before the hold time: nothing happens.
  void sosKeyUp() {
    if (_sosHoldTimer == null) return;
    _sosHoldTimer!.cancel();
    _sosHoldTimer = null;
    sosHoldSince = null;
    notifyListeners();
  }

  /// The radio reported a long press of its SOS key (it decides how long the
  /// key is held, see [PocProfile.sosLongPress]): SOS on, or off again.
  void sosLongPress() {
    if (_sosHoldTimer != null) sosKeyUp();
    setSos(!sosActive);
  }

  /// The group the radio was on before SOS moved it to the SOS talkgroup.
  int? _sosReturnGssi;

  void setSos(bool on) {
    if (on == sosActive) return;
    if (on) {
      // An own SOS talkgroup: the radio moves there, and back afterwards.
      final own = settings.sosGssi;
      if (own != null && own != settings.selectedGssi) {
        _sosReturnGssi = settings.selectedGssi;
        unawaited(selectGroup(own));
      }
      if (settings.selectedGssi == null) {
        toast = tr('SOS needs a selected talkgroup');
        HapticFeedback.vibrate();
        notifyListeners();
        return;
      }
      // An emergency call goes before anything else this radio does.
      if (privateCall != null) hangup();
      _clearLatch();
      _releaseTimer?.cancel();
      _releaseTimer = null;
      _clearDenied();
      _clearSosCleared();
      sosActive = true;
      sosSince = DateTime.now();
      HapticFeedback.heavyImpact();
      if (settings.lipEnabled) location.sendNow(LipReason.emergency);
      if (PocPtt.supported) unawaited(PocPtt.toFront());
      _sosKeyUp();
      _sosRetryTimer = Timer.periodic(_sosRetry, (_) => _sosKeyUp());
    } else {
      sosActive = false;
      sosSince = null;
      _sosRetryTimer?.cancel();
      _sosRetryTimer = null;
      _sosAsked = false;
      HapticFeedback.mediumImpact();
      if (transmitting) _ptt(false);
      final back = _sosReturnGssi;
      _sosReturnGssi = null;
      if (back != null) unawaited(selectGroup(back));
    }
    notifyListeners();
  }

  /// Keys the radio for SOS when it is not transmitting already. The group
  /// is the selected one; a transmission of ours at normal priority (PTT held
  /// when SOS came on) is ended first so the emergency priority goes out.
  void _sosKeyUp() {
    if (!sosActive || link != LinkState.online || privateCall != null) return;
    if (transmitting) {
      if (_sosKeyed) return;
      _ptt(false);
    }
    _sosAsked = true;
    _ptt(true, group: settings.selectedGssi, priority: settings.sosPriority);
  }

  /// SOS asked for the channel and the answer is still out.
  bool _sosAsked = false;
  /// Whether the transmission running now was started by SOS.
  bool _sosKeyed = false;

  Timer? _releaseTimer;

  /// Keeps the mic live for a moment after release so the end of the last word
  /// is captured and sent instead of being cut off mid-syllable.
  static const _hangover = Duration(milliseconds: 120);

  void pttUp() {
    if (sosActive) return;
    _releaseTimer?.cancel();
    _releaseTimer = Timer(_hangover, () {
      _releaseTimer = null;
      if (!sosActive) _ptt(false);
    });
  }

  Timer? _autoStop;
  bool _latched = false;

  /// When tap-to-talk stops by itself (null = no auto-stop or not latched).
  DateTime? latchedTxEndsAt;

  /// Tap-to-talk (the PTT button in toggle mode and the Android notification, whose
  /// buttons only take taps): the first tap keys up, the next one releases.
  /// Stops by itself after [Settings.pttAutoStopSeconds] unless that is 0.
  void togglePtt() {
    if (sosActive) return;
    if (transmitting || _latched) {
      _clearLatch();
      pttUp();
    } else {
      if (link != LinkState.online || (privateCall == null && !mayTalkOnSelected)) return;
      _latched = true;
      pttDown();
      final secs = settings.pttAutoStopSeconds;
      if (secs > 0) {
        latchedTxEndsAt = DateTime.now().add(Duration(seconds: secs));
        _autoStop = Timer(Duration(seconds: secs), () {
          _clearLatch();
          pttUp();
          notifyListeners();
        });
      }
    }
    notifyListeners();
  }

  void _clearLatch() {
    _autoStop?.cancel();
    _autoStop = null;
    _latched = false;
    latchedTxEndsAt = null;
  }

  /// Whether tap-to-talk is keyed up (waiting for the grant or transmitting).
  bool get pttLatched => _latched;

  Future<void> setPttToggle(bool on) async {
    settings.pttToggle = on;
    notifyListeners();
    await settings.save();
  }

  Future<void> setPttAutoStop(int seconds) async {
    settings.pttAutoStopSeconds = seconds;
    notifyListeners();
    await settings.save();
  }

  Future<void> selectGroup(int gssi) async {
    // SOS stays on the group it was started on.
    if (sosActive && gssi != settings.selectedGssi) {
      toast = tr('SOS is active: the talkgroup cannot be changed');
      notifyListeners();
      return;
    }
    settings.selectedGssi = gssi;
    // Picked by hand (list or knob): shown at once, and a call running on a
    // scanned group no longer holds the display.
    _endScanHold();
    _scanIgnoredCall = focusCallId;
    notifyListeners();
    await settings.save();
    await _client?.setGroups(groups: Uint32List.fromList(settings.affiliatedGroups), selected: gssi);
    await _client?.selectGroup(gssi: gssi);
    notifyListeners();
  }

  /// Scan mode on: the groups marked for scanning are heard too. Off: only the selected one.
  Future<void> setScanMode(bool on) async {
    settings.scanMode = on;
    await saveTalkgroups();
  }

  Future<void> saveTalkgroups() async {
    if (settings.selectedGssi != null && !settings.talkgroups.any((t) => t.gssi == settings.selectedGssi)) {
      settings.selectedGssi = settings.talkgroups.firstOrNull?.gssi;
    }
    settings.selectedGssi ??= settings.talkgroups.firstOrNull?.gssi;
    await settings.save();
    await _client?.setGroupNetworks(networks: _groupNetworks);
    await _client?.setGroups(groups: Uint32List.fromList(settings.affiliatedGroups), selected: settings.selectedGssi);
    await _syncScanPriorities();
    notifyListeners();
  }

  /// Tells the core which groups scan with high or low priority.
  Future<void> _syncScanPriorities() async {
    final c = _client;
    if (c == null) return;
    List<int> at(int p) => [for (final t in settings.talkgroups) if (t.scanPriority == p) t.gssi];
    await c.setScanPriorities(high: Uint32List.fromList(at(Talkgroup.scanHigh)), low: Uint32List.fromList(at(Talkgroup.scanLow)));
  }

  Future<void> setScanPriority(Talkgroup t, int priority) async {
    t.scanPriority = priority;
    await saveTalkgroups();
  }

  void dial(int issi, {required bool duplex, required bool hook, int? priority}) =>
      _client?.dial(issi: issi, duplex: duplex, hook: hook, priority: priority);
  /// Phone/PBX call through the server's SIP gateway. The configured outside-line
  /// prefix (shown fixed in front of the number field) is always prepended.
  void dialExternal(String number, {int? priority}) =>
      _client?.dialExternal(number: '${settings.externalPrefix}$number', priority: priority);

  /// Answers the ringing call. On iOS a call on the system call screen is
  /// answered through the system, which then calls back into [CallAlert.onAnswer].
  void answer() {
    if (!callAlert.viaSystem) {
      _client?.answer();
      return;
    }
    callAlert.answer().then((ok) {
      if (!ok) _client?.answer();
    });
  }

  void hangup() {
    if (!callAlert.viaSystem) {
      _client?.hangup();
      return;
    }
    callAlert.end().then((ok) {
      if (!ok) _client?.hangup();
    });
  }
  void dtmf(String d) => _client?.sendDtmf(digit: d);

  /// Whether the conversation with [peer] is a group (GSSI): one of the own
  /// talkgroups, or a conversation that already holds group messages.
  bool isGroupPeer(int peer) => settings.talkgroups.any((t) => t.gssi == peer) || messages.any((x) => x.peer == peer && x.group);

  void sendText(int to, String text, {bool immediate = false, bool? group}) {
    final id = _nextLocalId++;
    final isGroup = group ?? isGroupPeer(to);
    messages.add(ChatMessage(peer: to, outgoing: true, text: text, status: MsgStatus.sending, localId: id, immediate: immediate, group: isGroup));
    _messagesChanged();
    // The position goes out first, so the network knows it when the text arrives.
    if (settings.lipEnabled && settings.lipOnMessage && settings.lipDestination > 0) location.sendNow(LipReason.user);
    // No SDS-TL report for group-addressed messages: every member would answer.
    _client?.sendText(localId: id, to: to, text: text, immediate: immediate, requestReport: !isGroup);
    notifyListeners();
  }

  /// Loudspeaker or earpiece (phone mode), applied at once and saved.
  Future<void> setSpeakerOut(bool on) async {
    settings.speakerOut = on;
    notifyListeners();
    await audio.setSpeaker(on);
    await settings.save();
  }

  void sendLocationNow() {
    if (settings.lipDestination <= 0) {
      toast = tr('Enter the ISSI to send to first');
    } else if (_client == null) {
      toast = tr('Not connected');
    } else if (!location.sendNow(LipReason.user)) {
      toast = tr(location.error ?? 'No position fix yet');
    } else {
      toast = tr('Position sent');
    }
    notifyListeners();
  }

  /// Switches to another connection profile and connects with it.
  Future<void> switchProfile(String id) async {
    if (id == settings.activeId) return;
    settings.activeId = id;
    networks = const [];
    extensions = const [];
    // Every connection profile keeps its own messages.
    await saveMessages();
    messages.clear();
    locations.clear();
    await settings.save();
    await loadMessages();
    statusListFresh = false;
    callbackRequest = null;
    await loadStatusList();
    if (settings.isConfigured) {
      await connect();
    } else {
      await goOffline();
    }
    notifyListeners();
  }

  /// Adds or updates a profile (from the edit sheet). Reconnects when the
  /// active profile changed.
  Future<void> saveProfile(ConnectionProfile p) async {
    final i = settings.profiles.indexWhere((x) => x.id == p.id);
    if (i < 0) {
      settings.profiles.add(p);
    } else {
      settings.profiles[i] = p;
    }
    await settings.save();
    if (p.id == settings.activeId && settings.isConfigured) await connect();
    notifyListeners();
  }

  Future<void> deleteProfile(ConnectionProfile p) async {
    final wasActive = p.id == settings.activeId;
    await settings.removeProfile(p);
    await settings.save();
    if (wasActive) {
      networks = const [];
      settings.isConfigured ? await connect() : await goOffline();
    }
    notifyListeners();
  }

  /// Light, dark or follow the system; applies at once.
  /// 'system', 'en' or 'de'; every open screen changes at once.
  Future<void> setLanguage(String v) async {
    settings.language = v;
    L.use(v);
    notifyListeners();
    await settings.save();
  }

  Future<void> setAppearance(String v) async {
    settings.appearance = v;
    notifyListeners();
    await settings.save();
  }

  Future<void> setLiveActivity(bool on) async {
    settings.liveActivity = on;
    // Android: the position rides on the live notification's service. When
    // that goes or comes, the updates start again the other way (own
    // notification or none), so they never lose their foreground service.
    final own = !_serviceKeepsAlive;
    if (defaultTargetPlatform == TargetPlatform.android && location.running && location.ownService != own) {
      await location.stop();
      location.ownService = own;
      await location.start(Duration(seconds: settings.lipIntervalSeconds), checkPermission: false);
    }
    notifyListeners();
    await settings.save();
  }

  /// A settings page was left: store the settings and put them to work.
  /// [reconnect] when something changed that the server is told at login,
  /// [inputs] when the hardware keys were set.
  Future<void> settingsEdited({required bool reconnect, bool inputs = false}) async {
    if (reconnect) return applySettings(settings);
    await settings.save();
    if (inputs) {
      await _startPttInput();
      await _startPocPtt();
    }
    notifyListeners();
  }

  Future<void> applySettings(Settings s) async {
    settings = s;
    audio.micGainDb = s.micGainDb;
    audio.txAutoLevel = s.micAuto;
    audio.captureTx = s.txCapture;
    replay.capacity = s.replayCount;
    audio.noiseSuppression = s.noiseSuppression;
    audio.rxLevel = s.rxLevel;
    audio.rxGainDb = s.rxGainDb;
    audio.rxTargetDb = s.rxTargetDb;
    audio.rxMaxDb = s.rxMaxDb;
    await s.save();
    await _startPttInput();
    await _startPocPtt();
    await connect();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _deniedTimer?.cancel();
    _sosClearedTimer?.cancel();
    _statusAssignedTimer?.cancel();
    _ledStartTimer?.cancel();
    _sosHoldTimer?.cancel();
    _sosRetryTimer?.cancel();
    _replayTimer?.cancel();
    _stopPttInput();
    _pocSub?.cancel();
    PocPtt.stop();
    disconnect();
    location.stop();
    audio.dispose();
    super.dispose();
  }
}

/// `SERVICE_NETWORKS` JSON → the server's own network first, then the linked ones.
List<LinkedNetwork> parseNetworks(String json) {
  try {
    final j = jsonDecode(json) as Map<String, dynamic>;
    final own = j['this'] as Map<String, dynamic>?;
    return [
      if (own != null) LinkedNetwork(own['mcc'] as int? ?? 0, own['mnc'] as int? ?? 0, tr('This server'), own: true),
      for (final n in (j['networks'] as List? ?? []).cast<Map<String, dynamic>>())
        LinkedNetwork(n['mcc'] as int? ?? 0, n['mnc'] as int? ?? 0, n['name'] as String? ?? '?', up: n['up'] as bool? ?? false),
    ];
  } catch (_) {
    return const [];
  }
}

/// `SERVICE_GROUP_ACCESS` for a terminal (docs/Brew-Extensions.md 12.3):
/// `{"groups":[{"gssi":N,"access":"refused"|"listen"}],"managed"?:true,"listed"?:[..]}`.
(Map<int, GroupAccess>, Set<int>?) parseGroupAccess(String json) {
  try {
    final j = jsonDecode(json) as Map<String, dynamic>;
    final groups = <int, GroupAccess>{
      for (final g in (j['groups'] as List? ?? []).cast<Map<String, dynamic>>())
        if (g['gssi'] is int)
          g['gssi'] as int: switch (g['access']) {
            'refused' => GroupAccess.refused,
            'listen' => GroupAccess.listen,
            _ => GroupAccess.open,
          },
    }..removeWhere((_, a) => a == GroupAccess.open);
    final listed = j['managed'] == true ? {...(j['listed'] as List? ?? []).whereType<int>()} : null;
    return (groups, listed);
  } catch (_) {
    return (const <int, GroupAccess>{}, null);
  }
}
