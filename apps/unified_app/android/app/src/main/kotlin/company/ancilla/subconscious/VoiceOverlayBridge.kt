package company.ancilla.subconscious

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Connects the app's Flutter engine (channel `subconscious/voice_overlay`)
 * with [VoiceOverlayService], which shows the floating voice button over
 * other apps.
 *
 * The app decides when the button is shown and what it looks like, and does
 * the recording; the service draws the button and reports the touches.
 */
object VoiceOverlayBridge {
    private const val NOTIFICATION_REQUEST = 4711

    private var appContext: Context? = null
    private var mainChannel: MethodChannel? = null
    private var activity: WeakReference<Activity>? = null
    private var askedForNotifications = false

    /** The look last sent by the app (`side`, `seedColor`, `monochrome`, `dark`). */
    var look: Map<String, Any?>? = null
        private set
    var recording = false
        private set
    var busy = false
        private set

    /** The running service, while the button is shown. */
    var service: VoiceOverlayService? = null

    fun attachMainEngine(engine: FlutterEngine, context: Context) {
        appContext = context.applicationContext
        val channel = MethodChannel(
            engine.dartExecutor.binaryMessenger,
            "subconscious/voice_overlay",
        )
        channel.setMethodCallHandler(::handle)
        mainChannel = channel
    }

    fun attachActivity(value: Activity) {
        activity = WeakReference(value)
    }

    fun detachActivity(value: Activity) {
        if (activity?.get() === value) activity = null
    }

    /** Sends a touch event (or `turnedOff`, `overlayClosed`) to the app. */
    fun sendToApp(method: String): Boolean {
        val channel = mainChannel ?: return false
        channel.invokeMethod(method, null)
        return true
    }

    fun toast(message: String) {
        val context = appContext ?: return
        Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.error("unavailable", "The app is not ready.", null)
            return
        }
        when (call.method) {
            "canDrawOverlays" -> result.success(Settings.canDrawOverlays(context))
            "openOverlaySettings" -> {
                val intent = Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:${context.packageName}"),
                )
                val host = activity?.get()
                if (host != null) {
                    host.startActivity(intent)
                } else {
                    context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
                result.success(null)
            }
            "show" -> {
                @Suppress("UNCHECKED_CAST")
                look = call.arguments as? Map<String, Any?>
                if (!Settings.canDrawOverlays(context)) {
                    result.error("permission", "Display over other apps is not allowed.", null)
                    return
                }
                askForNotifications()
                val running = service
                if (running != null) {
                    running.refresh()
                    result.success(null)
                    return
                }
                try {
                    context.startForegroundService(Intent(context, VoiceOverlayService::class.java))
                    result.success(null)
                } catch (error: Exception) {
                    result.error("start", error.message ?: error.toString(), null)
                }
            }
            "hide" -> {
                look = null
                recording = false
                busy = false
                context.stopService(Intent(context, VoiceOverlayService::class.java))
                result.success(null)
            }
            "setState" -> {
                recording = call.argument<Boolean>("recording") == true
                busy = call.argument<Boolean>("busy") == true
                service?.refresh()
                result.success(null)
            }
            "notify" -> {
                toast(call.argument<String>("message") ?: "")
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Android 13+ hides a foreground service's notification (the way to turn
     * the button off from outside the app) unless notifications are allowed.
     * Asked once per run; the button works either way.
     */
    private fun askForNotifications() {
        if (askedForNotifications || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val host = activity?.get() ?: return
        askedForNotifications = true
        if (host.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            host.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_REQUEST,
            )
        }
    }
}
