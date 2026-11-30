import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';
import 'package:record/record.dart' hide IosAudioCategory;
import 'package:tetra_mic/tetra_mic.dart';

import '../src/rust/api.dart' show TxDenoiser;
import 'noise_suppressor.dart';
import 'tx_level.dart';
import 'upsampler.dart';

/// 8 kHz mono PCM16 microphone capture and speaker playback.
///
/// The Rust core does all ACELP work; this layer only moves raw samples.
/// Third-party audio plugin calls are confined to this file so they can be
/// swapped (e.g. for a native AudioRecord/AudioTrack channel) without
/// touching the rest of the app.
class AudioIO {
  static const sampleRate = 8000;

  /// iOS plays at 48 kHz, converted here (see [Upsampler]); elsewhere the
  /// player takes the 8 kHz audio as it is.
  final Upsampler? _up = _isApple ? Upsampler() : null;
  int get _outRate => sampleRate * (_up?.factor ?? 1);

  /// The mic is captured at 16 kHz and decimated here with a proper low-pass.
  /// Asking Android for 8 kHz directly makes many devices resample badly
  /// (aliasing = glitches and whistles that the ACELP codec amplifies).
  static const _micRate = 16000;
  // Automatic level on both platforms: the raw iOS microphone is far hotter
  // than nominal, and the plain microphone source of Android PoC radios far
  // quieter (a Hytera P60 needed +12 dB and a raised voice), so Android may
  // raise speech further.
  final _decim = _Decimator2(level: _isApple ? TxLevel() : TxLevel(maxGainDb: 24));

  /// Diagnostics: keep each transmission's microphone and encoder input and
  /// hand them to [onTxCapture] when it ends.
  bool captureTx = false;
  void Function(TxCapture capture)? onTxCapture;
  TxCapture? _capture;

  /// Microphone trim in dB (applies immediately, also mid-transmission).
  set micGainDb(double db) => _decim.setTrimDb(db);

  /// Microphone level: automatic (speech brought to the nominal level, the
  /// gain is a trim on top) or manual (the gain alone sets the level).
  set txAutoLevel(bool on) => _decim.auto = on;

  /// Highest peak of the transmit audio in dB below full scale. Anything
  /// louder is turned down smoothly by the limiter instead of clipping.
  set micMaxDb(double db) => _decim.maxDb = db;

  /// Background noise suppression on the transmit path (from the next
  /// transmission on). See [NoiseSuppressor].
  bool get noiseSuppression => _decim.suppress;
  set noiseSuppression(bool on) => _decim.suppress = on;

  /// Received speech brought to one level, whoever talks.
  bool get rxLevel => _rx.enabled;
  set rxLevel(bool on) => _rx.enabled = on;
  final _rx = RxLeveller();

  /// Extra receive gain in dB, on top of the device volume.
  set rxGainDb(double db) => _rx.gainDb = db;

  /// Speech level the receive level control aims for (dB below full scale).
  set rxTargetDb(double db) => _rx.targetDb = db;

  /// Highest receive peak (dB below full scale).
  set rxMaxDb(double db) => _rx.maxDb = db;

  /// Peak levels for the meters: encoder input and what goes to the speaker.
  final txMeter = LevelMeter();
  final rxMeter = LevelMeter();

  /// Plays a 1 kHz tone at -12 dBFS for two seconds through the receive
  /// chain, to set the receive level without waiting for a call.
  void playTestTone() {
    _tone?.cancel();
    var n = 0;
    _tone = Timer.periodic(const Duration(milliseconds: 60), (t) {
      if (n >= 34) {
        t.cancel();
        _tone = null;
        return;
      }
      play(Int16List.fromList([for (var i = 0; i < 480; i++) (8231 * math.sin(2 * math.pi * 1000 * (n * 480 + i) / sampleRate)).round()]));
      n++;
    });
  }

  bool get testTonePlaying => _tone != null;
  Timer? _tone;

  /// Android PoC radios (Hytera): tells the radio's audio driver that a PoC
  /// call runs, with [pocAudioState]. Without it a P60 keeps recording from
  /// the built-in microphone while a speaker microphone is plugged in. Set by
  /// the model; null or a `false` answer means the device has no such mode.
  Future<bool> Function(String state)? pocAudio;

