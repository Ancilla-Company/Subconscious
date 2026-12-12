package company.ancilla.subconscious

import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.accessibilityservice.AccessibilityServiceInfo
import company.ancilla.subconscious.automation.AutomationError
import company.ancilla.subconscious.automation.ChangeSignal
import company.ancilla.subconscious.automation.ControlSession
import company.ancilla.subconscious.automation.ToolException

/**
 * The one place that ties the pieces together: the connected accessibility service, the control
 * session, the island that shows it, and the Flutter bridge that hears about changes.
 */
object AutomationHost {
    val session = ControlSession()
    val signal = ChangeSignal()

    private val main = Handler(Looper.getMainLooper())

    @Volatile
    var service: SubconsciousAccessibilityService? = null
        private set

    @Volatile
    var island: ControlIsland? = null
        private set

    /** The package of the window that last changed state (the foreground app, mostly). */
    @Volatile
    var lastWindowPackage: String? = null
        private set

    @Volatile
    private var activity = AgentActivity.IDLE

    @Volatile
    private var actionText = ""

    private var expiryTask: Runnable? = null

    init {
        session.listener = ::onSessionChanged
    }

    fun isConnected(): Boolean = service != null

    // --- service lifecycle ---------------------------------------------------------------------

    fun attach(connected: SubconsciousAccessibilityService) {
        service = connected
        island?.hide()
        island = ControlIsland(
            connected,
            onPause = { pause() },
            onResume = { resume() },
            onStop = { stop() },
        )
        // The Flutter side that talks to the engine lives in the app's engine; make sure it runs
        // even when the activity was closed (it keeps running behind the voice button the same way).
        try {
            MainActivity.obtainMainEngine(connected.applicationContext)
        } catch (_: Exception) {
            // The app can still be opened by hand; the service stays connected.
        }
        AutomationBridge.sendServiceChanged()
        // A session left over from before the service reconnected has nothing to act with.
        if (session.snapshot().isLive) onSessionChanged(session.snapshot())
    }

    fun detach(disconnected: SubconsciousAccessibilityService) {
        if (service !== disconnected) return
        service = null
        session.stop(ControlSession.EndReason.SERVICE_DISABLED)
        island?.hide()
        island = null
        cancelExpiry()
        AutomationBridge.sendServiceChanged()
    }

    fun onEvent(event: AccessibilityEvent) {
        when (event.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                event.packageName?.toString()?.let { lastWindowPackage = it }
                signal.bump()
            }
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED,
            AccessibilityEvent.TYPE_WINDOWS_CHANGED -> signal.bump()
        }
    }

    /** Whether the user switched the service on in system settings (it may not be connected yet). */
    fun isEnabledInSettings(context: Context): Boolean {
        val manager = context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager ?: return false
        val mine = ComponentName(context, SubconsciousAccessibilityService::class.java)
        return manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).any {
            val info = it.resolveInfo?.serviceInfo ?: return@any false
            info.packageName == mine.packageName && info.name == mine.className
        }
    }

    // --- control session -----------------------------------------------------------------------

    /** Starts a session the user granted in the consent dialog. */
    fun startSession(reason: String, minutes: Int, maxActions: Int): ControlSession.Snapshot {
        if (service == null) {
            throw ToolException(AutomationError.ACCESSIBILITY_DISABLED, "The accessibility service is not running.")
        }
        activity = AgentActivity.IDLE
        actionText = ""
        return session.start(reason, minutes, maxActions)
    }

    fun pause() {
        session.pause()
    }

    fun resume() {
        session.resume()
    }

    fun stop() {
        session.stop()
    }

    /** What the island says while the agent works. Safe from any thread. */
    fun setActivity(value: AgentActivity, text: String? = null) {
        activity = value
        if (text != null) actionText = text
        val snapshot = session.snapshot()
        if (snapshot.isLive) island?.update(snapshot, activity, actionText)
    }

    private fun onSessionChanged(snapshot: ControlSession.Snapshot) {
        scheduleExpiry(snapshot)
        if (snapshot.isLive) {
            island?.update(snapshot, activity, actionText)
        } else {
            island?.hide()
        }
        AutomationBridge.sendSession(snapshot)
    }

    @Synchronized
    private fun scheduleExpiry(snapshot: ControlSession.Snapshot) {
        cancelExpiry()
        if (!snapshot.isLive) return
        val task = Runnable { session.expireIfDue() }
        expiryTask = task
        val wait = (snapshot.expiresAtMs - System.currentTimeMillis()).coerceAtLeast(0) + 50
        main.postDelayed(task, wait)
    }

    @Synchronized
    private fun cancelExpiry() {
        expiryTask?.let { main.removeCallbacks(it) }
        expiryTask = null
    }
}
