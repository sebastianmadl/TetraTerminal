import 'dart:convert';

/// Pre-coded status (brew-server extension `status-msg`, Brew-Extensions.md
/// 12l). A status is a 16 bit number (ETSI TS 100 392-2 V3.10.1 clause
/// 14.8.34); what the user values 0x8000 to 0xEFFF mean is the network's list,
/// which the server sends (`SERVICE_STATUS_LIST`).

/// Name of the extension in `X-Brew-Extensions`.
const extStatusMsg = 'status-msg';

/// Emergency (TS 100 392-2 table 14.72): sent by the SOS, never from the list.
const statusEmergency = 0x0000;

/// Answers (TCCA TTR 001-01 V7.0.0 clause 11.2, table 11).
const statusAck = 0xFE00;
const statusNotReachable = 0xFE05;

/// Call back request and urgent call back request (same table).
const statusCallback = 0xFEFF;
const statusCallbackUrgent = 0xFEFC;

bool isStatusAnswer(int v) => v >= 0xFE00 && v <= 0xFE1F;
bool isCallbackRequest(int v) => v == statusCallback || v == statusCallbackUrgent;

/// The values a network gives its own meaning to.
bool isUserStatus(int v) => v >= 0x8000 && v <= 0xEFFF;

String statusHex(int v) => '0x${v.toRadixString(16).toUpperCase().padLeft(4, '0')}';

enum StatusColor { none, green, blue, yellow, red }

class StatusEntry {
  const StatusEntry(this.value, this.name, this.color);
  final int value;
  final String name;
  final StatusColor color;

  Map<String, dynamic> toJson() => {'value': value, 'name': name, 'color': color.name};

  /// Unknown colours count as none; values outside 0x8000 to 0xEFFF are dropped.
  static StatusEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final v = j['value'], n = j['name'];
    if (v is! int || !isUserStatus(v) || n is! String) return null;
    final name = n.trim();
    if (name.isEmpty) return null;
    final c = StatusColor.values.where((c) => c.name == j['color']).firstOrNull ?? StatusColor.none;
    return StatusEntry(v, name.length > 40 ? name.substring(0, 40) : name, c);
  }
}

/// The last list the server sent: the statuses and the dispatch addresses
/// (the first one is the default target of "Set status").
class StatusList {
  const StatusList([this.entries = const [], this.dispatch = const []]);
  final List<StatusEntry> entries;
  final List<int> dispatch;

  bool get isEmpty => entries.isEmpty;
  StatusEntry? entry(int v) => entries.where((e) => e.value == v).firstOrNull;

  Map<String, dynamic> toJson() => {'list': [for (final e in entries) e.toJson()], 'dispatch': dispatch};

  /// A `SERVICE_STATUS_LIST`. `null` for broken JSON; unknown fields and bad
  /// entries are skipped.
  static StatusList? parse(String json) {
    try {
      return fromJson(jsonDecode(json));
    } catch (_) {
      return null;
    }
  }

  static StatusList? fromJson(Object? j) {
    if (j is! Map) return null;
    final list = j['list'], dispatch = j['dispatch'];
    return StatusList(
      [if (list is List) ...list.map(StatusEntry.fromJson).whereType<StatusEntry>()],
      [if (dispatch is List) for (final d in dispatch) if (d is int && d > 0 && d < 1 << 24) d],
    );
  }
}

/// How far a status we sent got: sent until the network answers (the answer
/// is off in many networks, so "sent" can be all there is).
enum StatusState { sent, accepted, unreachable, refused }

StatusState statusStateOf(int? answer) => switch (answer) {
      null => StatusState.sent,
      statusAck => StatusState.accepted,
      statusNotReachable => StatusState.unreachable,
      _ => StatusState.refused,
    };
