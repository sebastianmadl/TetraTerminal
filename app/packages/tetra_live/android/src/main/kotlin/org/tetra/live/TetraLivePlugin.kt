package org.tetra.live

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Channel "tetra/live" (as on iOS): the app sends the radio status, this
 * shows it in an ongoing notification (an Android 16 Live Update where
 * available) with a tap-to-talk button, and in the home screen widget.
 * Button taps come back to the app as "togglePtt".
 */
class TetraLivePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        val ch = MethodChannel(binding.binaryMessenger, "tetra/live")
        ch.setMethodCallHandler(this)
        channel = ch
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "update" -> {
                val status = LiveStatus.fromMap(call.arguments as? Map<*, *> ?: emptyMap<String, Any>())
                LiveStatus.save(context, status)
                StatusWidgetProvider.refresh(context)
                if (status.live) LiveService.show(context) else LiveService.stop(context)
                result.success(null)
            }
            "end" -> {
                LiveService.stop(context)
                result.success(null)
            }
            // The connection is lost and the app wants it back: keep the CPU
            // awake so the reconnect attempts run with the screen locked too.
            // Held only while offline, and for ten minutes at most; after
            // that the attempts go on whenever the device is awake.
            "reconnectWake" -> {
                reconnectWake(context, call.arguments == true)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        private const val TAG = "TetraLive"
        private val main = Handler(Looper.getMainLooper())
        @Volatile var channel: MethodChannel? = null

        /** A PTT button was tapped: tell the app, or open it if it is not running. */
        fun togglePtt(ctx: Context) {
            main.post {
                val ch = channel
                if (ch != null) {
                    ch.invokeMethod("togglePtt", null)
                } else {
                    Log.i(TAG, "app not running, opening it")
                    ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)?.let {
                        it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        try { ctx.startActivity(it) } catch (_: Exception) {}
                    }
                }
            }
        }

        val promotedSupported: Boolean get() = Build.VERSION.SDK_INT >= 36

        private const val RECONNECT_WAKE_MS = 10 * 60 * 1000L
        private var wakeLock: PowerManager.WakeLock? = null

        @Synchronized
        fun reconnectWake(ctx: Context, on: Boolean) {
            try {
                wakeLock?.let { if (it.isHeld) it.release() }
                wakeLock = null
                if (!on) return
                val pm = ctx.getSystemService(Context.POWER_SERVICE) as PowerManager
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tetra:reconnect").apply {
                    setReferenceCounted(false)
                    acquire(RECONNECT_WAKE_MS)
                }
            } catch (e: Exception) {
                Log.w(TAG, "reconnect wake lock: $e")
            }
        }
    }
}