  /// Whether the device took the mode, i.e. is such a radio.
  Future<bool> _pocAudio({required bool mic, bool duplex = false}) async {
    try {
      return await pocAudio?.call(pocAudioState(mic: mic, duplex: duplex)) ?? false;
    } catch (_) {
      // Best effort: capture goes on with whatever microphone Android picks.
      return false;
    }
  }

  /// The audio inputs Android lists right now (empty if it cannot tell).
  Future<List<AndroidAudioDeviceType>> _androidInputs() async {
    try {
      return [for (final d in await AndroidAudioManager().getDevices(AndroidGetAudioDevicesFlags.inputs)) d.type];
    } catch (_) {
      return const [];
    }
  }

  /// Android capture; iOS uses [TetraMic], which survives hardware changes.
  /// Created on first use, so iOS never instantiates it.
  AudioRecorder? _rec;
  AudioRecorder get _recorder => _rec ??= AudioRecorder();
  StreamSubscription<Uint8List>? _micSub;
  bool _playerReady = false;
  DateTime _lastPlay = DateTime.fromMillisecondsSinceEpoch(0);
  final _carry = BytesBuilder(copy: false);

  /// Loudspeaker (true) or earpiece, the "phone mode" (false). A headset or
  /// Bluetooth device always wins over both.
  bool speaker = true;
  AudioSession? _session;

  Future<void> init() async {
    // flutter_pcm_sound sets its own AVAudioSession category in setup(), so it
    // goes first and our configuration below wins. iosAllowBackgroundAudio is
    // essential: without it the plugin silently drops every frame fed while the
    // app is not active (screen locked or in the background).
    await FlutterPcmSound.setup(
      sampleRate: _outRate,
      channelCount: 1,
      iosAudioCategory: IosAudioCategory.playAndRecord,
      iosAllowBackgroundAudio: true,
    );
    // iOS: playAndRecord so mic and speaker work together; normal playback
    // mode unless a full-duplex call runs (see sessionConfig). On Android
    // this requests voice-communication audio focus.
    final session = await AudioSession.instance;
    _session = session;
    await session.configure(_config());
    await session.setActive(true);
    // After a phone call or Siri the session is deactivated and the output unit
    // stopped. Reactivate and, in the background, restart the silence at once,
    // since iOS only lets an app keep (not start) audio there.
    session.interruptionEventStream.listen((e) async {
      if (e.begin) return;
      await resume();
    });
    // A plugin or the system can change the category or the route (headset
    // plugged in or out, another app): put the chosen output back. Our own
    // override is not answered, so this cannot loop.
    session.devicesChangedEventStream.listen((_) => _applyRoute());
    if (_isApple) {
      AVAudioSession().routeChangeStream.listen((c) {
        // An override comes from us or from the speaker button on the
        // system call screen (CallKit): follow it instead of undoing it.
        if (c.reason == AVAudioSessionRouteChangeReason.override) {
          _followOverride();
        } else {
          _applyRoute();
        }
      });
    }
    // ~120 ms of headroom: two Brew frames of jitter.
    await FlutterPcmSound.setFeedThreshold(_outRate ~/ 8);
    // The plugin reports how much is really queued; keeps our estimate honest.
    FlutterPcmSound.setFeedCallback((remaining) {
      _queue.sync(remaining ~/ (_up?.factor ?? 1));
      if (_keepAlive != null) _feedSilenceIfLow();
    });
    _playerReady = true;
    await _applyRoute();
  }

  /// Tests: the player counts as set up without the platform session.
  @visibleForTesting
  void debugPlayerReady() => _playerReady = true;

  /// Takes the audio session back after the system had it (phone call, Siri,
  /// the system call screen of an incoming private call).
  Future<void> resume() async {
    final session = _session;
    if (session == null) return;
    try {
      await session.setActive(true);
    } catch (_) {}
    await _applyRoute();
    if (_keepAlive != null) _feedSilenceIfLow();
  }

  static bool get _isApple => defaultTargetPlatform == TargetPlatform.iOS;

