package company.ancilla.subconscious

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import company.ancilla.subconscious.automation.AutomationError
import company.ancilla.subconscious.automation.ControlSession
import company.ancilla.subconscious.automation.ToolException
import company.ancilla.subconscious.automation.ToolResult
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/**
 * Connects the app's Flutter engine (channel `subconscious/automation`) with the accessibility
 * service. The Dart side registers the `android` tool group with the engine, asks the user for
 * consent in a dialog built from the shared UI kit, and forwards every tool call here.
 *
 * Calls from Dart: `status`, `openSettings`, `execute`, `startSession`, `pauseSession`,
 * `resumeSession`, `stopSession`, `requestAttention`, `clearAttention`.
 * Calls to Dart: `serviceChanged`, `sessionChanged`.
 */
object AutomationBridge {
    private const val CHANNEL = "subconscious/automation"
    private const val ATTENTION_CHANNEL = "agent_requests"
    private const val ATTENTION_ID = 7302

    private val main = Handler(Looper.getMainLooper())

    /** Tools run one at a time, off the main thread, because they wait for gestures and captures. */
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "subconscious-automation").apply { isDaemon = true }
    }

    private var appContext: Context? = null
    private var channel: MethodChannel? = null
    private var activity: WeakReference<Activity>? = null

    fun attachMainEngine(engine: FlutterEngine, context: Context) {
        appContext = context.applicationContext
        val methodChannel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel.setMethodCallHandler(::handle)
        channel = methodChannel
    }

    fun attachActivity(value: Activity) {
        activity = WeakReference(value)
    }

    fun detachActivity(value: Activity) {
        if (activity?.get() === value) activity = null
    }

    /** Tells Dart the service was connected or disconnected. */
    fun sendServiceChanged() {
        val context = appContext ?: AutomationHost.service?.applicationContext
        main.post { channel?.invokeMethod("serviceChanged", statusMap(context)) }
    }

    fun sendSession(snapshot: ControlSession.Snapshot) {
        main.post { channel?.invokeMethod("sessionChanged", snapshot.toMap()) }
    }

    private fun statusMap(context: Context?): Map<String, Any?> = linkedMapOf(
        "supported" to true,
        "sdk_int" to Build.VERSION.SDK_INT,
        "enabled" to (context != null && AutomationHost.isEnabledInSettings(context)),
        "connected" to AutomationHost.isConnected(),
        "session" to AutomationHost.session.snapshot().toMap(),
    )

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext
        if (context == null) {
            result.error("unavailable", "The app is not ready.", null)
            return
        }
        when (call.method) {
            "status" -> result.success(statusMap(context))
            "openSettings" -> {
                val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                val host = activity?.get()
                if (host != null) {
                    host.startActivity(intent)
                } else {
                    context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
                result.success(null)
            }
            "execute" -> {
                val tool = call.argument<String>("tool").orEmpty()

                @Suppress("UNCHECKED_CAST")
                val args = (call.argument<Map<String, Any?>>("args") ?: emptyMap<String, Any?>())
                worker.execute {
                    val outcome: Map<String, Any?> = try {
                        AutomationTools.execute(tool, args)
                    } catch (error: Throwable) {
                        ToolResult.failure(AutomationError.INTERNAL_ERROR, error.message ?: error.javaClass.simpleName)
                    }
                    main.post { result.success(outcome) }
                }
            }
            "startSession" -> {
                val reason = call.argument<String>("reason").orEmpty()
                val minutes = call.argument<Number>("minutes")?.toInt() ?: ControlSession.DEFAULT_MINUTES
                val maxActions = call.argument<Number>("max_actions")?.toInt() ?: ControlSession.DEFAULT_ACTIONS
                try {
                    val snapshot = AutomationHost.startSession(reason, minutes, maxActions)
                    result.success(ToolResult.ok("session" to snapshot.toMap()))
                } catch (error: ToolException) {
                    result.success(ToolResult.failure(error))
                }
            }
            "pauseSession" -> {
                AutomationHost.pause()
                result.success(null)
            }
            "resumeSession" -> {
                AutomationHost.resume()
                result.success(null)
            }
            "stopSession" -> {
                AutomationHost.stop()
                result.success(null)
            }
            "requestAttention" -> {
                bringToFront(context)
                result.success(null)
            }
            "clearAttention" -> {
                context.getSystemService(NotificationManager::class.java).cancel(ATTENTION_ID)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * The consent dialog is part of the app, so the app has to be in front. Android may refuse to
     * start an activity from the background, so a notification that opens the app is posted too.
     */
    private fun bringToFront(context: Context) {
        val open = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
        try {
            (AutomationHost.service ?: context).startActivity(open)
        } catch (_: Exception) {
            // Blocked from the background: the notification below is the way in.
        }
        // Notification channels exist from API 26; the app supports API 24 and up.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(
            NotificationChannel(
                ATTENTION_CHANNEL,
                context.getString(R.string.automation_consent_channel),
                NotificationManager.IMPORTANCE_HIGH,
            ),
        )
        val tap = PendingIntent.getActivity(
            context,
            2,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        manager.notify(
            ATTENTION_ID,
            Notification.Builder(context, ATTENTION_CHANNEL)
                .setSmallIcon(android.R.drawable.ic_dialog_alert)
                .setContentTitle(context.getString(R.string.automation_consent_title))
                .setContentText(context.getString(R.string.automation_consent_text))
                .setContentIntent(tap)
                .setAutoCancel(true)
                .setTimeoutAfter(60_000)
                .build(),
        )
    }
}
