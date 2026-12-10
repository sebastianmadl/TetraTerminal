package org.tetra.poc_ptt

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.os.SystemClock
import android.provider.Settings
import android.speech.tts.TextToSpeech
import android.view.KeyEvent
import android.view.Window
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * Hardware PTT on Android PoC radios. Three inputs, all optional:
 *  - a key code (learned in the settings): seen by the app window while it is
 *    in front, and by [PocPttKeyService] when the user enabled it;
 *  - a pair of broadcast actions some radios send for their PTT key;
 *  - the app's own actions [ACTION_DOWN] / [ACTION_UP] for automation tools.
 * A second key can be the SOS key (see [PocPttHub.sosKey]).
 * "Wake" brings the app to the front (and over the lock screen) on a press.
 */
class PocPttPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var context: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private var activity: Activity? = null
    private var wrappedWindow: Window? = null
    private var receiver: BroadcastReceiver? = null
    private var downAction: String? = null
    private var upAction: String? = null
    private var wake = false
    private var hytera: HyteraCallApi? = null
    /** Set "poc_status" whatever the model (a profile that needs it, e.g. the PDC680). */
    private var forcePocAudio = false

    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        context = b.applicationContext
        methods = MethodChannel(b.binaryMessenger, "org.tetra/poc_ptt")
        methods.setMethodCallHandler(this)
        events = EventChannel(b.binaryMessenger, "org.tetra/poc_ptt/events")
        events.setStreamHandler(this)
        PocPttHub.onPress = { if (wake) bringToFront() }
    }

    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) {
        stop()
        PocPttHub.onPress = null
        PocPttHub.emit = null
        tts?.shutdown()
        tts = null
        ttsReady = false
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
    }

    override fun onListen(args: Any?, s: EventChannel.EventSink) {
        PocPttHub.emit = { m -> s.success(m) }
    }

    override fun onCancel(args: Any?) {
        PocPttHub.emit = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "configure" -> {
                configure(
                    call.argument<Int>("keyCode") ?: 0,
                    call.argument<String>("downAction"),
                    call.argument<String>("upAction"),
                    call.argument<Boolean>("wake") ?: false,
                )
                PocPttHub.knobNextKey = call.argument<Int>("knobNextKey") ?: 0
                PocPttHub.knobPrevKey = call.argument<Int>("knobPrevKey") ?: 0
                val toggle = call.argument<Int>("knobToggleKey") ?: 0
                val startVolume = call.argument<Boolean>("knobVolume") ?: false
                // The knob keeps the mode the toggle key gave it, until the key or the start mode changes.
                if (toggle != PocPttHub.knobToggleKey || startVolume != PocPttHub.knobStartVolume) PocPttHub.knobVolume = startVolume
                PocPttHub.knobToggleKey = toggle
                PocPttHub.knobStartVolume = startVolume
                PocPttHub.sosKey = call.argument<Int>("sosKey") ?: 0
                PocPttHub.sosEnabled = call.argument<Boolean>("sosEnabled") ?: true
                val wantPocAudio = call.argument<Boolean>("pocAudio") ?: false
                if (!wantPocAudio && forcePocAudio && !hasPocStatus(Build.MODEL)) setPocAudio("off")
                forcePocAudio = wantPocAudio
                if (call.argument<Boolean>("hyteraCallApi") == true) {
                    (hytera ?: HyteraCallApi(context).also { hytera = it }).start()
                } else {
                    hytera?.stop()
                }
                result.success(null)
            }
            "stop" -> { stop(); result.success(null) }
            "toFront" -> { bringToFront(); result.success(null) }
            "learn" -> { PocPttHub.learning = call.argument<Boolean>("on") ?: false; result.success(null) }
            "keyServiceEnabled" -> result.success(keyServiceEnabled())
            "keyServiceAvailable" -> result.success(keyServiceAvailable())
            "lastSeen" -> result.success(PocPttHub.lastSeen)
            "speak" -> {
                speak(Utterance(call.argument<String>("text") ?: "", call.argument<String>("language"), call.argument<String>("fallback")))
                result.success(null)
            }
            // LED test page: one firmware pattern on or off by its id.
            "ledRaw" -> result.success(setLedRaw(call.argument<Int>("id") ?: 0, call.argument<Boolean>("on") ?: false))
            // LED test page: the PDC680's LED in one colour value (0 = off).
            "ledColor" -> result.success(setLedColor(call.argument<Int>("color") ?: 0, call.argument<Int>("on") ?: 0, call.argument<Int>("off") ?: 0))
            "led" -> result.success(showLed(call.argument<String>("state") ?: "off", call.argument<Int>("on") ?: 0, call.argument<Int>("off") ?: 0))
            "beep" -> { beep(call.argument<Int>("count") ?: 1); result.success(null) }
            "pocAudio" -> result.success(setPocAudio(call.argument<String>("state") ?: "off"))
            "micInfo" -> result.success(micInfo())
            // Big PTT of Hytera DMR radios (PDC680): the call app's state for the settings screen.
            "hyteraState" -> result.success(hytera?.let { mapOf("status" to it.status, "keyOwner" to it.keyOwner) })
            // Microphone test page: one recording with the given source and mode, level and route back.
            "micTest" -> micTest(
                call.argument<Int>("source") ?: 1,
                call.argument<Int>("mode") ?: AudioManager.MODE_NORMAL,
                call.argument<Boolean>("voip") ?: false,
                call.argument<Boolean>("path0") ?: false,
                call.argument<Int>("millis") ?: 1500,
                result,
            )
            "openKeyServiceSettings" -> {
                context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun configure(keyCode: Int, down: String?, up: String?, wakeOnPress: Boolean) {
        PocPttHub.keyCode = keyCode
        PocPttHub.enabled = true
        wake = wakeOnPress
        applyWake()
        val d = down?.trim()?.takeIf { it.isNotEmpty() }
        val u = up?.trim()?.takeIf { it.isNotEmpty() }
        if (receiver != null && d == downAction && u == upAction) return
        unregister()
        downAction = d
        upAction = u
        val filter = IntentFilter().apply {
            addAction(ACTION_DOWN)
            addAction(ACTION_UP)
            d?.let { addAction(it) }
            u?.let { addAction(it) }
            KEY_BROADCASTS.forEach { addAction(it) }
            KNOB_NEXT_BROADCASTS.forEach { addAction(it) }
            KNOB_PREV_BROADCASTS.forEach { addAction(it) }
        }
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                val action = i.action ?: return
                when (action) {
                    ACTION_DOWN, downAction -> PocPttHub.setPressed(true, "broadcast")
                    ACTION_UP, upAction -> PocPttHub.setPressed(false, "broadcast")
                    in KNOB_NEXT_BROADCASTS -> PocPttHub.knobStep(1)
                    in KNOB_PREV_BROADCASTS -> PocPttHub.knobStep(-1)
                    in KEY_BROADCASTS -> {
                        // Key code and KeyEvent action (0 = down, 1 = up) as int extras.
                        // The channel knob reports its direction in "action" instead.
                        val code = i.getIntExtra("keycode", 0).takeIf { it != 0 } ?: i.getIntExtra("keyCode", 0)
                        val keyAction = i.getIntExtra("action", -1)
                        PocPttHub.lastSeen = "broadcast key $code action $keyAction"
                        if (keyAction in PocPttHub.KNOB_NEXT_CODES) {
                            PocPttHub.knobStep(1)
                        } else if (keyAction in PocPttHub.KNOB_PREV_CODES) {
                            PocPttHub.knobStep(-1)
                        } else if (code != 0 && (keyAction == KeyEvent.ACTION_DOWN || keyAction == KeyEvent.ACTION_UP)) {
                            PocPttHub.handleBroadcastKey(code, keyAction == KeyEvent.ACTION_DOWN)
                        }
                    }
                }
            }
        }
        // Exported: the radio's own system app sends these.
        if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(r, filter, Context.RECEIVER_EXPORTED)
        else context.registerReceiver(r, filter)
        receiver = r
    }

    private fun stop() {
        PocPttHub.enabled = false
        PocPttHub.learning = false
        PocPttHub.releaseIfPressed("stop")
        clearLedRaw()
        showLed("off", 0, 0)
        setPocAudio("off")
        hytera?.stop()
        wake = false
        applyWake()
        unregister()
    }

    private fun unregister() {
        receiver?.let { runCatching { context.unregisterReceiver(it) } }
        receiver = null
        downAction = null
        upAction = null
    }

    // ── Spoken talkgroup name ────────────────────────────────────────────────

    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsPending: Utterance? = null

    /**
     * A text to speak. With [language] ("de", "en") it is spoken in that
     * language (the app's, which may differ from the device's); where the
     * engine has no voice for it, [fallback] (English) is spoken instead, so
     * a German word is never read out by an English voice.
     */
    private data class Utterance(val text: String, val language: String?, val fallback: String?)

    /** Speaks with the device's text-to-speech engine. A newer text replaces the one being spoken. */
    private fun speak(u: Utterance) {
        if (u.text.isEmpty()) return
        if (tts == null) {
            ttsPending = u
            tts = TextToSpeech(context) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                if (ttsReady) ttsPending?.let { say(it) }
                ttsPending = null
            }
        } else if (ttsReady) {
            say(u)
        } else {
            ttsPending = u
        }
    }

    private fun say(u: Utterance) {
        val engine = tts ?: return
        var text = u.text
        val wanted = u.language?.let { Locale.forLanguageTag(it) } ?: Locale.getDefault()
        val ok = runCatching { engine.isLanguageAvailable(wanted) >= TextToSpeech.LANG_AVAILABLE }.getOrDefault(false)
        if (ok) {
            runCatching { engine.setLanguage(wanted) }
        } else if (u.fallback != null) {
            text = u.fallback
            runCatching { engine.setLanguage(Locale.ENGLISH) }
        }
        runCatching { engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "talkgroup") }
    }

    // ── Confirmation beeps ───────────────────────────────────────────────────

    private val beepHandler = Handler(Looper.getMainLooper())
    private var beepTone: ToneGenerator? = null

    /**
     * [count] beeps on the media stream, [BEEP_MS] long, one every
     * [BEEP_PERIOD_MS]. A steady DTMF tone, because TONE_PROP_BEEP only
     * sounds for about 35 ms whatever the duration, which made the second of
     * two beeps hard to tell (DK7TD). A new call cuts the last one off.
     */
    private fun beep(count: Int) {
        beepHandler.removeCallbacksAndMessages(null)
        beepTone?.let { runCatching { it.release() } }
        val tone = try {
            ToneGenerator(AudioManager.STREAM_MUSIC, 90)
        } catch (e: Throwable) {
            beepTone = null
            return
        }
        beepTone = tone
        val n = count.coerceIn(1, 5)
        for (i in 0 until n) beepHandler.postDelayed({ runCatching { tone.startTone(ToneGenerator.TONE_DTMF_D, BEEP_MS) } }, i * BEEP_PERIOD_MS)
        beepHandler.postDelayed({
            runCatching { tone.release() }
            if (beepTone === tone) beepTone = null
        }, n * BEEP_PERIOD_MS + 200)
    }

    // ── Status LED (Hytera PoC radios) ───────────────────────────────────────

    private var ledManager: Any? = null
    private var ledSet: java.lang.reflect.Method? = null
    private var ledUnavailable = false
    private var ledOn = 0

    /**
     * Shows transmit ("tx") / receive ("rx") / a notice ("notice", the
     * firmware's call hold pattern: orange) on the radio's status LED, "off"
     * otherwise. Uses the vendor's settings manager of Hytera PoC firmware
     * through reflection; returns false where that does not exist or refuses.
     */
    private fun setLed(state: String): Boolean {
        if (ledUnavailable) return false
        val want = when (state) { "tx" -> LED_POC_SEND; "rx" -> LED_POC_RECEIVE; "notice" -> LED_POC_CALL_HOLD; else -> 0 }
        return try {
            if (ledSet == null) {
                val cls = Class.forName("com.dream.autosdk.UserSettingManager")
                ledManager = cls.getDeclaredMethod("getInstance").apply { isAccessible = true }.invoke(null)
                ledSet = cls.getDeclaredMethod("setLedFlashingMode", Int::class.javaPrimitiveType, Boolean::class.javaPrimitiveType)
                    .apply { isAccessible = true }
            }
            if (want != ledOn) {
                if (ledOn != 0) ledSet!!.invoke(ledManager, ledOn, false)
                if (want != 0) ledSet!!.invoke(ledManager, want, true)
                ledOn = want
            }
            true
        } catch (e: Throwable) {
            ledUnavailable = true
            false
        }
    }

    private val ledRawOn = mutableSetOf<Int>()

    /**
     * Switches one of the firmware's own LED patterns (setLedFlashingMode id)
     * on or off, for the LED test page. Patterns the firmware blinks itself
     * keep their rhythm with the screen off.
     */
    private fun setLedRaw(id: Int, on: Boolean): Boolean {
        if (id <= 0) return false
        showLed("off", 0, 0)
        if (ledUnavailable) return false
        return try {
            ledSet!!.invoke(ledManager, id, on)
            if (on) ledRawOn.add(id) else ledRawOn.remove(id)
            true
        } catch (e: Throwable) {
            false
        }
    }

    private fun clearLedRaw() {
        for (id in ledRawOn.toList()) runCatching { ledSet?.invoke(ledManager, id, false) }
        ledRawOn.clear()
    }

    private val ledHandler = Handler(Looper.getMainLooper())
    private var ledBlink: Runnable? = null

    /**
     * The LED steady in [state], or blinking when both times are above 0:
     * [on] ms lit, [off] ms dark. The PoC firmware only knows steady
     * patterns, so the rhythm is made here, where it keeps running with the
     * screen off. Hytera DMR radios (PDC680) get it from their DSP instead.
     */
    private fun showLed(state: String, on: Int, off: Int): Boolean {
        ledBlink?.let { ledHandler.removeCallbacks(it) }
        ledBlink = null
        // setLed builds the reflection handles on first use; the test page needs them too.
        if (ledSet == null && !ledUnavailable) setLed("off")
        if (ledUnavailable && dreamLedBinder() != null) {
            return setDreamLed(dreamLedCommand(state, on, off))
        }
        if (state == "off" || on <= 0 || off <= 0) return setLed(state)
        var lit = false
        val blink = object : Runnable {
            override fun run() {
                lit = !lit
                if (!setLed(if (lit) state else "off")) return
                ledHandler.postDelayed(this, (if (lit) on else off).toLong())
            }
        }
        ledBlink = blink
        blink.run()
        return !ledUnavailable
    }

    // ── Status LED of Hytera DMR radios (PDC680) ─────────────────────────────

    private var dreamLed: IBinder? = null
    private var dreamLedChecked = false
    private var dreamLedCmd: IntArray? = null
    private val dreamLedRefresh = Runnable { dreamLedCmd?.let { sendDreamLed(it) }; scheduleDreamLedRefresh() }

    /**
     * The notification service of a Hytera DMR radio ("dream" firmware with a
     * radio DSP, PDC680), or null elsewhere. Its firmware added
     * setLedNotifyWithLedindex / turnOff to INotificationManager; the service
     * passes them to the DSP that drives the status LED (CommonManager
     * .sendControlLed), with no permission check. Read from the PDC680's
     * framework.jar and services.jar; not public API. Called through the raw
     * binder so hidden-API rules do not apply, and only when the radio's
     * "dsp_service" exists, because on other phones these transaction codes
     * mean something else.
     */
    private fun dreamLedBinder(): IBinder? {
        if (dreamLedChecked) return dreamLed
        dreamLedChecked = true
        dreamLed = runCatching {
            val get = Class.forName("android.os.ServiceManager").getMethod("getService", String::class.java)
            if (get.invoke(null, "dsp_service") == null) return@runCatching null
            (get.invoke(null, "notification") as? IBinder)
                ?.takeIf { it.interfaceDescriptor == NOTIFICATION_DESCRIPTOR }
        }.getOrNull()
        return dreamLed
    }

    /**
     * [cmd] = colour, on ms, off ms, cycles (see [dreamLedCommand]); null
     * switches the LED off. A new pattern goes out only after the old one was
     * switched off: sent on top of a running one, the DSP kept the old one
     * (DK7TD 2026-12-10: red stayed after transmitting until its minute ran
     * out, no green flash). The LED test page, which switches off first,
     * changed colours fine.
     */
    private fun setDreamLed(cmd: IntArray?): Boolean {
        ledHandler.removeCallbacks(dreamLedRefresh)
        if (cmd != null && dreamLedCmd?.contentEquals(cmd) == true) {
            scheduleDreamLedRefresh()
            return true
        }
        val wasOn = dreamLedCmd != null
        dreamLedCmd = cmd
        if (cmd == null) return dreamLedTransact(TX_LED_TURN_OFF) {}
        if (wasOn) dreamLedTransact(TX_LED_TURN_OFF) {}
        val ok = sendDreamLed(cmd)
        scheduleDreamLedRefresh()
        return ok
    }

    // A steady pattern is one long cycle; sending it again before that runs
    // out keeps it lit for as long as the state lasts. Blinking runs without
    // end (cycle 0) and needs no refresh, so it keeps going while the CPU sleeps.
    private fun scheduleDreamLedRefresh() {
        val cmd = dreamLedCmd ?: return
        if (cmd[3] != DREAM_LED_ENDLESS) ledHandler.postDelayed(dreamLedRefresh, DREAM_LED_REFRESH_MS)
    }

    private fun sendDreamLed(cmd: IntArray): Boolean = dreamLedTransact(TX_LED_NOTIFY) {
        // setLedNotifyWithLedindex(ledIndex, onTime, offTime, color, cycle)
        it.writeInt(0); it.writeInt(cmd[1]); it.writeInt(cmd[2]); it.writeInt(cmd[0]); it.writeInt(cmd[3])
    }

    private fun dreamLedTransact(code: Int, write: (Parcel) -> Unit): Boolean {
        val b = dreamLedBinder() ?: return false
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        return try {
            data.writeInterfaceToken(NOTIFICATION_DESCRIPTOR)
            write(data)
            b.transact(code, data, reply, 0)
            reply.readException()
            true
        } catch (e: Throwable) {
            false
        } finally {
            data.recycle()
            reply.recycle()
        }
    }

    /**
     * LED test page: the DMR radio's LED in colour [color] (0 = off), steady,
     * or blinking [on] / [off] ms without end when both are above 0. The
     * times go out as they are, to find what the DSP shows.
     */
    private fun setLedColor(color: Int, on: Int, off: Int): Boolean {
        showLed("off", 0, 0)
        if (dreamLedBinder() == null) return false
        return setDreamLed(when {
            color <= 0 -> null
            on > 0 && off > 0 -> intArrayOf(color, on, off, DREAM_LED_ENDLESS)
            else -> intArrayOf(color, DREAM_LED_STEADY_MS, 0, 1)
        })
    }

    // ── Microphone of a plugged accessory (Hytera PoC radios) ────────────────

    private var pocAudio = "off"

    /**
     * Tells the radio's audio driver that a PoC call runs: "half" (PTT),
     * "duplex" or "off". Hytera PoC firmware picks the microphone by this
     * vendor parameter: without it the built-in microphone stays in use while
     * a speaker microphone is plugged in. Returns false on any other device,
     * where nothing is set.
     */
    private fun setPocAudio(state: String): Boolean {
        // PDC680: the call app is told about the PoC call (its effect on the microphone is not known yet).
        hytera?.let {
            it.setInCall(state == "half" || state == "duplex")
            if (state == "half" || state == "duplex") recordingSnapshotLater()
        }
        if (!forcePocAudio && !hasPocStatus(Build.MODEL)) return false
        val want = when (state) { "half" -> "halfduplex"; "duplex" -> "duplex"; else -> "off" }
        if (want == pocAudio) return true
        return try {
            (context.getSystemService(Context.AUDIO_SERVICE) as AudioManager).setParameters("poc_status=$want")
            pocAudio = want
            true
        } catch (e: Throwable) {
            false
        }
    }

    /** Model and the audio inputs Android lists right now, for remote diagnosis. */
    private fun micInfo(): String {
        val inputs = try {
            (context.getSystemService(Context.AUDIO_SERVICE) as AudioManager)
                .getDevices(AudioManager.GET_DEVICES_INPUTS).map { inputName(it.type) }.distinct().joinToString(", ")
        } catch (e: Throwable) {
            "?"
        }
        val poc = if (forcePocAudio || hasPocStatus(Build.MODEL)) "PoC audio mode: $pocAudio" else "no PoC audio mode"
        val call = hytera?.let { ", Hytera call app: ${it.status}" } ?: ""
        val line = "${Build.MODEL}: ${inputs.ifEmpty { "no inputs" }} ($poc$call)"
        if (hytera == null) return line
        // Hytera DMR radios: what decides about the microphone there, as far as an app can see it.
        val dream = dreamAudioInfo(
            recordEnable = systemProperty("persist.sys.dream.record_enable"),
            callType = systemProperty("sys.drm.prop.current.call.type"),
            setModePoc = systemProperty("sys.dream.setmode.poc"),
        )
        return listOfNotNull(line, dream, lastTxRecording?.let { "last TX: $it" }).joinToString("\n")
    }

    /** A system property by reflection; "" where it is not set or cannot be read. */
    private fun systemProperty(key: String): String = try {
        Class.forName("android.os.SystemProperties").getMethod("get", String::class.java, String::class.java)
            .invoke(null, key, "") as? String ?: ""
    } catch (e: Throwable) {
        ""
    }

    // ── Microphone diagnosis (Hytera DMR radios) ─────────────────────────────

    private val micHandler = Handler(Looper.getMainLooper())

    /** What Android said about this app's recording shortly after the last transmission started. */
    @Volatile private var lastTxRecording: String? = null

    /** Half a second after the microphone was asked for: is the recording running, where, silenced? */
    private val takeSnapshot = Runnable { lastTxRecording = recordingSnapshot() }

    private fun recordingSnapshotLater() {
        micHandler.removeCallbacks(takeSnapshot)
        micHandler.postDelayed(takeSnapshot, SNAPSHOT_DELAY_MS)
    }

    private fun recordingSnapshot(): String {
        if (Build.VERSION.SDK_INT < 24) return "unknown (Android too old)"
        val configs = try {
            (context.getSystemService(Context.AUDIO_SERVICE) as AudioManager).activeRecordingConfigurations
        } catch (e: Throwable) {
            return "unknown (${e.javaClass.simpleName})"
        }
        if (configs.isEmpty()) return "no recording running"
        return configs.joinToString("; ") { c ->
            val silenced = if (Build.VERSION.SDK_INT >= 29) c.isClientSilenced else null
            recordingLine(c.clientAudioSource, c.audioDevice?.let { inputName(it.type) }, silenced)
        }
    }

    /**
     * Microphone test page: records [millis] ms from [source] with the audio
     * mode [mode], optionally while the call app is told about a PoC call
     * ([voip]) or after "nb_set_audio_path=0" ([path0], the value the system
     * itself sets at the end of every call; 1 is never sent). Runs on its own
     * thread and puts everything back afterwards. Result: ok, error, peak and
     * level in percent of full scale, device, silenced.
     */
    private fun micTest(source: Int, mode: Int, voip: Boolean, path0: Boolean, millis: Int, result: MethodChannel.Result) {
        Thread {
            val out = HashMap<String, Any?>()
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val oldMode = am.mode
            var rec: AudioRecord? = null
            val callApp = hytera
            try {
                if (mode != oldMode) am.mode = mode
                if (path0) am.setParameters("nb_set_audio_path=0")
                if (voip) {
                    if (callApp == null) throw IllegalStateException("no Hytera call app")
                    callApp.setInCall(true)
                    Thread.sleep(VOIP_SETTLE_MS)
                }
                val rate = 16000
                val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
                val r = AudioRecord(source, rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, maxOf(min, rate))
                rec = r
                if (r.state != AudioRecord.STATE_INITIALIZED) throw IllegalStateException("recorder not initialized")
                r.startRecording()
                if (r.recordingState != AudioRecord.RECORDSTATE_RECORDING) throw IllegalStateException("recording did not start")
                val buf = ShortArray(rate / 10)
                var peak = 0
                var sumSq = 0.0
                var count = 0L
                var device: String? = null
                var silenced: Boolean? = null
                val end = SystemClock.elapsedRealtime() + millis
                while (SystemClock.elapsedRealtime() < end) {
                    val n = r.read(buf, 0, buf.size)
                    if (n < 0) throw IllegalStateException("read error $n")
                    for (i in 0 until n) {
                        val v = buf[i].toInt()
                        val a = if (v < 0) -v else v
                        if (a > peak) peak = a
                        sumSq += v.toDouble() * v
                    }
                    count += n
                    if (Build.VERSION.SDK_INT >= 24) {
                        if (device == null) device = r.routedDevice?.let { inputName(it.type) }
                        if (silenced == null && Build.VERSION.SDK_INT >= 29) {
                            silenced = am.activeRecordingConfigurations.firstOrNull { it.clientAudioSessionId == r.audioSessionId }?.isClientSilenced
                        }
                    }
                }
                out["ok"] = true
                out["peak"] = percentOfFullScale(peak.toDouble())
                out["level"] = percentOfFullScale(if (count > 0) Math.sqrt(sumSq / count) else 0.0)
                out["device"] = device
                out["silenced"] = silenced
            } catch (e: Throwable) {
                out["ok"] = false
                out["error"] = listOfNotNull(e.javaClass.simpleName, e.message).joinToString(": ")
            } finally {
                runCatching { rec?.stop() }
                runCatching { rec?.release() }
                if (voip) callApp?.setInCall(false)
                runCatching { if (am.mode != oldMode) am.mode = oldMode }
            }
            micHandler.post { result.success(out) }
        }.start()
    }

    private fun inputName(type: Int): String = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "built-in"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired headset"
        AudioDeviceInfo.TYPE_USB_HEADSET -> "USB headset"
        AudioDeviceInfo.TYPE_USB_DEVICE -> "USB device"
        AudioDeviceInfo.TYPE_USB_ACCESSORY -> "USB accessory"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "Bluetooth"
        AudioDeviceInfo.TYPE_TELEPHONY -> "telephony"
        AudioDeviceInfo.TYPE_FM_TUNER -> "FM tuner"
        AudioDeviceInfo.TYPE_LINE_ANALOG -> "line in"
        AudioDeviceInfo.TYPE_REMOTE_SUBMIX -> "submix"
        else -> "type $type"
    }

    /** False in the phone build, which ships without the Accessibility service. */
    private fun keyServiceAvailable(): Boolean = try {
        context.packageManager.getServiceInfo(ComponentName(context, PocPttKeyService::class.java), 0)
        true
    } catch (e: Throwable) {
        false
    }

    private fun keyServiceEnabled(): Boolean {
        val me = ComponentName(context, PocPttKeyService::class.java).flattenToString()
        val list = Settings.Secure.getString(context.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: return false
        return list.split(':').any { it.equals(me, ignoreCase = true) }
    }

    // ── Wake & focus ─────────────────────────────────────────────────────────

    private fun applyWake() {
        val a = activity ?: return
        if (Build.VERSION.SDK_INT >= 27) {
            a.setShowWhenLocked(wake)
            a.setTurnScreenOn(wake)
        }
    }

    private fun bringToFront() {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        // Allowed from the background while our accessibility service is bound.
        runCatching { context.startActivity(launch) }
    }

    // ── Key events while the app window has focus ────────────────────────────

    override fun onAttachedToActivity(b: ActivityPluginBinding) = attach(b.activity)
    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) = attach(b.activity)
    override fun onDetachedFromActivityForConfigChanges() = detach()
    override fun onDetachedFromActivity() = detach()

    private fun attach(a: Activity) {
        activity = a
        val w = a.window
        val base = w.callback
        if (base !is KeyCallback) w.callback = KeyCallback(base)
        wrappedWindow = w
        applyWake()
    }

    private fun detach() {
        val w = wrappedWindow
        val cb = w?.callback
        if (cb is KeyCallback) w.callback = cb.base
        wrappedWindow = null
        activity = null
    }

    private class KeyCallback(val base: Window.Callback) : Window.Callback by base {
        override fun dispatchKeyEvent(event: KeyEvent): Boolean =
            PocPttHub.handleKey(event) || base.dispatchKeyEvent(event)
    }

    companion object {
        const val ACTION_DOWN = "org.tetra.terminal.ptt.DOWN"
        const val ACTION_UP = "org.tetra.terminal.ptt.UP"

        private const val SNAPSHOT_DELAY_MS = 600L
        private const val VOIP_SETTLE_MS = 300L

        /** A sample value (0..32767) in percent of full scale, rounded. */
        fun percentOfFullScale(v: Double): Int = Math.round(v * 100.0 / 32767.0).toInt().coerceIn(0, 100)

        /** One active recording for the microphone line, e.g. "source 1, built-in, silenced". */
        fun recordingLine(source: Int, device: String?, silenced: Boolean?): String =
            listOfNotNull("source $source", device, when (silenced) { true -> "silenced"; false -> "not silenced"; null -> null })
                .joinToString(", ")

        /**
         * The Hytera DMR system values that bear on the microphone. A recording
         * block by device policy (persist.sys.dream.record_enable = false) goes
         * first: then no app can record at all. Null when none can be read.
         */
        fun dreamAudioInfo(recordEnable: String, callType: String, setModePoc: String): String? {
            if (recordEnable.isEmpty() && callType.isEmpty() && setModePoc.isEmpty()) return null
            val parts = mutableListOf<String>()
            if (recordEnable == "false") parts += "recording blocked by device policy"
            else if (recordEnable.isNotEmpty()) parts += "recording allowed"
            parts += "call type ${callType.ifEmpty { "?" }}"
            parts += "PoC mode ${setModePoc.ifEmpty { "?" }}"
            return parts.joinToString(", ")
        }

        /** Radios whose firmware reports every hardware key as a broadcast (Hytera P60 and relatives). */
        val KEY_BROADCASTS = setOf(
            "com.meigsmart.meigkeyaccessibility.onkeyevent",
            "key.intent.action.onkeyevent",
            "dream.intent.action.KEY_SW",
        )
        /** Radios that send one broadcast per knob click. */
        val KNOB_NEXT_BROADCASTS = setOf("com.android.knob.add")
        val KNOB_PREV_BROADCASTS = setOf("com.android.knob.sub")
        /**
         * Hytera PoC radios whose audio driver knows the "poc_status"
         * parameter (HYT-P60, HYT-P50 family, PNC460, PNC560).
         */
        fun hasPocStatus(model: String?): Boolean {
            val m = model?.uppercase(Locale.ROOT) ?: return false
            return m.startsWith("HYT-P") || m.startsWith("PNC460") || m.startsWith("PNC560")
        }

        /**
         * The DSP command for an LED state on a Hytera DMR radio: colour,
         * on ms, off ms, number of cycles; null = off. Colour values seen on
         * DK7TD's PDC680 with the LED test page: 1 red, 2 green, 3 orange,
         * 4 to 7 dark. Steady = one cycle of 60 s (the longest time the
         * system passes on; seen lasting about a minute), refreshed.
         * Blinking = cycle 0, which repeats until the next command: Hytera's
         * call app (LedManager.turnOnCycleLed) and the system's vibrator
         * (repeating patterns) send 0 for that. The 120-cycle blink of 1.9.10
         * to 1.9.12 never showed (DK7TD). Flashes last at least
         * [DREAM_LED_MIN_ON_MS] (unverified that shorter ones show).
         */
        fun dreamLedCommand(state: String, on: Int, off: Int): IntArray? {
            val color = when (state) { "tx" -> 1; "rx" -> 2; "notice" -> 3; else -> return null }
            if (on <= 0 || off <= 0) return intArrayOf(color, DREAM_LED_STEADY_MS, 0, 1)
            val lit = maxOf(on, DREAM_LED_MIN_ON_MS)
            return intArrayOf(color, lit, maxOf(off - (lit - on), DREAM_LED_MIN_ON_MS), DREAM_LED_ENDLESS)
        }

        private const val BEEP_MS = 150
        private const val BEEP_PERIOD_MS = 400L

        private const val NOTIFICATION_DESCRIPTOR = "android.app.INotificationManager"
        // INotificationManager on the PDC680 (framework.jar Stub.Proxy).
        private const val TX_LED_NOTIFY = 3
        private const val TX_LED_TURN_OFF = 4
        private const val DREAM_LED_STEADY_MS = 60000
        private const val DREAM_LED_REFRESH_MS = 45000L
        private const val DREAM_LED_ENDLESS = 0
        private const val DREAM_LED_MIN_ON_MS = 100

        // LED modes of the vendor settings manager.
        private const val LED_POC_CALL_HOLD = 18
        private const val LED_POC_SEND = 19
        private const val LED_POC_RECEIVE = 20
    }
}
