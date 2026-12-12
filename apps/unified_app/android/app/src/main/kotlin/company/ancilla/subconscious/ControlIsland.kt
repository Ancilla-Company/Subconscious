package company.ancilla.subconscious

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import company.ancilla.subconscious.automation.ControlSession
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.roundToInt

/** What the agent is doing, for the island's spinner. */
enum class AgentActivity(val wire: String) {
    IDLE("idle"),
    WORKING("working"),
    THINKING("thinking"),
}

/**
 * The island: a small floating bar shown while a control session is active.
 *
 * A spinner while an action runs and a calm dot otherwise, one line of text about the current
 * action, Pause / Resume and Stop, collapsible to a small square, draggable, and it remembers where
 * it was left. The window is an accessibility overlay owned by the accessibility service
 * (`TYPE_ACCESSIBILITY_OVERLAY`, API 22+), which needs no "display over other apps" permission,
 * and it only covers its own rectangle: touches outside it go to the app underneath.
 *
 * Screenshots: [withHidden] takes the island off the screen for a moment so a display capture
 * does not contain it; a capture of a single window (`takeScreenshotOfWindow`) never does.
 */
class ControlIsland(
    private val service: AccessibilityService,
    private val onPause: () -> Unit,
    private val onResume: () -> Unit,
    private val onStop: () -> Unit,
) {
    private val handler = Handler(Looper.getMainLooper())
    private val windowManager = service.getSystemService(Context.WINDOW_SERVICE) as WindowManager
    private val density = service.resources.displayMetrics.density
    private val prefs = service.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private var root: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private lateinit var spinner: ProgressBar
    private lateinit var dot: View
    private lateinit var label: TextView
    private lateinit var pauseButton: TextView
    private lateinit var stopButton: TextView
    private lateinit var collapseButton: TextView
    private lateinit var body: LinearLayout
    private lateinit var indicator: FrameLayout

    private var collapsed = prefs.getBoolean(KEY_COLLAPSED, false)
    private var paused = false
    private var activity = AgentActivity.IDLE
    private var text = ""
    private var temporarilyHidden = false

    /** Whether the island is on screen (or only hidden for a screenshot). */
    @Volatile
    var shown = false
        private set

    @Volatile
    private var lastRect: Rect? = null

    private fun dp(value: Float) = (value * density).roundToInt()

    /** Shows the island (or refreshes it). Call on any thread. */
    fun update(snapshot: ControlSession.Snapshot, activity: AgentActivity, text: String) {
        handler.post {
            this.paused = snapshot.state == ControlSession.State.PAUSED
            this.activity = activity
            this.text = text
            if (!snapshot.isLive) {
                removeNow()
                return@post
            }
            if (root == null) createNow()
            render()
        }
    }

    /** Removes the island. Call on any thread. */
    fun hide() {
        handler.post { removeNow() }
    }

    /** Whether any of the screen points is under the island. */
    fun covers(vararg points: Pair<Int, Int>): Boolean {
        val rect = lastRect ?: return false
        if (!shown || temporarilyHidden) return false
        return points.any { (x, y) -> rect.contains(x, y) }
    }

    /**
     * Runs [block] (on the calling, non-main thread) with the island off the screen. The island is
     * restored afterwards. Used for display screenshots and for gestures that start under it.
     */
    fun <T> withHidden(block: () -> T): T {
        if (!shown) return block()
        val hidden = CountDownLatch(1)
        handler.post {
            setHidden(true)
            // Two frames, so the compositor has dropped the window before the capture.
            handler.postDelayed({ hidden.countDown() }, HIDE_SETTLE_MS)
        }
        hidden.await(HIDE_SETTLE_MS + 500, TimeUnit.MILLISECONDS)
        try {
            return block()
        } finally {
            handler.post { setHidden(false) }
        }
    }

    // --- main thread ---------------------------------------------------------------------------

    private fun setHidden(value: Boolean) {
        temporarilyHidden = value
        root?.visibility = if (value) View.INVISIBLE else View.VISIBLE
    }

    /** Half transparent while untouched so it never hides the app; opaque while it is being used. */
    private val fadeBack = Runnable { root?.alpha = IDLE_ALPHA }

    private fun touched(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                handler.removeCallbacks(fadeBack)
                root?.alpha = 1f
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                handler.removeCallbacks(fadeBack)
                handler.postDelayed(fadeBack, FADE_BACK_MS)
            }
        }
    }

    private fun createNow() {
        val container = object : FrameLayout(service) {
            override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
                touched(ev)
                return super.dispatchTouchEvent(ev)
            }
        }
        container.alpha = IDLE_ALPHA
        body = LinearLayout(service).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        container.addView(body, FrameLayout.LayoutParams(-2, -2))
        body.background = GradientDrawable().apply {
            setColor(Color.argb(0xEE, 0x20, 0x21, 0x24))
            cornerRadius = dp(3f).toFloat() // the app's one corner radius (AppRadii.value)
        }

        indicator = FrameLayout(service).apply {
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            setOnClickListener { setCollapsed(false) }
        }
        spinner = ProgressBar(service, null, android.R.attr.progressBarStyleSmall).apply {
            isIndeterminate = true
            indeterminateTintList = android.content.res.ColorStateList.valueOf(Color.WHITE)
        }
        dot = View(service).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(2f).toFloat()
                setColor(COLOR_CALM)
            }
        }
        indicator.addView(spinner, FrameLayout.LayoutParams(dp(20f), dp(20f), Gravity.CENTER))
        indicator.addView(dot, FrameLayout.LayoutParams(dp(12f), dp(12f), Gravity.CENTER))
        body.addView(indicator, LinearLayout.LayoutParams(dp(48f), dp(48f)))

        label = TextView(service).apply {
            setTextColor(Color.WHITE)
            textSize = 13f
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            setPadding(0, 0, dp(4f), 0)
        }
        body.addView(label, LinearLayout.LayoutParams(0, -2, 1f))

        pauseButton = chip(service.getString(R.string.automation_island_pause)) {
            if (paused) onResume() else onPause()
        }
        stopButton = chip(service.getString(R.string.automation_island_stop)) { onStop() }
        collapseButton = chip("\u2013") { setCollapsed(true) }.apply { contentDescription = service.getString(R.string.automation_island_collapse) }
        body.addView(pauseButton)
        body.addView(stopButton)
        body.addView(collapseButton)

        val drag = DragListener()
        container.setOnTouchListener(drag)
        indicator.setOnTouchListener(drag)
        label.setOnTouchListener(drag)

        val layoutParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            title = "Subconscious agent"
            val metrics = service.resources.displayMetrics
            x = prefs.getInt(KEY_X, (metrics.widthPixels - dp(EXPANDED_WIDTH_DP)) / 2)
            y = prefs.getInt(KEY_Y, dp(56f))
        }
        root = container
        params = layoutParams
        try {
            windowManager.addView(container, layoutParams)
            shown = true
        } catch (_: Exception) {
            root = null
            params = null
            shown = false
        }
    }

    private fun removeNow() {
        val view = root ?: run {
            shown = false
            return
        }
        try {
            windowManager.removeView(view)
        } catch (_: IllegalArgumentException) {
            // Already gone.
        }
        root = null
        params = null
        shown = false
        lastRect = null
    }

    private fun render() {
        val view = root ?: return
        spinner.visibility = if (activity == AgentActivity.WORKING && !paused) View.VISIBLE else View.GONE
        dot.visibility = if (spinner.visibility == View.VISIBLE) View.GONE else View.VISIBLE
        (dot.background as GradientDrawable).setColor(
            when {
                paused -> COLOR_PAUSED
                activity == AgentActivity.THINKING -> COLOR_THINKING
                else -> COLOR_CALM
            },
        )
        val shownText = when {
            paused -> service.getString(R.string.automation_island_paused)
            text.isNotEmpty() -> text
            else -> service.getString(R.string.automation_island_ready)
        }
        label.text = shownText
        pauseButton.text = service.getString(if (paused) R.string.automation_island_resume else R.string.automation_island_pause)
        val expanded = !collapsed
        label.visibility = if (expanded) View.VISIBLE else View.GONE
        pauseButton.visibility = if (expanded) View.VISIBLE else View.GONE
        stopButton.visibility = if (expanded) View.VISIBLE else View.GONE
        collapseButton.visibility = if (expanded) View.VISIBLE else View.GONE
        pauseButton.contentDescription = pauseButton.text
        // A collapsed island is a single control: tapping it opens the bar again.
        indicator.importantForAccessibility =
            if (collapsed) View.IMPORTANT_FOR_ACCESSIBILITY_YES else View.IMPORTANT_FOR_ACCESSIBILITY_NO
        indicator.contentDescription = if (collapsed) service.getString(R.string.automation_island_expand) else null
        indicator.isClickable = collapsed
        val width = if (expanded) minOf(dp(EXPANDED_WIDTH_DP), service.resources.displayMetrics.widthPixels - dp(24f)) else dp(48f)
        body.layoutParams = FrameLayout.LayoutParams(width, dp(48f))
        clampIntoScreen()
        view.post { publishRect() }
    }

    private fun setCollapsed(value: Boolean) {
        collapsed = value
        prefs.edit().putBoolean(KEY_COLLAPSED, value).apply()
        render()
    }

    private fun clampIntoScreen() {
        val layoutParams = params ?: return
        val metrics = service.resources.displayMetrics
        val width = if (collapsed) dp(48f) else minOf(dp(EXPANDED_WIDTH_DP), metrics.widthPixels - dp(24f))
        layoutParams.x = layoutParams.x.coerceIn(0, (metrics.widthPixels - width).coerceAtLeast(0))
        layoutParams.y = layoutParams.y.coerceIn(0, (metrics.heightPixels - dp(48f)).coerceAtLeast(0))
        val view = root ?: return
        try {
            windowManager.updateViewLayout(view, layoutParams)
        } catch (_: IllegalArgumentException) {
            // Removed meanwhile.
        }
    }

    private fun publishRect() {
        val view = root ?: return
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        lastRect = Rect(location[0], location[1], location[0] + view.width, location[1] + view.height)
    }

    private fun chip(label: String, onClick: () -> Unit): TextView = TextView(service).apply {
        text = label
        setTextColor(Color.WHITE)
        textSize = 13f
        gravity = Gravity.CENTER
        minWidth = dp(48f)
        minHeight = dp(48f)
        setPadding(dp(8f), 0, dp(8f), 0)
        isClickable = true
        contentDescription = label
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        setOnClickListener { onClick() }
    }

    /** Moves the island with a finger; a tap on the collapsed square opens it again. */
    private inner class DragListener : View.OnTouchListener {
        private var downRawX = 0f
        private var downRawY = 0f
        private var startX = 0
        private var startY = 0
        private var dragging = false
        private val slop = ViewConfiguration.get(service).scaledTouchSlop

        override fun onTouch(view: View, event: MotionEvent): Boolean {
            val layoutParams = params ?: return false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = event.rawX
                    downRawY = event.rawY
                    startX = layoutParams.x
                    startY = layoutParams.y
                    dragging = false
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downRawX
                    val dy = event.rawY - downRawY
                    if (!dragging && (abs(dx) > slop || abs(dy) > slop)) dragging = true
                    if (dragging) {
                        layoutParams.x = startX + dx.roundToInt()
                        layoutParams.y = startY + dy.roundToInt()
                        clampIntoScreen()
                    }
                }
                MotionEvent.ACTION_UP -> {
                    if (dragging) {
                        prefs.edit().putInt(KEY_X, layoutParams.x).putInt(KEY_Y, layoutParams.y).apply()
                        root?.post { publishRect() }
                    } else if (collapsed) {
                        setCollapsed(false)
                    }
                }
            }
            return true
        }
    }

    companion object {
        private const val PREFS = "subconscious_agent_island"
        private const val KEY_X = "x"
        private const val KEY_Y = "y"
        private const val KEY_COLLAPSED = "collapsed"
        private const val EXPANDED_WIDTH_DP = 320f
        private const val HIDE_SETTLE_MS = 90L
        private const val IDLE_ALPHA = 0.5f
        private const val FADE_BACK_MS = 1500L
        private val COLOR_CALM = Color.rgb(0x81, 0xC9, 0x95)
        private val COLOR_THINKING = Color.rgb(0x8A, 0xB4, 0xF8)
        private val COLOR_PAUSED = Color.rgb(0xFD, 0xD6, 0x63)
    }
}