  AudioSessionConfiguration _config() => sessionConfig(speaker: speaker, duplex: _duplex);

  /// A full-duplex call with echo cancellation is running (see [startMic]).
  bool _duplex = false;

  /// Called when the output was switched outside the app (the speaker button
  /// on the iOS call screen), so the in-app button and the setting follow.
  void Function(bool speaker)? onSpeakerChanged;

  /// When the app itself last switched the output; overrides reported shortly
  /// after are its own and are not taken as a choice from outside.
  DateTime _ownSwitch = DateTime.fromMillisecondsSinceEpoch(0);

  /// Switches between loudspeaker and earpiece at once (also mid-call).
  Future<void> setSpeaker(bool on) async {
    speaker = on;
    _ownSwitch = DateTime.now();
    if (!_playerReady || _session == null) return;
    try {
      await _session!.configure(_config());
    } catch (_) {}
    await _applyRoute();
  }

  bool _routing = false;
  AndroidRoute? _androidRoute;

  /// iOS: the route was overridden. If that was not the app itself (the
  /// speaker button on the system call screen), take the new output as the
  /// choice.
  Future<void> _followOverride() async {
    if (_session == null || DateTime.now().difference(_ownSwitch) < const Duration(seconds: 2)) return;
    try {
      final outputs = (await AVAudioSession().currentRoute).outputs.map((o) => o.portType).toList();
      final now = iosSpeakerOf(outputs);
      if (now == null || now == speaker) return;
      speaker = now;
      _ownSwitch = DateTime.now();
      // defaultToSpeaker follows, so the next category change keeps the output.
      await _session!.configure(_config());
      onSpeakerChanged?.call(now);
    } catch (_) {}
  }

  /// Android plays as media audio, at media volume, except on the earpiece:
  /// Android only routes voice-call audio there. Switching rebuilds the
  /// player, which drops what is queued (a few tens of milliseconds).
  bool _androidVoiceCall = false;
  bool _rebuilding = false;

  Future<void> _androidPlayer({required bool voiceCall}) async {
    if (voiceCall == _androidVoiceCall || !_playerReady) return;
    _rebuilding = true;
    try {
      await FlutterPcmSound.setup(sampleRate: _outRate, channelCount: 1, androidVoiceCall: voiceCall);
      _androidVoiceCall = voiceCall;
    } catch (_) {
      // Keep a working player: back to the one that played before, and the
      // route is worked out again at the next change.
      _androidRoute = null;
      try {
        await FlutterPcmSound.setup(sampleRate: _outRate, channelCount: 1, androidVoiceCall: _androidVoiceCall);
      } catch (_) {}
    } finally {
      _rebuilding = false;
      _queue.sync(0);
    }
  }

  /// Puts the output where [speaker] says, unless a headset is connected.
  Future<void> _applyRoute() async {
    if (_session == null || _routing) return;
    _routing = true;
    try {
      if (_isApple) {
        final av = AVAudioSession();
        final outputs = (await av.currentRoute).outputs.map((o) => o.portType).toList();
        final o = iosOverride(speaker: speaker, outputs: outputs);
        if (o != null) {
          _ownSwitch = DateTime.now();
          await av.overrideOutputAudioPort(o);
        }
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        final am = AndroidAudioManager();
        final devices = await am.getDevices(AndroidGetAudioDevicesFlags.outputs);
        final route = androidRoute(headset: devices.any((d) => isHeadset(d.type)), speaker: speaker, duplex: _duplex);
        // Same as last time: nothing to do (each call can glitch the output).
        if (route == _androidRoute) return;
        _androidRoute = route;
        await am.setMode(route.mode);
        // Android 12+: the output of voice-call audio is chosen as the
        // communication device; older versions take the speakerphone switch.
        try {
          final want = route.device;
          final match = want == null ? const <AndroidAudioDeviceInfo>[] : (await am.getAvailableCommunicationDevices()).where((d) => want(d.type));
          if (match.isNotEmpty) {
            await am.setCommunicationDevice(match.first);
          } else {
            await am.clearCommunicationDevice();
          }
        } catch (_) {}
        await am.setSpeakerphoneOn(route.speakerphone);
        await _androidPlayer(voiceCall: route.voiceCallPlayback);
      }
    } catch (_) {
      // Routing is best effort; audio keeps playing on the current output.
    } finally {
      _routing = false;
    }
  }

