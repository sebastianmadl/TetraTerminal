import 'dart:math' as math;

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart' show AndroidAudioSource;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tetra_terminal/model/settings.dart';
import 'package:tetra_terminal/services/audio_io.dart';
import 'package:tetra_terminal/services/tx_level.dart';

class _Secrets implements SecretStore {
  final v = <String, String>{};
  @override
  Future<String?> read(String key) async => v[key];
  @override
  Future<void> write(String key, String value) async => v[key] = value;
  @override
  Future<void> delete(String key) async => v.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('microphone maximum level: the ceiling follows the setting and stays in its range', () {
    expect(txPeakLimit(-9), closeTo(11626, 1));
    expect(txPeakLimit(-20), closeTo(3277, 1));
    expect(txPeakLimit(0), txPeakLimit(-3), reason: 'never up to full scale');
    expect(txPeakLimit(-60), txPeakLimit(-24));
  });

  test('overdriven speech stays under the maximum level and keeps its shape (no flat tops)', () {
    final lim = PeakLimiter(limit: txPeakLimit(-15));
    final out = <double>[for (var i = 0; i < 1600; i++) lim.process(30000 * math.sin(2 * math.pi * 500 * i / 8000))];
    final tail = out.sublist(800);
    final peak = tail.map((v) => v.abs()).reduce(math.max);
    expect(peak, lessThanOrEqualTo(txPeakLimit(-15) + 1));
    expect(peak, greaterThan(txPeakLimit(-15) * 0.8));
    // A clipped sine sits on the ceiling for many samples; a turned-down one only touches it.
    final atTop = tail.where((v) => v.abs() > peak * 0.999).length;
    expect(atTop, lessThan(tail.length ~/ 4), reason: 'hard clipping would hold about 7 of 8 samples there');
  });

  test('microphone maximum level is -9 dB by default and survives a save', () async {
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    final s = Settings();
    expect(s.micMaxDb, -9);
    s.micMaxDb = -15;
    await s.save();
    expect((await Settings.load()).micMaxDb, -15);
  });

  test('PoC radio audio mode: half duplex for PTT, duplex in a call, off with the microphone closed', () {
    expect(pocAudioState(mic: true), 'half');
    expect(pocAudioState(mic: true, duplex: true), 'duplex');
    expect(pocAudioState(mic: false), 'off');
    expect(pocAudioState(mic: false, duplex: true), 'off');
  });

  test('PoC radio: the call path only with a speaker microphone plugged in, never on other devices', () {
    const builtIn = [AndroidAudioDeviceType.builtInMic, AndroidAudioDeviceType.telephony];
    expect(pocCallPath(pocDevice: true, inputs: builtIn), isFalse, reason: 'the built-in microphone stays on the plain path');
    expect(pocCallPath(pocDevice: true, inputs: [...builtIn, AndroidAudioDeviceType.wiredHeadset]), isTrue);
    expect(pocCallPath(pocDevice: true, inputs: [...builtIn, AndroidAudioDeviceType.usbHeadset]), isTrue);
    expect(pocCallPath(pocDevice: true, inputs: const []), isFalse);
    expect(pocCallPath(pocDevice: false, inputs: [...builtIn, AndroidAudioDeviceType.wiredHeadset]), isFalse, reason: 'a normal phone with a headset');
  });

  test('Android microphone source: plain for PTT, the call path in duplex or for a speaker microphone', () {
    expect(androidMicSource(duplex: false), AndroidAudioSource.mic);
    expect(androidMicSource(duplex: true), AndroidAudioSource.voiceCommunication);
    expect(androidMicSource(duplex: false, callPath: true), AndroidAudioSource.voiceCommunication);
  });

  test('loudspeaker mode moves off the receiver if iOS fell back to it', () {
    expect(iosOverride(speaker: true, outputs: [AVAudioSessionPort.builtInReceiver]), AVAudioSessionPortOverride.speaker);
  });

  test('earpiece mode clears the override when the loudspeaker plays', () {
    expect(iosOverride(speaker: false, outputs: [AVAudioSessionPort.builtInSpeaker]), AVAudioSessionPortOverride.none);
  });

  test('a route that is already right is not touched (no hardware reconfiguration, no chirping)', () {
    expect(iosOverride(speaker: true, outputs: [AVAudioSessionPort.builtInSpeaker]), isNull);
    expect(iosOverride(speaker: false, outputs: [AVAudioSessionPort.builtInReceiver]), isNull);
  });

