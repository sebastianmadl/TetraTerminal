import 'package:flutter/foundation.dart';

/// One ping to the server: the round trip, or null when no answer came.
class PingSample {
  const PingSample(this.at, this.ms);
  final DateTime at;
  final int? ms;
}

/// How good the connection to the server is, from the measurements of the
/// core (tetra_core `quality.rs`): a WebSocket ping every 10 s (every 2 s
/// during voice and while the figures are shown) and the spacing of the voice
/// frames received. Brew runs over TCP, so speech is not lost on a bad
/// connection, it arrives late: "late" is what the playout buffer cannot cover.
///
/// Listeners are told about every measurement; [level] is what the rest of
/// the app shows.
class LinkQuality extends ChangeNotifier {
  LinkQuality({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;

  /// Pings kept for the graph.
  static const keep = 30;

  /// Round trip below these: very good, good, fair. Above: poor.
  static const veryGoodMs = 150, goodMs = 300, fairMs = 600;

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

  /// The middle one of the last three answers, so one slow ping does not
  /// change the picture.
  int? get _typicalMs {
    final ms = [for (final p in pings.reversed) if (p.ms != null) p.ms!].take(3).toList()..sort();
    return ms.isEmpty ? null : ms[ms.length ~/ 2];
  }

  Iterable<({DateTime at, int frames, int late, int jitterMs})> get _recentVoice {
    final now = _clock();
    return _voice.where((v) => now.difference(v.at) <= _voiceWindow);
  }

  /// Jitter of the voice last received, ms; null when none came in the last minute.
  int? get jitterMs => _recentVoice.isEmpty ? null : _recentVoice.last.jitterMs;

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

  int get _recentStalls {
    final now = _clock();
    return _stalls.where((t) => now.difference(t) <= _fresh).length;
  }

  /// 4 very good, 3 good, 2 fair, 1 poor, 0 the server does not answer;
  /// null while nothing is known (not measured yet, or measurements too old).
  int? get level {
    if (_stale) return null;
    if (_missed >= 2) return 0;
    final ms = _typicalMs;
    if (ms == null) return _missed > 0 ? 0 : null;
    var l = ms < veryGoodMs ? 4 : ms < goodMs ? 3 : ms < fairMs ? 2 : 1;
    if (_missed > 0 && l > 1) l = 1;
    final late = latePercent, jitter = jitterMs, stalled = _recentStalls;
    if ((late ?? 0) >= 10 || (jitter ?? 0) >= 120 || stalled >= 2) {
      l = l > 1 ? 1 : l;
    } else if ((late ?? 0) >= 3 || (jitter ?? 0) >= 60 || stalled >= 1) {
      l = l > 2 ? 2 : l;
    } else if ((jitter ?? 0) >= 30) {
      l = l > 3 ? 3 : l;
    }
    return l;
  }

  /// English name of a [level] (translated where it is shown).
  static String word(int level) => const ['No answer', 'Poor', 'Fair', 'Good', 'Very good'][level.clamp(0, 4)];
}