  bool get micRunning => _micSub != null;

  /// Starts streaming microphone audio to [onPcm]. Echo cancellation is on
  /// so full-duplex calls do not feed the speaker back into the mic.
  ///
  /// [voiceProcessing] enables platform echo cancellation / noise suppression /
  /// AGC. Only full-duplex calls need it; in half-duplex PTT the speaker is
  /// silent while the mic is live, and the processing only distorts the signal
  /// the ACELP encoder sees (and on iOS contends with the playback engine).
  Future<void> startMic(void Function(Int16List pcm) onPcm, {bool voiceProcessing = false}) async {
    if (_micSub != null) return;
    _decim.reset();
    _carry.clear();
    final granted = _isApple ? await TetraMic.hasPermission() : await _recorder.hasPermission();
    if (!granted) {
      throw StateError('Microphone permission denied');
    }
    await _setDuplex(voiceProcessing);
    // Android: call mode is set before the recorder opens its voice source.
    await _applyRoute();
    final capture = _capture = captureTx ? TxCapture() : null;
    void onBytes(Uint8List bytes) {
      // Chunks can split a sample; keep any odd trailing byte for next time.
      _carry.add(bytes);
      final all = _carry.takeBytes();
      final even = all.length & ~1;
      if (even > 0) {
        final copy = Uint8List.fromList(all.sublist(0, even));
        final raw = copy.buffer.asInt16List();
        final samples = _decim.process(raw);
        txMeter.add(samples);
        capture?.addRaw(raw, _micRate);
        capture?.addEncoderInput(samples, sampleRate);
        if (samples.isNotEmpty) onPcm(samples);
      }
      if (even < all.length) _carry.add(all.sublist(even));
    }

    if (_isApple) {
      // Own capture: the record plugin fixes its converter at start and keeps
      // converting with it after the hardware was reconfigured mid-recording,
      // which the ACELP encoder turns into a loud tone.
      try {
        _micSub = await TetraMic.start(sampleRate: _micRate, voiceProcessing: voiceProcessing, onData: onBytes);
        _enginePlays = voiceProcessing;
      } catch (_) {
        await _setDuplex(false);
        rethrow;
      }
    } else {
      // Before the recorder opens: the driver picks the microphone then.
      final poc = await _pocAudio(mic: true, duplex: voiceProcessing);
      final callPath = pocCallPath(pocDevice: poc, inputs: poc ? await _androidInputs() : const []);
      final Stream<Uint8List> stream;
      try {
        stream = await _startRecorder(voiceProcessing, callPath);
      } catch (_) {
        await _pocAudio(mic: false);
        rethrow;
      }
      _micSub = stream.listen(onBytes);
    }
    await _applyRoute();
  }