  test('a headset or Bluetooth device always wins', () {
    for (final port in [AVAudioSessionPort.headphones, AVAudioSessionPort.bluetoothHfp, AVAudioSessionPort.bluetoothA2dp, AVAudioSessionPort.carAudio]) {
      expect(iosOverride(speaker: true, outputs: [port]), isNull, reason: '$port');
      expect(iosOverride(speaker: false, outputs: [port]), isNull, reason: '$port');
    }
    expect(isHeadset(AndroidAudioDeviceType.bluetoothSco), isTrue);
    expect(isHeadset(AndroidAudioDeviceType.wiredHeadset), isTrue);
    expect(isHeadset(AndroidAudioDeviceType.builtInSpeaker), isFalse);
    expect(isHeadset(AndroidAudioDeviceType.builtInEarpiece), isFalse);
  });

  test('only a full-duplex call puts iOS into call mode (call volume)', () {
    for (final speaker in [true, false]) {
      expect(sessionConfig(speaker: speaker, duplex: false).avAudioSessionMode, AVAudioSessionMode.defaultMode, reason: 'speaker=$speaker');
      expect(sessionConfig(speaker: speaker, duplex: true).avAudioSessionMode, AVAudioSessionMode.voiceChat, reason: 'speaker=$speaker');
    }
    final loud = sessionConfig(speaker: true, duplex: true).avAudioSessionCategoryOptions!;
    expect(loud.contains(AVAudioSessionCategoryOptions.defaultToSpeaker), isTrue);
    final ear = sessionConfig(speaker: false, duplex: false).avAudioSessionCategoryOptions!;
    expect(ear.contains(AVAudioSessionCategoryOptions.defaultToSpeaker), isFalse);
  });

  test('Android earpiece: call mode and voice-call playback (media audio never reaches the earpiece)', () {
    final ear = androidRoute(headset: false, speaker: false);
    expect(ear, AndroidRoute.earpiece);
    expect(ear.mode, AndroidAudioHardwareMode.inCommunication);
    expect(ear.voiceCallPlayback, isTrue);
  });

  test('Android loudspeaker and headset stay media audio in normal mode', () {
    for (final r in [androidRoute(headset: false, speaker: true), androidRoute(headset: true, speaker: true), androidRoute(headset: true, speaker: false)]) {
      expect(r.mode, AndroidAudioHardwareMode.normal, reason: '$r');
      expect(r.voiceCallPlayback, isFalse, reason: '$r');
    }
    expect(androidRoute(headset: true, speaker: false), AndroidRoute.headset);
  });

  test('Android full-duplex call runs as a voice call, so the echo canceller has its reference', () {
    final loud = androidRoute(headset: false, speaker: true, duplex: true);
    expect(loud, AndroidRoute.callSpeaker);
    expect(loud.mode, AndroidAudioHardwareMode.inCommunication);
    expect(loud.voiceCallPlayback, isTrue);
    expect(loud.speakerphone, isTrue);
    expect(loud.device!(AndroidAudioDeviceType.builtInSpeaker), isTrue);
    final head = androidRoute(headset: true, speaker: true, duplex: true);
    expect(head, AndroidRoute.callHeadset);
    expect(head.voiceCallPlayback, isTrue);
    expect(head.device!(AndroidAudioDeviceType.bluetoothSco), isTrue);
    expect(androidRoute(headset: false, speaker: false, duplex: true), AndroidRoute.earpiece);
    expect(AndroidRoute.earpiece.device!(AndroidAudioDeviceType.builtInEarpiece), isTrue);
  });

  test('iOS: the output switched on the system call screen is read back as the choice', () {
    expect(iosSpeakerOf([AVAudioSessionPort.builtInSpeaker]), isTrue);
    expect(iosSpeakerOf([AVAudioSessionPort.builtInReceiver]), isFalse);
    expect(iosSpeakerOf([AVAudioSessionPort.bluetoothHfp]), isNull);
    expect(iosSpeakerOf([]), isNull);
  });

  test('the choice is saved, loudspeaker by default', () async {
    SharedPreferences.setMockInitialValues({});
    Settings.secrets = _Secrets();
    final s = Settings();
    expect(s.speakerOut, isTrue);
    s.speakerOut = false;
    await s.save();
    expect((await Settings.load()).speakerOut, isFalse);
  });
}
