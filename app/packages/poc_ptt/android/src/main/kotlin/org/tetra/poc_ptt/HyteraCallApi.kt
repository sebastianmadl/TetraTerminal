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
 * registered PoC app only, and only when the radio's settings say so
 * (Radio app > Settings > Basic settings > Priority: on, "Third party first").
 *
 * What the call app expects, read from its code:
 *  - bind its service by action [ACTION_SERVICE] (an IDrmCallManagerService);
 *  - fetch the PoC API with getPocCallApiEx and register a listener with
 *    addDreamCallSrvListener (marks the app as a running third party);
 *  - tell it the PoC app is registered (IDrmCallSrvApi.setRegisterStatus),
 *    so this app becomes the one that gets the key;
 *  - answer its ping broadcast with a pong, or it drops the app again.
 * The PTT then arrives as IPocCallSrvListener.onPtt and, at the same time, as
 * the system setting [PTT_STATUS] (1 = down). Both feed [PocPttHub.setPressed],
 * which drops the duplicate.
 *
 * Binder transaction codes and parcel layouts are taken from the call app's
 * generated AIDL classes (version 2.5.05 on DK7TD's PDC680); nothing here is
 * public API. Everything fails quietly where the call app is missing.
 */
class HyteraCallApi(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var thread: HandlerThread? = null
    private var worker: Handler? = null
    private var bound = false
    private var manager: IBinder? = null
    private var pocApi: IBinder? = null
    private var callApi: IBinder? = null
    private var registered = false
    private var pingReceiver: BroadcastReceiver? = null
    private var pttObserver: ContentObserver? = null

    /** Short state for the settings screen ("Last key seen"). */
    @Volatile var status: String = "off"
        private set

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
                L_ON_PTT -> {
                    val down = data.readInt() != 0
                    PocPttHub.lastSeen = "Hytera PTT ${if (down) "down" else "up"}"
                    PocPttHub.setPressed(down, "hytera")
                }
                L_ON_TOP_BUTTON -> PocPttHub.lastSeen = "Hytera top key ${data.readInt()}"
                L_ON_CHANNEL_BUTTON -> PocPttHub.lastSeen = "Hytera channel key ${data.readInt()}"
                L_ON_EXTRA_TOP_BUTTON -> PocPttHub.lastSeen = "Hytera extra top key ${data.readInt()} ${data.readInt()}"
            }
            reply?.writeNoException()
            return true
        }
    }

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            manager = service
            worker?.post { register() }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            manager = null
            pocApi = null
            callApi = null
            registered = false
            status = "call app gone"
            PocPttHub.releaseIfPressed("hytera")
        }
    }

    /** Connects to the radio's call app; does nothing if it is already connected. */
    fun start() {
        if (bound) return
        val t = HandlerThread("hytera-call-api").also { it.start() }
        thread = t
        worker = Handler(t.looper)
        val intent = Intent(ACTION_SERVICE).setPackage(CALL_PACKAGE)
        bound = try {
            context.bindService(intent, connection, Context.BIND_AUTO_CREATE)
        } catch (e: Throwable) {
            false
        }
        if (!bound) {
            status = "no Hytera call app"
            runCatching { context.unbindService(connection) }
            t.quitSafely()
            thread = null
            worker = null
            return
        }
        status = "connecting"
        listenForPing()
        observePttStatus()
    }

    /** Unregisters and lets the call app have its key back. */
    fun stop() {
        if (!bound) return
        bound = false
        pingReceiver?.let { runCatching { context.unregisterReceiver(it) } }
        pingReceiver = null
        pttObserver?.let { runCatching { context.contentResolver.unregisterContentObserver(it) } }
        pttObserver = null
        val w = worker
        val t = thread
        val poc = pocApi
        val call = callApi
        val wasInCall = inCall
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
        thread = null
        worker = null
        status = "off"
    }

    private var inCall = false

    /**
     * Tells the call app that this app's PoC call runs or ended
     * (IDrmCallSrvApi.setVoipState(inCall, highPriority)). The call app then
     * reports a wideband call to the radio part (sendWBCallStatus) and sets
     * sys.drm.prop.current.call.type to "poc", which the PDC680's audio
     * service reads when it picks the audio path; without it the
     * microphone may stay with the DMR side (DK7TD: no audio out). Unverified.
     */
    fun setInCall(on: Boolean) {
        if (on == inCall) return
        inCall = on
        val call = callApi ?: return
        worker?.post { runCatching { transact(call, CALL_API, A_SET_VOIP_STATE) { it.writeInt(if (on) 1 else 0); it.writeInt(0) } } }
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
            transact(poc, POC_API, P_ADD_DREAM_LISTENER) {
                it.writeStrongBinder(listener)
                it.writeInt(0)
                it.writeString(context.packageName)
            }
            if (call != null) transact(call, CALL_API, A_SET_REGISTER_STATUS) { it.writeInt(1) }
            registered = true
            status = "registered"
            PocPttHub.lastSeen = "Hytera call app: registered"
        } catch (e: Throwable) {
            status = "register failed: ${e.javaClass.simpleName}"
        }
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

    /** The call app pings now and then; without an answer it drops the app. */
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
                PocPttHub.lastSeen = "Hytera ptt_status $v"
                PocPttHub.setPressed(pttStatusDown(v), "hytera")
            }
        }
        try {
            context.contentResolver.registerContentObserver(Settings.System.getUriFor(PTT_STATUS), false, o)
            pttObserver = o
        } catch (e: Throwable) {
            pttObserver = null
        }
    }

    companion object {
        const val CALL_PACKAGE = "com.dream.call"
        const val ACTION_SERVICE = "com.dream.service.3RD_PARTY_CALL_MANAGER_SERVICE"
        const val ACTION_PING = "android.intent.action.THIRD_PARTY_PING"
        const val ACTION_PONG = "android.intent.action.THIRD_PARTY_PONG"
        /** Intent.FLAG_RECEIVER_INCLUDE_BACKGROUND (hidden), as the call app sends its ping. */
        const val FLAG_INCLUDE_BACKGROUND = 0x01000000
        const val PTT_STATUS = "ptt_status"

        const val MANAGER = "com.dream.call.service.IDrmCallManagerService"
        const val POC_API = "com.dream.callapi.IPocCallSrvApiEx"
        const val CALL_API = "com.dream.callapi.IDrmCallSrvApi"
        const val LISTENER = "com.dream.callapi.IPocCallSrvListener"

        // IDrmCallManagerService
        const val M_GET_DREAM_CALL_API = 3
        const val M_GET_POC_CALL_API_EX = 6
        // IPocCallSrvApiEx
        const val P_ADD_DREAM_LISTENER = 4
        const val P_REMOVE_LISTENER = 5
        // IDrmCallSrvApi: setVoipState(inCall, highPriority), setRegisterStatus(registered)
        const val A_SET_VOIP_STATE = 44
        const val A_SET_REGISTER_STATUS = 49
        // IPocCallSrvListener
        const val L_ON_PTT = 4
        const val L_ON_TOP_BUTTON = 5
        const val L_ON_CHANNEL_BUTTON = 6
        const val L_ON_EXTRA_TOP_BUTTON = 7

        /** The value of [PTT_STATUS]: 1 while the key is down; 0 and -1 (reset) are up. */
        fun pttStatusDown(value: Int): Boolean = value == 1
    }
}