  Future<Stream<Uint8List>> _startRecorder(bool voiceProcessing, bool callPath) => _recorder.startStream(RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: _micRate,
        numChannels: 1,
        echoCancel: voiceProcessing,
        noiseSuppress: voiceProcessing,
        autoGain: voiceProcessing,
        androidConfig: AndroidRecordConfig(
          // Full duplex: the voice-call source, which carries the platform
          // echo canceller (call mode and voice-call playback are already set,
          // see AndroidRoute). Otherwise the plain mic: on Samsung (and others)
          // voiceCommunication yields near-silent input unless the whole
          // system is in call mode. A PoC radio's speaker microphone is the
          // exception, see [pocCallPath].
          audioSource: androidMicSource(duplex: voiceProcessing, callPath: callPath),
        ),
      ));

  Future<void> stopMic() async {
    _enginePlays = false;
    await _micSub?.cancel();
    final wasRunning = _micSub != null;
    _micSub = null;
    _carry.clear();
    if (_isApple) {
      if (wasRunning) await TetraMic.stop();
    } else {
      if (await _recorder.isRecording()) await _recorder.stop();
      if (wasRunning) await _pocAudio(mic: false);
    }
    await _setDuplex(false);
    await _applyRoute();
    final capture = _capture;
    _capture = null;
    if (capture != null && !capture.isEmpty) onTxCapture?.call(capture);
  }

  /// Switches the session between call mode (full duplex) and normal playback.
  Future<void> _setDuplex(bool on) async {
    if (_duplex == on) return;
    _duplex = on;
    if (_session == null) return;
    try {
      await _session!.configure(_config());
    } catch (_) {}
  }

  final _queue = PlayoutQueue(sampleRate);

  /// iOS full-duplex call: the received audio plays through the capture
  /// engine, whose voice processing then cancels it from the microphone (it
  /// only cancels what goes out through itself). See [TetraMic.play].
  bool _enginePlays = false;

  void _feed(Int16List pcm, {bool keepAlive = false}) {
    if (_rebuilding) return;
    if (keepAlive && _enginePlays) {
      // The silence keeps the normal player running for after the call (iOS
      // cannot start it again in the background); no upsampler needed.
      _queue.fed(pcm.length);
      FlutterPcmSound.feed(PcmArrayInt16.fromList(Int16List(pcm.length * (_up?.factor ?? 1))));
      return;
    }
    _queue.fed(pcm.length);
    final up = _up;
    if (up != null) pcm = up.process(pcm);
    if (_enginePlays) {
      unawaited(TetraMic.play(pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes), sampleRate: _outRate).catchError((Object _) {}));
      return;
    }
    FlutterPcmSound.feed(PcmArrayInt16.fromList(pcm));
  }

  /// Plays one decoded Brew frame (480 samples = 60 ms).
  void play(Int16List pcm) {
    if (!_playerReady) return;
    // New talk spurt (or after an underrun): queue 60 ms of silence first so
    // network jitter between frames does not turn into clicks and gaps. Not
    // needed when keep-alive silence is still queued ahead of the frame.
    final now = DateTime.now();
    if (now.difference(_lastPlay) > const Duration(milliseconds: 150) && _queue.queuedSamples() < pcm.length) {
      _feed(Int16List(pcm.length));
    }
    _lastPlay = now;
    final out = _rx.process(pcm);
    rxMeter.add(out);
    _feed(out);
  }

  Timer? _keepAlive;

  void _feedSilenceIfLow() {
    if (!_playerReady) return;
    if (DateTime.now().difference(_lastPlay) < const Duration(milliseconds: 300)) return; // a call is playing
    final n = _queue.silenceToFeed();
    if (n > 0) _feed(Int16List(n), keepAlive: true);
  }

  /// Background operation on iOS: the app may keep running in the background
  /// (UIBackgroundModes `audio`) only while its audio session plays, and iOS
  /// refuses to *start* playback once the app is in the background. So silence
  /// must already be flowing when the app leaves the foreground: the model
  /// turns this on as soon as the app becomes inactive, and the first block is
  /// fed right away. Afterwards a short queue of silence is topped up (timer
  /// plus the plugin's low-buffer callback) so the output unit never runs dry;
  /// calls then play as usual. Costs some battery.
  void keepAlive(bool on) {
    if (on && _keepAlive != null) return;
    _keepAlive?.cancel();
    _keepAlive = null;
    if (!on || !_playerReady) return;
    _keepAlive = Timer.periodic(const Duration(milliseconds: 100), (_) => _feedSilenceIfLow());
    _feedSilenceIfLow();
  }

  Future<void> dispose() async {
    _tone?.cancel();
    keepAlive(false);
    await stopMic();
    await _rec?.dispose();
    await FlutterPcmSound.release();
  }
}

