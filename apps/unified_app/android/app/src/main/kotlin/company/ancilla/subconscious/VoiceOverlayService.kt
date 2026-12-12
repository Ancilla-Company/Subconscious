package company.ancilla.subconscious

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterTextureView
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * Shows the floating voice button over every app.
 *
 * A foreground service of type `microphone`, so the app may keep using the
 * microphone while another app is in front. It owns a small overlay window
 * drawn by a second, plugin-free Flutter engine (`voiceOverlayMain`, the
 * shared UI kit's hold-to-talk face). The service tracks the touch itself in
 * screen coordinates, grows the window while the button is held so the waves
 * have room (and shrinks it afterwards so it never blocks the app below), and
 * reports hold start / end / cancel to the app through [VoiceOverlayBridge].
 */
class VoiceOverlayService : Service() {
    private lateinit var windowManager: WindowManager
    private val handler = Handler(Looper.getMainLooper())

    private var engine: FlutterEngine? = null
    private var view: FlutterView? = null
    private var params: WindowManager.LayoutParams? = null
    private var channel: MethodChannel? = null

    private var held = false
    private var cancelling = false
    private var expanded = false
    private var centerX = 0f
    private var centerY = 0f

    private val density get() = resources.displayMetrics.density
    private val diameterPx get() = DIAMETER_DP * density
    private val compactPx get() = ((DIAMETER_DP + 2 * MARGIN_DP) * density).roundToInt()
    private val expandedPx get() = (DIAMETER_DP * WAVE_REACH * density).roundToInt()

    private val shrink = Runnable {
        if (!held && !VoiceOverlayBridge.recording) setExpanded(false)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_TURN_OFF) {
            // The app turns the setting off; stop now in case it is not running.
            VoiceOverlayBridge.sendToApp("turnedOff")
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            startInForeground()
        } catch (error: Exception) {
            VoiceOverlayBridge.toast("Couldn't show the voice button: ${error.message}")
            stopSelf()
            return START_NOT_STICKY
        }
        VoiceOverlayBridge.service = this
        if (view == null) {
            try {
                createOverlay()
            } catch (error: Exception) {
                VoiceOverlayBridge.toast("Couldn't show the voice button: ${error.message}")
                stopSelf()
            }
        } else {
            refresh()
        }
        // Without the app's engine there is nothing to record with, so the
        // system should not bring the button back on its own.
        return START_NOT_STICKY
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // Rotation or a new screen size: keep the button against its edge.
        handler.post { layout() }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        view?.let {
            it.detachFromFlutterEngine()
            try {
                windowManager.removeView(it)
            } catch (_: IllegalArgumentException) {
                // Already removed.
            }
        }
        view = null
        channel?.setMethodCallHandler(null)
        channel = null
        engine?.destroy()
        engine = null
        if (VoiceOverlayBridge.service === this) VoiceOverlayBridge.service = null
        if (held) VoiceOverlayBridge.sendToApp("holdCancel")
        VoiceOverlayBridge.sendToApp("overlayClosed")
        super.onDestroy()
    }

    /** The app changed the look or the recording state. */
    fun refresh() {
        layout()
        push()
        if (!held && !VoiceOverlayBridge.recording && expanded) {
            handler.removeCallbacks(shrink)
            handler.postDelayed(shrink, SHRINK_DELAY_MS)
        }
    }

    private fun startInForeground() {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                NOTIFICATION_CHANNEL,
                "Floating voice button",
                NotificationManager.IMPORTANCE_LOW,
            ).apply { description = "Shown while the floating voice button is on." },
        )
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val turnOff = PendingIntent.getService(
            this,
            1,
            Intent(this, VoiceOverlayService::class.java).setAction(ACTION_TURN_OFF),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = Notification.Builder(this, NOTIFICATION_CHANNEL)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("Floating voice button")
            .setContentText("Hold the button over any app to talk to Subconscious.")
            .setContentIntent(open)
            .setOngoing(true)
            .addAction(
                Notification.Action.Builder(
                    Icon.createWithResource(this, android.R.drawable.ic_menu_close_clear_cancel),
                    "Turn off",
                    turnOff,
                ).build(),
            )
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun createOverlay() {
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        // No plugins: the overlay only draws and talks over its own channel.
        val overlayEngine = FlutterEngine(this, null, false)
        val overlayChannel = MethodChannel(
            overlayEngine.dartExecutor.binaryMessenger,
            "subconscious/voice_overlay_view",
        )
        overlayChannel.setMethodCallHandler { call, result ->
            if (call.method == "ready") result.success(state()) else result.notImplemented()
        }
        overlayEngine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "voiceOverlayMain"),
        )
        overlayEngine.lifecycleChannel.appIsResumed()

        val surface = FlutterTextureView(this).apply { isOpaque = false }
        val overlayView = FlutterView(this, surface).apply {
            setBackgroundColor(Color.TRANSPARENT)
            attachToFlutterEngine(overlayEngine)
            setOnTouchListener { _, event ->
                onTouch(event)
                true
            }
        }
        val type = WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        val layoutParams = WindowManager.LayoutParams(
            compactPx,
            compactPx,
            type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply { gravity = Gravity.TOP or Gravity.START }
        engine = overlayEngine
        channel = overlayChannel
        view = overlayView
        params = layoutParams
        placeCenter()
        applySize()
        windowManager.addView(overlayView, layoutParams)
    }

    /** Where the button's centre sits: against the chosen edge, below the middle. */
    private fun placeCenter() {
        val metrics = resources.displayMetrics
        val inset = (EDGE_DP + DIAMETER_DP / 2) * density
        val left = VoiceOverlayBridge.look?.get("side") == "left"
        centerX = if (left) inset else metrics.widthPixels - inset
        centerY = metrics.heightPixels * VERTICAL_POSITION
    }

    private fun layout() {
        if (held) return // never move the button under the finger
        placeCenter()
        applySize()
        val current = view ?: return
        val layoutParams = params ?: return
        windowManager.updateViewLayout(current, layoutParams)
    }

    private fun applySize() {
        val layoutParams = params ?: return
        val size = if (expanded) expandedPx else compactPx
        layoutParams.width = size
        layoutParams.height = size
        layoutParams.x = (centerX - size / 2f).roundToInt()
        layoutParams.y = (centerY - size / 2f).roundToInt()
    }

    private fun setExpanded(value: Boolean) {
        if (expanded == value) return
        expanded = value
        applySize()
        val current = view ?: return
        val layoutParams = params ?: return
        windowManager.updateViewLayout(current, layoutParams)
    }

    private var touchCenterX = 0f
    private var touchCenterY = 0f

    private fun onTouch(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (held) return
                val current = view ?: return
                val location = IntArray(2)
                current.getLocationOnScreen(location)
                touchCenterX = location[0] + current.width / 2f
                touchCenterY = location[1] + current.height / 2f
                held = true
                cancelling = false
                handler.removeCallbacks(shrink)
                setExpanded(true)
                push()
                if (!VoiceOverlayBridge.sendToApp("holdStart")) {
                    VoiceOverlayBridge.toast("Open Subconscious first.")
                }
            }
            MotionEvent.ACTION_MOVE -> {
                if (!held) return
                val outside = hypot(event.rawX - touchCenterX, event.rawY - touchCenterY) > diameterPx
                if (outside != cancelling) {
                    cancelling = outside
                    push()
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (!held) return
                val cancelled = cancelling || event.actionMasked == MotionEvent.ACTION_CANCEL
                held = false
                cancelling = false
                push()
                VoiceOverlayBridge.sendToApp(if (cancelled) "holdCancel" else "holdEnd")
                handler.removeCallbacks(shrink)
                handler.postDelayed(shrink, SHRINK_DELAY_MS)
            }
        }
    }

    private fun state(): Map<String, Any?> = mapOf(
        "look" to VoiceOverlayBridge.look,
        "held" to held,
        "cancelling" to cancelling,
        "recording" to VoiceOverlayBridge.recording,
        "busy" to VoiceOverlayBridge.busy,
    )

    private fun push() {
        channel?.invokeMethod("state", state())
    }

    companion object {
        const val ACTION_TURN_OFF = "company.ancilla.subconscious.VOICE_OVERLAY_TURN_OFF"
        private const val NOTIFICATION_CHANNEL = "floating_voice_button"
        private const val NOTIFICATION_ID = 7301

        // Must match VoiceOverlayApp.diameter and AppHoldToTalkFace.
        private const val DIAMETER_DP = 60f
        private const val MARGIN_DP = 14f
        private const val WAVE_REACH = 3.5f
        private const val EDGE_DP = 16f
        private const val VERTICAL_POSITION = 0.62f

        // Long enough for the waves to fade out before the window shrinks.
        private const val SHRINK_DELAY_MS = 450L
    }
}
