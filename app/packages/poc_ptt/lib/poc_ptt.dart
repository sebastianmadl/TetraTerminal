import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Raw events from the native side.
sealed class PocPttEvent {}

class PocPttPress extends PocPttEvent {
  PocPttPress(this.pressed, this.source);
  final bool pressed;
  /// key | broadcast | hytera | stop
  final String source;
}

/// One detent of the rotary knob: +1 next talkgroup, -1 previous.
class PocPttKnob extends PocPttEvent {
  PocPttKnob(this.step);
  final int step;
}

/// The knob was switched between talkgroups and volume ([volume] = the knob
/// now sets the volume).
class PocPttKnobMode extends PocPttEvent {
  PocPttKnobMode(this.volume);
  final bool volume;
}

/// The SOS (emergency) key went down or up.
class PocPttSos extends PocPttEvent {
  PocPttSos(this.pressed);
  final bool pressed;
}

/// The radio reported a long press of its SOS key (configure `sosLongPress`):
/// SOS on, or off again. The radio decides how long the key must be held.
class PocPttSosLong extends PocPttEvent {}

/// The key pressed while [PocPtt.learn] was on.
class PocPttLearned extends PocPttEvent {
  PocPttLearned(this.keyCode);
  final int keyCode;
}

/// The big PTT of a Hytera DMR radio (PDC680) as the radio's call app sees it.
class HyteraState {
  const HyteraState(this.status, this.keyOwner);
  /// The connection to the call app, e.g. 'connecting', 'registered, big PTT: app'.
  final String status;
  /// Who the call app gives the big PTT to: [ownerApp], [ownerRadio] or
  /// another value the radio reports; -1 = not known yet.
  final int keyOwner;

  static const ownerApp = 0;
  static const ownerRadio = 5;

  bool get registered => status.startsWith('registered');
}

/// One recording of the microphone test ([PocPtt.micTest]).
class MicTestResult {
  const MicTestResult({required this.ok, this.error, this.peak = 0, this.level = 0, this.device, this.silenced});

  factory MicTestResult.fromMap(Map<Object?, Object?> m) => MicTestResult(
        ok: m['ok'] == true,
        error: m['error'] as String?,
        peak: (m['peak'] as num?)?.toInt() ?? 0,
        level: (m['level'] as num?)?.toInt() ?? 0,
        device: m['device'] as String?,
        silenced: m['silenced'] as bool?,
      );

  /// The recorder started and delivered audio.
  final bool ok;
  /// Why it did not, as the device said it.
  final String? error;
  /// Loudest sample and average level, in percent of full scale.
  final int peak;
  final int level;
  /// The microphone Android routed the recording to ('built-in', 'wired headset', ...).
  final String? device;
  /// Android muted this recording because another app records (Android 10+); null = unknown.
  final bool? silenced;
}

/// The radio's broadcast for PTT released, derived from the one for pressed:
/// the last "down" (any case) becomes "up" in the same case, e.g.
/// `com.example.ptt.down` -> `com.example.ptt.up`,
/// `android.intent.action.PTT_DOWN` -> `android.intent.action.PTT_UP`.
/// Returns null when the action contains no "down".
String? deriveUpAction(String down) {
  final d = down.trim();
  final i = d.toLowerCase().lastIndexOf('down');
  if (i < 0) return null;
  final word = d.substring(i, i + 4);
  final up = word == 'DOWN' ? 'UP' : (word[0] == 'D' ? 'Up' : 'up');
  return d.substring(0, i) + up + d.substring(i + 4);
}

/// Hardware PTT on Android PoC radios: a key code and/or a broadcast pair,
/// plus an optional rotary knob for the talkgroup.
/// Android only; elsewhere [supported] is false and calls are no-ops.
class PocPtt {
  static const _m = MethodChannel('org.tetra/poc_ptt');
  static const _e = EventChannel('org.tetra/poc_ptt/events');

  /// The app's own actions, for automation apps (Tasker, MacroDroid, ...).
  static const ownDownAction = 'org.tetra.terminal.ptt.DOWN';
  static const ownUpAction = 'org.tetra.terminal.ptt.UP';

  static bool get supported => Platform.isAndroid;