/// The audio session for the current state.
///
/// iOS: `playAndRecord` so mic and speaker work together, Bluetooth headsets
/// allowed, `defaultToSpeaker` only in loudspeaker mode. The session mode is
/// `voiceChat` only while a full-duplex call runs with echo cancellation:
/// that mode makes iOS treat the app as a phone call, so the volume buttons
/// set the call volume and the output is the quieter call level, even on the
/// loudspeaker. Group calls and PTT play in the default mode, at media volume.
/// Android: voice-communication audio focus (playback itself is media audio).
AudioSessionConfiguration sessionConfig({required bool speaker, required bool duplex}) => AudioSessionConfiguration(
      avAudioSessionCategory: AVAudioSessionCategory.playAndRecord,
      avAudioSessionCategoryOptions: (speaker ? AVAudioSessionCategoryOptions.defaultToSpeaker : AVAudioSessionCategoryOptions.none) |
          AVAudioSessionCategoryOptions.allowBluetooth |
          AVAudioSessionCategoryOptions.allowBluetoothA2dp,
      avAudioSessionMode: duplex ? AVAudioSessionMode.voiceChat : AVAudioSessionMode.defaultMode,
      androidAudioAttributes: const AndroidAudioAttributes(
        contentType: AndroidAudioContentType.speech,
        usage: AndroidAudioUsage.voiceCommunication,
      ),
      androidAudioFocusGainType: AndroidAudioFocusGainType.gainTransientMayDuck,
    );

/// Output ports that are a headset or another external device: they always
/// win over the loudspeaker / earpiece choice.
const _externalPorts = {
  AVAudioSessionPort.headphones,
  AVAudioSessionPort.bluetoothA2dp,
  AVAudioSessionPort.bluetoothHfp,
  AVAudioSessionPort.bluetoothLe,
  AVAudioSessionPort.carAudio,
  AVAudioSessionPort.usbAudio,
  AVAudioSessionPort.airPlay,
  AVAudioSessionPort.lineOut,
  AVAudioSessionPort.hdmi,
};

/// iOS output override needed for the current route, or `null` when the
/// route is already right. Only a wrong route is touched: every override
/// reconfigures the audio hardware, and doing it again and again on each route
/// notification (mic start/stop, category changes) breaks up the playback
/// into short dropouts, heard as chirping.
///
/// Loudspeaker mode: move off the receiver if iOS fell back to it. Earpiece
/// mode: clear the override if the loudspeaker is playing. A headset or other
/// external device is left alone.
AVAudioSessionPortOverride? iosOverride({required bool speaker, required List<AVAudioSessionPort?> outputs}) {
  if (outputs.any(_externalPorts.contains)) return null;
  if (speaker && outputs.contains(AVAudioSessionPort.builtInReceiver)) return AVAudioSessionPortOverride.speaker;
  if (!speaker && outputs.contains(AVAudioSessionPort.builtInSpeaker)) return AVAudioSessionPortOverride.none;
  return null;
}

/// iOS: which built-in output plays, `true` for the loudspeaker, `false` for
/// the receiver (earpiece), `null` for a headset or another external device.
bool? iosSpeakerOf(List<AVAudioSessionPort?> outputs) {
  if (outputs.any(_externalPorts.contains)) return null;
  if (outputs.contains(AVAudioSessionPort.builtInSpeaker)) return true;
  if (outputs.contains(AVAudioSessionPort.builtInReceiver)) return false;
  return null;
}

/// The audio mode a Hytera PoC radio is put in (its `poc_status` driver
/// parameter, as the radio's own PoC app sets it): 'half' while the microphone
/// runs for PTT, 'duplex' in a full-duplex call, 'off' when the microphone is
/// closed again.
String pocAudioState({required bool mic, bool duplex = false}) => !mic ? 'off' : (duplex ? 'duplex' : 'half');

/// The transmit limiter's ceiling as a sample value for [db] below full
/// scale, kept between -24 and -3 dB: the ACELP encoder turns peaks near
/// full scale into harsh beeps.
double txPeakLimit(double db) => 32767 * math.pow(10, db.clamp(-24, -3) / 20).toDouble();

/// A Hytera PoC radio with a speaker microphone plugged in records PTT audio
/// through the phone-call path, as the radio's own PoC app does: the firmware
/// sets level and filters for the accessory there. On the plain microphone
/// path the speaker microphone came in far too loud and crackling (P60),
/// while the built-in microphone sounds right on the plain path and stays
/// there.
bool pocCallPath({required bool pocDevice, required Iterable<AndroidAudioDeviceType> inputs}) =>
    pocDevice && inputs.any((t) => t == AndroidAudioDeviceType.wiredHeadset || t == AndroidAudioDeviceType.usbHeadset);

