package org.tetra.poc_ptt

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent

/**
 * Shared state between the plugin (Flutter side) and the accessibility
 * service (system side): which key is the PTT, whether we are learning a key,
 * and where press/release events go. Everything runs on the main thread.
 */
object PocPttHub {
    private val main = Handler(Looper.getMainLooper())

    /** Android key code of the PTT key; 0 = no key configured. */
    @Volatile var keyCode: Int = 0
    /** Key codes a rotary knob sends per detent (next / previous talkgroup); 0 = none. */
    @Volatile var knobNextKey: Int = 0
    @Volatile var knobPrevKey: Int = 0
    /**
     * Android key code of the SOS (emergency) key; 0 = the firmware's own code
     * on radios that report their keys as broadcasts ([FIRMWARE_SOS_KEYS]).
     */
    @Volatile var sosKey: Int = 0
    /**
     * Key that switches the knob between talkgroups and volume (0 = none).
     * While [knobVolume] is on, the knob keys pass through to Android, which
     * sets the volume with them (PDC680: the knob sends the volume keys).
     */
    @Volatile var knobToggleKey: Int = 0
    @Volatile var knobVolume: Boolean = false
    /** The mode the knob starts in (and returns to when the setting changes). */
    @Volatile var knobStartVolume: Boolean = false
    /** Whether the SOS key is used at all. */
    @Volatile var sosEnabled: Boolean = true
    /**
     * The SOS key switches on the radio's own long press instead of press
     * and release. The PDC680 holds its SOS key back until it is let go and
     * then reports it all at once, press, long press and release within
     * 40 ms (DK7TD's log, 2026-12-10), so the app cannot time a hold.
     */
    @Volatile var sosLongPress: Boolean = false
    /** True while the settings screen waits for "press your PTT key now". */
    @Volatile var learning: Boolean = false
    @Volatile var enabled: Boolean = false

    /** Sends one event map to Dart (set by the plugin while it listens). */
    var emit: ((Map<String, Any?>) -> Unit)? = null
    /** Called on every press, before it is emitted (wake & focus). */
    var onPress: (() -> Unit)? = null

    private var pressed = false

    /** Returns true if the key event was ours and must not reach other apps. */
    fun handleKey(event: KeyEvent): Boolean {
        val longPress = (event.flags and KeyEvent.FLAG_LONG_PRESS) != 0
        if (event.repeatCount == 0 || longPress) {
            val what = when { longPress -> "long"; event.action == KeyEvent.ACTION_DOWN -> "down"; else -> "up" }
            lastSeen = "key ${event.keyCode} $what"
        }
        return handleKeyCode(event.keyCode, event.action == KeyEvent.ACTION_DOWN, event.repeatCount > 0, event.action == KeyEvent.ACTION_UP)
    }

    /**
     * One key transition, from a [KeyEvent] or from a radio's key broadcast
     * (see [PocPttPlugin.KEY_BROADCASTS]). Returns true if the key was ours.
     */
    fun handleKeyCode(code: Int, down: Boolean, repeat: Boolean = false, up: Boolean = !down): Boolean {
        if (learning) {
            if (down && !repeat && isLearnable(code)) {
                learning = false
                send(mapOf("type" to "learned", "keyCode" to code))
                return true
            }
            return false
        }
        if (!enabled || code == 0) return false
        if (knobToggleKey != 0 && code == knobToggleKey) {
            if (down && !repeat) {
                knobVolume = !knobVolume
                send(mapOf("type" to "knobMode", "volume" to knobVolume))
            }
            return true
        }
        if (knobVolume && (code == knobNextKey || code == knobPrevKey)) return false
        if (code == knobNextKey || code == knobPrevKey) {
            if (down) send(mapOf("type" to "knob", "step" to if (code == knobNextKey) 1 else -1))
            return true
        }
        if (sosEnabled && sosKey != 0 && code == sosKey) {
            // The PDC680 system turns the radio's long press into a repeat
            // (EVENT_TK_LONGPRESS, after the release).
            if (sosLongPress) { if (down && repeat) sosLong() }
            else if (down && !repeat) setSos(true) else if (up) setSos(false)
            return true
        }
        if (code != keyCode) return false
        if (down && !repeat) setPressed(true, "key") else if (up) setPressed(false, "key")
        return true
    }