  static final Stream<PocPttEvent> events = supported
      ? _e.receiveBroadcastStream().map<PocPttEvent>((raw) {
          final m = Map<String, dynamic>.from(raw as Map);
          return switch (m['type']) {
            'learned' => PocPttLearned(m['keyCode'] as int),
            'knob' => PocPttKnob(m['step'] as int),
            'knobMode' => PocPttKnobMode(m['volume'] as bool),
            'sos' => PocPttSos(m['pressed'] as bool),
            'sosLong' => PocPttSosLong(),
            _ => PocPttPress(m['pressed'] as bool, m['source'] as String? ?? 'key'),
          };
        }).asBroadcastStream()
      : const Stream.empty();

  /// [keyCode] 0 = no key. [downAction] empty = no radio broadcast; the
  /// release action is derived with [deriveUpAction]. [wake] brings the app to
  /// the front (and over the lock screen) on every press. [knobNextKey] /
  /// [knobPrevKey]: key codes of a rotary knob (0 = none), reported as [PocPttKnob].
  /// [sosKey]: key code of the SOS key, reported as [PocPttSos]; 0 = the
  /// firmware's own SOS key on radios that have one. [sosEnabled] false = no SOS key.
  /// [sosLongPress]: the SOS key is reported as [PocPttSosLong] when the
  /// radio sees a long press, not as press and release (Hytera PDC680).
  /// [knobToggleKey]: key that switches the knob between volume and
  /// talkgroups (0 = none), reported as [PocPttKnobMode]; [knobVolume]: the
  /// knob starts as the volume knob (kept until the key or this changes). [hyteraCallApi]: register with the call
  /// app of Hytera "dream" radios (PDC680), which then hands over its big PTT
  /// key (reported as [PocPttPress] with source 'hytera'). [pocAudio]: set the
  /// Hytera "poc_status" audio mode for the microphone on any model.
  static Future<void> configure({
    int keyCode = 0,
    String downAction = '',
    bool wake = false,
    int knobNextKey = 0,
    int knobPrevKey = 0,
    int sosKey = 0,
    bool sosEnabled = true,
    bool sosLongPress = false,
    int knobToggleKey = 0,
    bool knobVolume = false,
    bool hyteraCallApi = false,
    bool pocAudio = false,
  }) async {
    if (!supported) return;
    await _m.invokeMethod('configure', {
      'keyCode': keyCode,
      'downAction': downAction.trim(),
      'upAction': deriveUpAction(downAction),
      'wake': wake,
      'knobNextKey': knobNextKey,
      'knobPrevKey': knobPrevKey,
      'sosKey': sosKey,
      'sosEnabled': sosEnabled,
      'sosLongPress': sosLongPress,
      'knobToggleKey': knobToggleKey,
      'knobVolume': knobVolume,
      'hyteraCallApi': hyteraCallApi,
      'pocAudio': pocAudio,
    });
  }

  /// Brings the app to the front (and over the lock screen where the radio
  /// allows it), e.g. when the SOS key switched the emergency mode on.
  static Future<void> toFront() async {
    if (!supported) return;
    try {
      await _m.invokeMethod('toFront');
    } on PlatformException {
      // Not allowed from the background on this device.
    } on MissingPluginException {
      // Older native side.
    }
  }

  static Future<void> stop() async {
    if (!supported) return;
    await _m.invokeMethod('stop');
  }

  /// While on, the next key press is reported as [PocPttLearned] (and not used).
  static Future<void> learn(bool on) async {
    if (!supported) return;
    await _m.invokeMethod('learn', {'on': on});
  }