/// The Android recording source: the phone-call path in a full-duplex call
/// (it carries the echo canceller) or for a PoC radio's speaker microphone
/// ([callPath], see [pocCallPath]), else the plain microphone.
AndroidAudioSource androidMicSource({required bool duplex, bool callPath = false}) =>
    duplex || callPath ? AndroidAudioSource.voiceCommunication : AndroidAudioSource.mic;

/// Android output routes. The earpiece needs communication mode *and*
/// voice-call playback: Android plays media audio (`USAGE_MEDIA`) on the
/// loudspeaker or a headset only, whatever the speakerphone switch or the
/// communication device say. A full-duplex call runs entirely as a voice
/// call (communication mode, voice-call playback, voice-call mic source),
/// since the platform echo canceller only takes voice-call audio as its
/// reference; with media playback the loudspeaker came back into the mic.
/// Group calls and PTT on the loudspeaker or a headset stay media audio, at
/// media volume, as before.
enum AndroidRoute {
  headset(AndroidAudioHardwareMode.normal, false, false, null),
  speaker(AndroidAudioHardwareMode.normal, false, true, null),
  earpiece(AndroidAudioHardwareMode.inCommunication, true, false, _isEarpiece),
  callHeadset(AndroidAudioHardwareMode.inCommunication, true, false, isHeadset),
  callSpeaker(AndroidAudioHardwareMode.inCommunication, true, true, _isSpeaker);

  const AndroidRoute(this.mode, this.voiceCallPlayback, this.speakerphone, this.device);
  final AndroidAudioHardwareMode mode;
  final bool voiceCallPlayback;
  final bool speakerphone;

  /// The communication device to pick (Android 12+), `null` for none.
  final bool Function(AndroidAudioDeviceType)? device;
}

bool _isEarpiece(AndroidAudioDeviceType t) => t == AndroidAudioDeviceType.builtInEarpiece;
bool _isSpeaker(AndroidAudioDeviceType t) => t == AndroidAudioDeviceType.builtInSpeaker;

/// The Android route for the choice; a connected headset always wins.
AndroidRoute androidRoute({required bool headset, required bool speaker, bool duplex = false}) {
  if (headset) return duplex ? AndroidRoute.callHeadset : AndroidRoute.headset;
  if (!speaker) return AndroidRoute.earpiece;
  return duplex ? AndroidRoute.callSpeaker : AndroidRoute.speaker;
}

/// Android device types that count as a headset (they win over the choice).
bool isHeadset(AndroidAudioDeviceType t) => const {
      AndroidAudioDeviceType.wiredHeadset,
      AndroidAudioDeviceType.wiredHeadphones,
      AndroidAudioDeviceType.bluetoothSco,
      AndroidAudioDeviceType.bluetoothA2dp,
      AndroidAudioDeviceType.usbHeadset,
      AndroidAudioDeviceType.hearingAid,
    }.contains(t);

/// Estimates how much audio is still queued in the player, so keep-alive
/// silence keeps it from running dry (on iOS the output unit stops when empty
/// and cannot be restarted in the background) without piling up latency in
/// front of the next call. Corrected by the plugin's remaining-frames reports.
class PlayoutQueue {
  PlayoutQueue(this.rate, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final int rate;
  final DateTime Function() _clock;
  DateTime _until = DateTime.fromMillisecondsSinceEpoch(0);

  /// Top up when less than this is queued...
  int get lowWater => rate * 15 ~/ 100; // 150 ms
  /// ...with this much silence (keeps the queue, and call latency, under ~400 ms).
  int get block => rate * 25 ~/ 100; // 250 ms

  Duration _dur(int samples) => Duration(microseconds: samples * 1000000 ~/ rate);

  void fed(int samples) {
    final now = _clock();
    _until = (_until.isAfter(now) ? _until : now).add(_dur(samples));
  }

  void sync(int remainingSamples) => _until = _clock().add(_dur(remainingSamples));

  int queuedSamples() {
    final left = _until.difference(_clock());
    return left.isNegative ? 0 : left.inMicroseconds * rate ~/ 1000000;
  }

  /// Samples of silence to feed now (0 = enough queued).
  int silenceToFeed() => queuedSamples() < lowWater ? block : 0;
}

/// 16 kHz -> 8 kHz: windowed-sinc low-pass (cut-off 3.4 kHz) then keep every
/// second sample. Streaming: carries filter history between chunks.
class _Decimator2 {
  _Decimator2({this.level});

