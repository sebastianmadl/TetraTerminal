import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// One received group transmission kept for replay: the decoded 8 kHz frames
/// exactly as the core handed them over (kept by reference, never copied).
class ReplayClip {
  ReplayClip({required this.callId, required this.gssi, required this.talker, this.talkerName, this.groupName, this.emergency = false, DateTime? time})
      : time = time ?? DateTime.now();

  final String callId;
  final int gssi;
  final int talker;
  final String? talkerName;
  final String? groupName;
  final bool emergency;
  final DateTime time;

  final frames = <Int16List>[];
  int samples = 0;

  Duration get length => Duration(microseconds: samples * 1000000 ~/ ReplayBuffer.sampleRate);
}

/// The last received group transmissions, newest first, as a ring of at most
/// [capacity] clips: a finished transmission pushes out the oldest one.
///
/// Memory only (nothing is written to storage) and as light as possible on
/// the CPU: recording a frame is one map lookup and one list append; with
/// [capacity] 0 (off) nothing is kept at all.
class ReplayBuffer extends ChangeNotifier {
  static const sampleRate = 8000;
  static const maxClips = 10;

  /// Longest transmission kept (the server's maximum transmission time);
  /// anything beyond is not kept.
  static const maxLength = Duration(minutes: 3);
  static final maxSamples = maxLength.inSeconds * sampleRate;

  int _capacity = 0;
  int get capacity => _capacity;
  bool get enabled => _capacity > 0;

  /// 0 = off (also drops what was kept), otherwise 1 to [maxClips].
  set capacity(int n) {
    n = n.clamp(0, maxClips);
    if (n == _capacity) return;
    _capacity = n;
    if (n == 0) _open.clear();
    if (_trim() || n == 0) notifyListeners();
  }

  final _open = <String, ReplayClip>{};
  final _clips = <ReplayClip>[];

  /// Finished transmissions, newest first.
  List<ReplayClip> get clips => List.unmodifiable(_clips);

  /// A group transmission began (one call id per talker).
  void started(ReplayClip clip) {
    if (!enabled) return;
    _open[clip.callId] = clip;
  }

  /// A decoded frame that was played to the speaker. Only transmissions
  /// announced by [started] are kept (no private calls).
  void audio(String callId, Int16List pcm) {
    final c = _open[callId];
    if (c == null || c.samples >= maxSamples) return;
    c.frames.add(pcm);
    c.samples += pcm.length;
  }

  /// The transmission ended: it becomes the newest clip, if it was heard.
  void ended(String callId) {
    final c = _open.remove(callId);
    if (c == null || c.samples == 0) return;
    _clips.insert(0, c);
    _trim();
    notifyListeners();
  }

  /// The link dropped: keep what was heard so far.
  void endAll() {
    for (final id in _open.keys.toList()) {
      ended(id);
    }
  }

  bool _trim() {
    if (_clips.length <= _capacity) return false;
    _clips.removeRange(_capacity, _clips.length);
    return true;
  }
}
