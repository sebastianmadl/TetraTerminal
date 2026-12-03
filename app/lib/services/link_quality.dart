import 'package:flutter/foundation.dart';

/// One ping to the server: the round trip, or null when no answer came.
class PingSample {
  const PingSample(this.at, this.ms);
  final DateTime at;
  final int? ms;
}

/// How good the connection to the server is, from the measurements of the
/// core (tetra_core `quality.rs`): a WebSocket ping every 10 s (every 2 s
/// during voice and while the figures are shown).
///
/// The [level] comes from the pings alone. Brew runs over TCP and the pings
/// travel in the same connection as the voice, so whatever holds up voice on
/// our side holds up a ping too. A steady delay does not hurt a half-duplex
/// call; what does is the delay changing, because the playout buffer only
/// covers about 180 ms. So the level looks at the usual round trip with wide
/// limits and at how much the pings differ from one another.
///
/// How the received voice arrived (late frames, drop-outs) is shown but does
/// not change the level: it also depends on the talker's side (their radio
/// link, a bridge from another network), which says nothing about our
/// connection.
///
/// Listeners are told about every measurement.
class LinkQuality extends ChangeNotifier {
  LinkQuality({DateTime Function()? clock}) : clock = clock ?? DateTime.now;

  /// The time source (tests and screen renders set their own).
  DateTime Function() clock;
  DateTime _clock() => clock();

  /// Pings kept for the graph.
  static const keep = 30;

  /// Usual round trip below these: very good, good, fair. Above: poor.
  static const veryGoodMs = 125, goodMs = 250, fairMs = 500;

  /// Pings differing by less than these on average: very good, good, fair.
  static const steadyMs = 40, unevenMs = 100, roughMs = 200;

  /// A measurement older than this says nothing about now.
  static const _fresh = Duration(seconds: 30);
  static const _voiceWindow = Duration(seconds: 60);
  static const _stallWindow = Duration(minutes: 5);

  final List<PingSample> pings = [];
  int _missed = 0;
  final List<({DateTime at, int frames, int late, int jitterMs})> _voice = [];
  final List<DateTime> _stalls = [];
  bool _wasOnline = false;

  /// Connections lost and made again since the app started.
  int reconnects = 0;

  /// A measurement from the core.
  void add({int? rttMs, required int missed, int? jitterMs, int frames = 0, int late = 0, int stalls = 0}) {
    final now = _clock();
    pings.add(PingSample(now, rttMs));
    if (pings.length > keep) pings.removeRange(0, pings.length - keep);
    _missed = missed;
    if (frames > 0) _voice.add((at: now, frames: frames, late: late, jitterMs: jitterMs ?? 0));
    for (var i = 0; i < stalls; i++) {
      _stalls.add(now);
    }
    _voice.removeWhere((v) => now.difference(v.at) > _voiceWindow);
    _stalls.removeWhere((t) => now.difference(t) > _stallWindow);
    notifyListeners();
  }

  /// The connection is up.
  void connected() {
    if (_wasOnline) reconnects++;
    _wasOnline = true;
    notifyListeners();
  }

  /// The connection ended: the measurements of it say nothing any more.
  /// [byHand]: disconnected by the user, the next connection is no reconnect.
  void disconnected({bool byHand = false}) {
    pings.clear();
    _missed = 0;
    _voice.clear();
    if (byHand) _wasOnline = false;
    notifyListeners();
  }

  PingSample? get _last => pings.isEmpty ? null : pings.last;
  bool get _stale => _last == null || _clock().difference(_last!.at) > _fresh;

  /// Last round trip in ms; null without a fresh answer.
  int? get pingMs => _stale ? null : _last!.ms;

  List<int> get _freshMs {
    final now = _clock();
    return [for (final p in pings) if (p.ms != null && now.difference(p.at) <= const Duration(seconds: 60)) p.ms!];
  }

  /// The usual round trip: the middle one of the last five answers, so a
  /// single slow ping does not change the picture.
  int? get typicalMs {
    final all = _freshMs;
    final ms = all.sublist(all.length > 5 ? all.length - 5 : 0)..sort();
    return ms.isEmpty ? null : ms[ms.length ~/ 2];
  }

  /// How much the pings of the last minute differ from one to the next, on
  /// average; null with fewer than three answers.
  int? get pingJitterMs {
    final ms = _freshMs;
    if (ms.length < 3) return null;
    var sum = 0;
    for (var i = 1; i < ms.length; i++) {
      sum += (ms[i] - ms[i - 1]).abs();
    }
    return (sum / (ms.length - 1)).round();
  }

  Iterable<({DateTime at, int frames, int late, int jitterMs})> get _recentVoice {
    final now = _clock();
    return _voice.where((v) => now.difference(v.at) <= _voiceWindow);
  }

  /// Jitter of the voice last received, ms; null when none came in the last minute.
  int? get voiceJitterMs => _recentVoice.isEmpty ? null : _recentVoice.last.jitterMs;

  /// Share of the voice frames of the last minute that came too late, percent.
  int? get latePercent {
    final v = _recentVoice;
    if (v.isEmpty) return null;
    final frames = v.fold<int>(0, (a, b) => a + b.frames);
    final late = v.fold<int>(0, (a, b) => a + b.late);
    return frames == 0 ? null : (late * 100 / frames).round();
  }

  /// Drop-outs (gaps in running speech) in the last five minutes.
  int get stalls {
    final now = _clock();
    return _stalls.where((t) => now.difference(t) <= _stallWindow).length;
  }

  /// 4 very good, 3 good, 2 fair, 1 poor, 0 the server does not answer;
  /// null while nothing is known (not measured yet, or measurements too old).
  int? get level {
    if (_stale) return null;
    if (_missed >= 2) return 0;
    final ms = typicalMs;
    if (ms == null) return _missed > 0 ? 0 : null;
    if (_missed > 0) return 1;
    final byPing = ms < veryGoodMs ? 4 : ms < goodMs ? 3 : ms < fairMs ? 2 : 1;
    final j = pingJitterMs ?? 0;
    final bySteadiness = j < steadyMs ? 4 : j < unevenMs ? 3 : j < roughMs ? 2 : 1;
    return byPing < bySteadiness ? byPing : bySteadiness;
  }

  /// English name of a [level] (translated where it is shown).
  static String word(int level) => const ['No answer', 'Poor', 'Fair', 'Good', 'Very good'][level.clamp(0, 4)];
}
