package org.tetra.poc_ptt

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.database.ContentObserver
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.Parcel
import android.provider.Settings

/**
 * The third-party call interface of Hytera's "dream" radios (PDC680 and
 * relatives), as the radio's own call app (package `com.dream.call`) offers
 * it to PoC apps. The big PTT key belongs to that app; it hands the key to a
 * PoC app only while that app counts as a *running* third party and is
 * *registered*, and only when the radio's settings allow it (Radio app >
 * Settings > Basic settings: "Priority" on and "Third party first").
 *
 * What the call app does, read from its code (version 2.5.05 on DK7TD's PDC680):
 *  - addDreamCallSrvListener(listener, type, package) marks the caller as a
 *    running third party only for type [LISTENER_TYPE_THIRD_PARTY] (1). With
 *    any other type the listener is kept, but the key is never taken from the
 *    radio (1.9.10 and 1.9.11 sent 0, which is why the big PTT did nothing);
 *  - setRegisterStatus(true) makes the app the registered one; the call app
 *    then works out who owns the key (0 = the PoC app, 5 = the radio) and,
 *    for 0, takes the PTT from the radio's DSP for us. It reports that value
 *    as IPocCallSrvListener.onRssiChanged and in the system setting
 *    [KEY_OWNER_SETTING];
 *  - after a first "pong" broadcast it pings every 8 s and drops an app that
 *    misses one answer. setCallLibVersionInfo with a version above 0 stops
 *    that check, so this app sends no pong of its own and still answers pings;
 *  - the PTT then arrives as IPocCallSrvListener.onPtt and, at the same time,
 *    as the system setting [PTT_STATUS] (1 = down). Both feed
 *    [PocPttHub.setPressed], which drops the duplicate;
 *  - with the PTT it takes the top key (DSP key 93, the SOS key) and, unless
 *    the radio's "switch knobs in the same group" option is on, the channel
 *    keys (16 up / 17 down, the knob after a press) from the radio and reports
 *    them as onTopButton / onChannelButtonChanged (DrmCallManager
 *    .processButtonsForVoipBaseOnRssi, DspProxy unsolKeyStatus).
 * The call app keys every third party under the same empty name, so another
 * PoC app can unregister us: a check every [HEALTH_CHECK_MS] registers again.
 *
 * Binder transaction codes and parcel layouts are taken from the call app's
 * generated AIDL classes; nothing here is public API. Everything fails
 * quietly where the call app is missing.
 */