  /// Rumble and hum off before level control and encoder (both platforms).
  final _hp = HighPass();

  /// Background noise suppression, switched in the settings: speexdsp in the
  /// Rust core; the Dart [NoiseSuppressor] only where the core is not loaded
  /// (unit tests).
  Int16List Function(Int16List)? _ns;
  TxDenoiser? _speex;
  bool suppress = false;
  bool _suppressing = false; // fixed for one transmission

  /// Automatic level instead of the fixed built-in gain (the trim still applies).
  final TxLevel? level;

  static const _taps = 47;
  /// Built-in level (-4.4 dB); the user's trim is applied on top.
  static const _baseGain = 0.6;
  late double gain = level == null ? _baseGain : 1.0;

  /// Off: [level] is bypassed and [gain] alone sets the level.
  bool auto = true;

  void setTrimDb(double db) => gain = (level == null ? _baseGain : 1.0) * math.pow(10, db / 20).toDouble();
  final _lim = PeakLimiter(limit: txPeakLimit(-9));
  set maxDb(double db) => _lim.limit = txPeakLimit(db);
  static final List<double> _h = _design();

  static List<double> _design() {
    const fc = 3400 / 16000; // cycles per input sample
    const m = (_taps - 1) / 2;
    final h = List<double>.generate(_taps, (n) {
      final x = n - m;
      final sinc = x == 0 ? 2 * fc : math.sin(2 * math.pi * fc * x) / (math.pi * x);
      final w = 0.54 - 0.46 * math.cos(2 * math.pi * n / (_taps - 1));
      return sinc * w;
    });
    final sum = h.fold<double>(0, (a, b) => a + b);
    // Unity DC gain; level is applied in [process] (phone mics run hot, and a
    // near-clipping input makes the ACELP encoder produce harsh beeps).
    return [for (final v in h) v / sum];
  }

  List<double> _hist = List<double>.filled(_taps - 1, 0);
  int _count = 0;

  void reset() {
    _lim.reset();
    level?.reset();
    _hp.reset();
    _speex?.dispose();
    _speex = null;
    _ns = null;
    _suppressing = suppress;
    if (_suppressing) _ns = _newDenoiser();
    _hist = List<double>.filled(_taps - 1, 0);
    _count = 0;
  }

  Int16List Function(Int16List) _newDenoiser() {
    try {
      final d = _speex = TxDenoiser();
      return (x) => d.process(pcm: x);
    } catch (_) {
      final ns = NoiseSuppressor();
      return (x) => Int16List.fromList([for (final v in x) ns.process(v.toDouble()).round().clamp(-32768, 32767)]);
    }
  }

  Int16List process(Int16List input) {
    final n = input.length;
    final c = List<double>.filled(_taps - 1 + n, 0);
    for (var i = 0; i < _taps - 1; i++) {
      c[i] = _hist[i];
    }
    for (var i = 0; i < n; i++) {
      c[_taps - 1 + i] = input[i].toDouble();
    }
    final hp = <double>[];
    for (var k = 0; k < n; k++) {
      if ((_count + k).isEven) {
        var y = 0.0;
        final base = _taps - 1 + k;
        for (var t = 0; t < _taps; t++) {
          y += _h[t] * c[base - t];
        }
        hp.add(_hp.process(y));
      }
    }
    _count += n;
    _hist = c.sublist(n);
    final ns = _ns;
    final List<num> clean = (_suppressing && ns != null && hp.isNotEmpty)
        ? ns(Int16List.fromList([for (final v in hp) v.round().clamp(-32768, 32767)]))
        : hp;
    return Int16List.fromList([
      for (final h in clean) _lim.process((auto ? (level?.process(h.toDouble()) ?? h.toDouble()) : h.toDouble()) * gain).round().clamp(-32768, 32767),
    ]);
  }

}