  /// Whether this build contains the background key service at all. The phone
  /// build leaves it out, because Play Protect blocks sideloaded apps with an
  /// Accessibility service.
  static Future<bool> keyServiceAvailable() async {
    if (!supported) return false;
    try {
      return await _m.invokeMethod<bool>('keyServiceAvailable') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Whether the background key service is switched on in Accessibility settings.
  static Future<bool> keyServiceEnabled() async {
    if (!supported) return false;
    return await _m.invokeMethod<bool>('keyServiceEnabled') ?? false;
  }

  /// LED test page: one of the firmware's own LED patterns by its id
  /// (Hytera `setLedFlashingMode`), on or off. False where there is none.
  static Future<bool> ledRaw(int id, bool on) async {
    if (!supported) return false;
    try {
      return await _m.invokeMethod<bool>('ledRaw', {'id': id, 'on': on}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// LED test page: the LED of a Hytera DMR radio (PDC680) in one of the
  /// colour values its DSP knows, 0 = off: steady, or blinking [on] / [off]
  /// ms without end when both are above 0. False on other devices.
  static Future<bool> ledColor(int color, {int on = 0, int off = 0}) async {
    if (!supported) return false;
    try {
      return await _m.invokeMethod<bool>('ledColor', {'color': color, 'on': on, 'off': off}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Status LED of the radio: 'tx' (red), 'rx' (green), 'notice' (orange) or
  /// 'off'. With [onMs] and [offMs] above 0 it blinks in that rhythm, also
  /// while the screen is off. Returns false where the device has no LED this
  /// app can drive (anything but Hytera PoC firmware).
  static Future<bool> led(String state, {int onMs = 0, int offMs = 0}) async {
    if (!supported) return false;
    try {
      return await _m.invokeMethod<bool>('led', {'state': state, 'on': onMs, 'off': offMs}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Audio mode of a Hytera PoC radio: 'half' while the microphone runs for
  /// PTT, 'duplex' in a full-duplex call, 'off' afterwards. The radio's audio
  /// driver needs it to take the microphone of a plugged speaker microphone
  /// instead of the built-in one. Returns false on every other device.
  static Future<bool> audio(String state) async {
    if (!supported) return false;
    try {
      return await _m.invokeMethod<bool>('pocAudio', {'state': state}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Device model and the audio inputs Android lists right now (diagnostics).
  static Future<String?> micInfo() async {
    if (!supported) return null;
    try {
      return await _m.invokeMethod<String>('micInfo');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Big PTT of a Hytera DMR radio (PDC680): the call app's state, or null
  /// where the app does not use the call app (any other device or profile).
  static Future<HyteraState?> hyteraState() async {
    if (!supported) return null;
    try {
      final m = await _m.invokeMethod<Map<Object?, Object?>>('hyteraState');
      if (m == null) return null;
      return HyteraState(m['status'] as String? ?? '', (m['keyOwner'] as num?)?.toInt() ?? -1);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Microphone test: records [millis] ms from the Android audio source
  /// [source] (MediaRecorder.AudioSource) with the audio mode [mode]
  /// (0 normal, 3 communication), optionally while the radio's call app is
  /// told about a PoC call ([voip]) or after the audio path was handed to
  /// Android ([path0], Hytera DMR radios). Everything is put back afterwards.
  static Future<MicTestResult> micTest({required int source, int mode = 0, bool voip = false, bool path0 = false, int millis = 1500}) async {
    if (!supported) return const MicTestResult(ok: false, error: 'not Android');
    try {
      final m = await _m.invokeMethod<Map<Object?, Object?>>(
          'micTest', {'source': source, 'mode': mode, 'voip': voip, 'path0': path0, 'millis': millis});
      return m == null ? const MicTestResult(ok: false, error: 'no answer') : MicTestResult.fromMap(m);
    } on PlatformException catch (e) {
      return MicTestResult(ok: false, error: e.message ?? e.code);
    } on MissingPluginException {
      return const MicTestResult(ok: false, error: 'not available');
    }
  }

  /// Speaks [text] with the device's text-to-speech engine: in [language]
  /// ('de', 'en') when given, else in the device language. Where the engine
  /// has no voice for [language], [fallback] is spoken in English instead.
  static Future<void> speak(String text, {String? language, String? fallback}) async {
    if (!supported) return;
    try {
      await _m.invokeMethod('speak', {'text': text, 'language': language, 'fallback': fallback});
    } on PlatformException {
      // No speech engine on this device.
    }
  }

  /// [count] short beeps (on the media stream), e.g. to confirm a key.
  static Future<void> beep(int count) async {
    if (!supported) return;
    try {
      await _m.invokeMethod('beep', {'count': count});
    } on PlatformException {
      // No tone generator.
    } on MissingPluginException {
      // Older native side.
    }
  }

  /// The last few hardware keys or key reports the plugin saw, newest first,
  /// one per line (diagnostics), or null.
  static Future<String?> lastSeen() async {
    if (!supported) return null;
    try {
      return await _m.invokeMethod<String>('lastSeen');
    } on PlatformException {
      return null;
    }
  }

  static Future<void> openKeyServiceSettings() async {
    if (!supported) return;
    await _m.invokeMethod('openKeyServiceSettings');
  }
}