    /**
     * A key reported by the radio's firmware as a broadcast. Until the user
     * has taught other keys, the firmware's own codes for the PTT key and the
     * channel knob work as they are, so such a radio needs no setup.
     */
    fun handleBroadcastKey(code: Int, down: Boolean) {
        if (!learning && enabled) {
            if (keyCode == 0 && code == FIRMWARE_PTT_KEY) {
                setPressed(down, "key")
                return
            }
            if (sosEnabled && sosKey == 0 && code in FIRMWARE_SOS_KEYS) {
                setSos(down)
                return
            }
            if (knobNextKey == 0 && knobPrevKey == 0 && (code in KNOB_NEXT_CODES || code in KNOB_PREV_CODES)) {
                if (down) knobStep(if (code in KNOB_NEXT_CODES) 1 else -1)
                return
            }
        }
        handleKeyCode(code, down)
    }

    /** One click of a channel knob: +1 next talkgroup, -1 previous. */
    fun knobStep(step: Int) {
        if (!enabled || learning) return
        send(mapOf("type" to "knob", "step" to step))
    }

    private const val KEY_LOG_SIZE = 4
    private val keyLog = KeyLog(KEY_LOG_SIZE) { SystemClock.uptimeMillis() }

    /**
     * The last hardware keys or key reports seen, newest first, for the
     * settings screen. Setting it adds an entry.
     */
    var lastSeen: String?
        get() = keyLog.text()
        set(value) { if (value != null) keyLog.add(value) }

    // Codes of Hytera PoC firmware: PTT key, channel up / down (two generations).
    private const val FIRMWARE_PTT_KEY = 142
    val KNOB_NEXT_CODES = setOf(166, 292)
    val KNOB_PREV_CODES = setOf(167, 293)
    // The orange top button (132; 285 on the PDC550), which the firmware's own
    // PoC app uses as its SOS key.
    val FIRMWARE_SOS_KEYS = setOf(132, 285)

    private var sosPressed = false
    private const val SOS_LONG_ONCE_MS = 1000L
    private val sosLongOnce = OncePer(SOS_LONG_ONCE_MS) { SystemClock.uptimeMillis() }

    /** The radio reported a long press of its SOS key ([sosLongPress]): SOS on or off. */
    fun sosLong() {
        if (!enabled || learning || !sosEnabled) return
        if (sosLongOnce.take()) send(mapOf("type" to "sosLong"))
    }

    /**
     * SOS key down / up. Only the transitions are reported: how long the key
     * has to be held is decided on the Dart side.
     */
    fun setSos(down: Boolean) {
        main.post {
            if (down == sosPressed) return@post
            sosPressed = down
            emit?.invoke(mapOf("type" to "sos", "pressed" to down))
        }
    }

    /** Press/release from any source; repeated presses are dropped. */
    fun setPressed(down: Boolean, source: String) {
        main.post {
            if (down == pressed) return@post
            pressed = down
            if (down) onPress?.invoke()
            emit?.invoke(mapOf("type" to "ptt", "pressed" to down, "source" to source))
        }
    }

    /** A source went away mid-press: let go so we never stay keyed. */
    fun releaseIfPressed(source: String) {
        setPressed(false, source)
        setSos(false)
    }

    private fun send(m: Map<String, Any?>) = main.post { emit?.invoke(m) }

    // Keys that would make the phone unusable if taken over.
    private fun isLearnable(code: Int) = code != KeyEvent.KEYCODE_BACK && code != KeyEvent.KEYCODE_HOME &&
        code != KeyEvent.KEYCODE_POWER && code != KeyEvent.KEYCODE_APP_SWITCH && code != KeyEvent.KEYCODE_UNKNOWN
}