class HyteraCallApi(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var thread: HandlerThread? = null
    private var worker: Handler? = null
    private var bound = false
    private var manager: IBinder? = null
    private var pocApi: IBinder? = null
    private var callApi: IBinder? = null
    @Volatile private var registered = false
    private var pingReceiver: BroadcastReceiver? = null
    private var pttObserver: ContentObserver? = null
    private var ownerObserver: ContentObserver? = null
    private var rebindDelayMs = REBIND_FIRST_MS

    /** Short state for the settings screen and the microphone line. */
    @Volatile var status: String = "off"
        private set

    /**
     * Who the call app gives the big PTT to, as it last reported it:
     * [OWNER_APP] (0), [OWNER_RADIO] (5) or another value; -1 = not known yet.
     */
    @Volatile var keyOwner: Int = -1
        private set

    /** The big PTT is held down as far as the call app told us. */
    @Volatile private var hyteraDown = false

    /** The PoC listener the call app calls back (IPocCallSrvListener). */
    private val listener = object : Binder() {
        override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
            if (code == IBinder.INTERFACE_TRANSACTION) {
                reply?.writeString(LISTENER)
                return true
            }
            if (code !in 1..7) return super.onTransact(code, data, reply, flags)
            runCatching { data.enforceInterface(LISTENER) }
            when (code) {
                L_ON_RSSI -> onKeyOwner(data.readInt())
                L_ON_PTT -> onPtt(data.readInt() != 0, "Hytera PTT")
                L_ON_TOP_BUTTON -> onTopKey(data.readInt())
                L_ON_CHANNEL_BUTTON -> onChannelKey(data.readInt() != 0)
                L_ON_EXTRA_TOP_BUTTON -> PocPttHub.lastSeen = "Hytera extra top key ${data.readInt()} ${data.readInt()}"
            }
            reply?.writeNoException()
            return true
        }
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            manager = service
            rebindDelayMs = REBIND_FIRST_MS
            worker?.post { register() }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            lost("call app gone")
        }

        /** The call app's package was replaced or stopped for good: bind again later. */
        override fun onBindingDied(name: ComponentName?) {
            lost("call app gone")
            rebindLater()
        }

        override fun onNullBinding(name: ComponentName?) {
            lost("call app refused")
            rebindLater()
        }
    }

    private val healthCheck = object : Runnable {
        override fun run() {
            check()
            worker?.postDelayed(this, HEALTH_CHECK_MS)
        }
    }

    /** Connects to the radio's call app; does nothing if it is already connected. */
    fun start() {
        if (bound) return
        val t = HandlerThread("hytera-call-api").also { it.start() }
        thread = t
        worker = Handler(t.looper)
        if (!bind()) {
            status = "no Hytera call app"
            t.quitSafely()
            thread = null
            worker = null
            return
        }
        bound = true
        status = "connecting"
        listenForPing()
        observePttStatus()
        observeKeyOwner()
        worker?.postDelayed(healthCheck, HEALTH_CHECK_MS)
    }

    /** Unregisters and lets the call app have its key back. */
    fun stop() {
        if (!bound) return
        bound = false
        pingReceiver?.let { runCatching { context.unregisterReceiver(it) } }
        pingReceiver = null
        pttObserver?.let { runCatching { context.contentResolver.unregisterContentObserver(it) } }
        pttObserver = null
        ownerObserver?.let { runCatching { context.contentResolver.unregisterContentObserver(it) } }
        ownerObserver = null
        val w = worker
        val t = thread
        val poc = pocApi
        val call = callApi
        val wasInCall = inCall
        w?.removeCallbacksAndMessages(null)
        w?.post {
            if (call != null && wasInCall) runCatching { transact(call, CALL_API, A_SET_VOIP_STATE) { it.writeInt(0); it.writeInt(0) } }
            if (call != null) runCatching { transact(call, CALL_API, A_SET_REGISTER_STATUS) { it.writeInt(0) } }
            if (poc != null) runCatching { transact(poc, POC_API, P_REMOVE_LISTENER) { it.writeStrongBinder(listener) } }
            t?.quitSafely()
        }
        runCatching { context.unbindService(connection) }
        manager = null
        pocApi = null
        callApi = null
        registered = false
        inCall = false
        keyOwner = -1
        if (hyteraDown) {
            hyteraDown = false
            PocPttHub.releaseIfPressed("hytera")
        }
        thread = null
        worker = null
        status = "off"
    }

    @Volatile private var inCall = false

    /**
     * Tells the call app that this app's PoC call runs or ended
     * (IDrmCallSrvApi.setVoipState(inCall, highPriority), always with low
     * priority: high priority would also raise the radio's emergency state).
     * The call app then reports a wideband call to the radio part and sets
     * sys.drm.prop.current.call.type to "poc". Whether the PDC680's
     * microphone needs it is not known yet (see the microphone test page).
     * A state set before the call app is connected is sent once it is.
     */
    fun setInCall(on: Boolean) {
        if (on == inCall) return
        inCall = on
        val call = callApi ?: return
        worker?.post { runCatching { transact(call, CALL_API, A_SET_VOIP_STATE) { it.writeInt(if (on) 1 else 0); it.writeInt(0) } } }
    }

    private fun bind(): Boolean {
        val intent = Intent(ACTION_SERVICE).setPackage(CALL_PACKAGE)
        val ok = try {
            context.bindService(intent, connection, Context.BIND_AUTO_CREATE)
        } catch (e: Throwable) {
            false
        }
        if (!ok) runCatching { context.unbindService(connection) }
        return ok
    }

    private fun lost(why: String) {
        manager = null
        pocApi = null
        callApi = null
        registered = false
        keyOwner = -1
        status = why
        if (hyteraDown) {
            hyteraDown = false
            PocPttHub.releaseIfPressed("hytera")
        }
    }

    /** Binds again after 3 s, 6 s, ... up to a minute (as Hytera's own client library does). */
    private fun rebindLater() {
        val w = worker ?: return
        runCatching { context.unbindService(connection) }
        val delay = rebindDelayMs
        rebindDelayMs = (rebindDelayMs + REBIND_FIRST_MS).coerceAtMost(REBIND_MAX_MS)
        w.postDelayed({
            if (bound && manager == null && !bind()) rebindLater()
        }, delay)
    }

    /** Runs on the worker thread: fetches both APIs and registers this app. */
    private fun register() {
        val m = manager ?: return
        try {
            val poc = transact(m, MANAGER, M_GET_POC_CALL_API_EX) {}?.readStrongBinder()
            val call = transact(m, MANAGER, M_GET_DREAM_CALL_API) {}?.readStrongBinder()
            pocApi = poc
            callApi = call
            if (poc == null) {
                status = "call app has no PoC interface"
                return
            }
            val added = transact(poc, POC_API, P_ADD_DREAM_LISTENER) {
                it.writeStrongBinder(listener)
                it.writeInt(LISTENER_TYPE_THIRD_PARTY)
                it.writeString(context.packageName)
            }?.readInt() ?: 0
            if (added == 0) {
                registered = false
                status = "listener refused"
                return
            }
            // Stops the call app's ping check (version > 0): no app can drop us by a missed pong.
            runCatching {
                transact(poc, POC_API, P_SET_LIB_VERSION) {
                    it.writeInt(LIB_VERSION)
                    it.writeString(context.packageName)
                }
            }
            if (call != null) {
                transact(call, CALL_API, A_SET_REGISTER_STATUS) { it.writeInt(1) }
                if (inCall) transact(call, CALL_API, A_SET_VOIP_STATE) { it.writeInt(1); it.writeInt(0) }
            }
            registered = true
            readKeyOwnerSetting()
            status = describe(true, keyOwner)
            PocPttHub.lastSeen = "Hytera call app: $status"
        } catch (e: Throwable) {
            registered = false
            status = "register failed: ${e.javaClass.simpleName}"
        }
    }

    /**
     * Runs on the worker thread every [HEALTH_CHECK_MS]: registers again when
     * the call app forgot us (another PoC app unregistered, the call app
     * restarted, a ping went unanswered).
     */
    private fun check() {
        if (!bound || manager == null) return
        val call = callApi
        if (pocApi == null || call == null || !registered) {
            register()
            return
        }
        val still = try {
            (transact(call, CALL_API, A_GET_REGISTER_STATUS) {}?.readInt() ?: 1) != 0
        } catch (e: Throwable) {
            false
        }
        if (!still) register()
    }

    /** The call app's verdict on the big PTT: [OWNER_APP] or [OWNER_RADIO]. */
    private fun onKeyOwner(value: Int) {
        val wasApp = keyOwner == OWNER_APP
        keyOwner = value
        if (registered) status = describe(true, value)
        // The radio took the key back while we were sending with it: let go.
        if (wasApp && value != OWNER_APP && hyteraDown) onPtt(false, "Hytera key back to the radio")
    }

    private fun onPtt(down: Boolean, what: String) {
        hyteraDown = down
        PocPttHub.lastSeen = "$what ${if (down) "down" else "up"}"
        PocPttHub.setPressed(down, "hytera")
    }

    /**
     * The top key (the orange emergency key; Android key 305 on the PDC680).
     * While the call app hands the big PTT to us, it takes this key from the
     * radio too and reports it here instead (status as in Hytera's own client
     * library: 1 down, 2 held long, 0 / 3 released). It is the SOS key.
     */
    private fun onTopKey(state: Int) {
        PocPttHub.lastSeen = "Hytera top key $state"
        if (!PocPttHub.sosEnabled) return
        if (PocPttHub.sosLongPress) { if (state == TOP_KEY_LONG) PocPttHub.sosLong() }
        else PocPttHub.setSos(topKeyDown(state))
    }

    /**
     * The knob in channel mode (pressed once on the PDC680), one click:
     * the call app reports the radio's channel up / down keys here while it
     * hands the keys to us. Up = next talkgroup.
     *
     * The knob is pressed back to volume on the radio itself, and the radio
     * then sends the volume keys again. So the app's own knob mode (key 300)
     * goes to volume here, or those keys would keep changing talkgroups
     * (DK7TD on 1.9.16: "Umschaltung auf Lautstärkeregelung geht nicht").
     */
    private fun onChannelKey(up: Boolean) {
        PocPttHub.lastSeen = "Hytera channel knob ${if (up) "up" else "down"}"
        PocPttHub.knobVolume = knobVolumeAfterChannelStep(PocPttHub.knobVolume, PocPttHub.knobToggleKey)
        PocPttHub.knobStep(if (up) 1 else -1)
    }

    /**
     * One synchronous call: [build] writes the arguments after the interface
     * token. Returns the reply after its exception header, or null if the
     * remote side did not handle the code. The caller recycles nothing: the
     * reply is read right away and dropped.
     */
    private fun transact(target: IBinder, descriptor: String, code: Int, build: (Parcel) -> Unit): Parcel? {
        val data = Parcel.obtain()
        val reply = Parcel.obtain()
        try {
            data.writeInterfaceToken(descriptor)
            build(data)
            if (!target.transact(code, data, reply, 0)) return null
            reply.readException()
            return reply
        } finally {
            data.recycle()
        }
    }

    /** A ping check started by anyone else's pong still wants an answer from every PoC app. */
    private fun listenForPing() {
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                runCatching { c.sendBroadcast(Intent(ACTION_PONG).addFlags(FLAG_INCLUDE_BACKGROUND)) }
            }
        }
        val filter = IntentFilter(ACTION_PING)
        try {
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(r, filter, Context.RECEIVER_EXPORTED)
            else context.registerReceiver(r, filter)
            pingReceiver = r
        } catch (e: Throwable) {
            pingReceiver = null
        }
    }

    /** Second path for the PTT: the call app also writes the key into a system setting. */
    private fun observePttStatus() {
        val o = object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) {
                val v = try {
                    Settings.System.getInt(context.contentResolver, PTT_STATUS, -1)
                } catch (e: Throwable) {
                    return
                }
                onPtt(pttStatusDown(v), "Hytera ptt_status $v:")
            }
        }
        try {
            context.contentResolver.registerContentObserver(Settings.System.getUriFor(PTT_STATUS), false, o)
            pttObserver = o
        } catch (e: Throwable) {
            pttObserver = null
        }
    }

    /** Second path for the key owner: the call app writes it into a system setting as well. */
    private fun observeKeyOwner() {
        val o = object : ContentObserver(main) {
            override fun onChange(selfChange: Boolean) {
                readKeyOwnerSetting()
            }
        }
        try {
            context.contentResolver.registerContentObserver(Settings.System.getUriFor(KEY_OWNER_SETTING), false, o)
            ownerObserver = o
        } catch (e: Throwable) {
            ownerObserver = null
        }
    }

    private fun readKeyOwnerSetting() {
        val v = try {
            Settings.System.getInt(context.contentResolver, KEY_OWNER_SETTING, -1)
        } catch (e: Throwable) {
            -1
        }
        if (v >= 0) onKeyOwner(v)
    }

    companion object {
        const val CALL_PACKAGE = "com.dream.call"
        const val ACTION_SERVICE = "com.dream.service.3RD_PARTY_CALL_MANAGER_SERVICE"
        const val ACTION_PING = "android.intent.action.THIRD_PARTY_PING"
        const val ACTION_PONG = "android.intent.action.THIRD_PARTY_PONG"
        /** Intent.FLAG_RECEIVER_INCLUDE_BACKGROUND (hidden), as the call app sends its ping. */
        const val FLAG_INCLUDE_BACKGROUND = 0x01000000
        const val PTT_STATUS = "ptt_status"
        /** Where the call app writes who owns the big PTT (its own spelling). */
        const val KEY_OWNER_SETTING = "DRM_CALL_SEVICE_onNBRssiChange"

        const val MANAGER = "com.dream.call.service.IDrmCallManagerService"
        const val POC_API = "com.dream.callapi.IPocCallSrvApiEx"
        const val CALL_API = "com.dream.callapi.IDrmCallSrvApi"
        const val LISTENER = "com.dream.callapi.IPocCallSrvListener"

        // IDrmCallManagerService
        const val M_GET_DREAM_CALL_API = 3
        const val M_GET_POC_CALL_API_EX = 6
        // IPocCallSrvApiEx: addDreamCallSrvListener(listener, type, package) -> bool,
        // removeDreamCallSrvListener(listener), setCallLibVersionInfo(version, name)
        const val P_ADD_DREAM_LISTENER = 4
        const val P_REMOVE_LISTENER = 5
        const val P_SET_LIB_VERSION = 6
        /** Listener type that marks the caller as a running third-party app. */
        const val LISTENER_TYPE_THIRD_PARTY = 1
        /** Any version above 0 stops the call app's ping check. */
        const val LIB_VERSION = 1
        // IDrmCallSrvApi: setVoipState(inCall, highPriority), setRegisterStatus(registered), getRegisterStatus()
        const val A_SET_VOIP_STATE = 44
        const val A_SET_REGISTER_STATUS = 49
        const val A_GET_REGISTER_STATUS = 50
        // IPocCallSrvListener
        const val L_ON_RSSI = 1
        const val L_ON_PTT = 4
        const val L_ON_TOP_BUTTON = 5
        const val L_ON_CHANNEL_BUTTON = 6
        const val L_ON_EXTRA_TOP_BUTTON = 7

        /** Key owner values the call app reports. */
        const val OWNER_APP = 0
        const val OWNER_RADIO = 5

        const val HEALTH_CHECK_MS = 30_000L
        const val REBIND_FIRST_MS = 3_000L
        const val REBIND_MAX_MS = 60_000L

        /** The value of [PTT_STATUS]: 1 while the key is down; 0 and -1 (reset) are up. */
        fun pttStatusDown(value: Int): Boolean = value == 1

        /** Top key status: 1 pressed, 2 still held after a long press; 0, 3 and others = released. */
        fun topKeyDown(state: Int): Boolean = state == 1 || state == 2
        /** Top key status for the radio's own long press (PDC680: comes only on release). */
        const val TOP_KEY_LONG = 2

        /**
         * The app's knob mode after a click of the radio's own channel mode:
         * volume where the knob can switch at all ([toggleKey] set), so that
         * pressing the knob back to volume on the radio gives volume.
         */
        fun knobVolumeAfterChannelStep(volume: Boolean, toggleKey: Int): Boolean = toggleKey != 0 || volume

        /** Status line once registered: who gets the big PTT. The Dart side translates the wording. */
        fun describe(registered: Boolean, owner: Int): String = when {
            !registered -> "not registered"
            owner == OWNER_APP -> "registered, big PTT: app"
            owner < 0 -> "registered, big PTT: unknown"
            else -> "registered, big PTT: radio"
        }
    }
}
