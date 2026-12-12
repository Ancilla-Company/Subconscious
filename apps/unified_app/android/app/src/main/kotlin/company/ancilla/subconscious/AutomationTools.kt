package company.ancilla.subconscious

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Path
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.os.SystemClock
import android.util.Base64
import android.view.Display
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction
import android.view.accessibility.AccessibilityWindowInfo
import company.ancilla.subconscious.automation.ActionLabels
import company.ancilla.subconscious.automation.AutomationError
import company.ancilla.subconscious.automation.Capabilities
import company.ancilla.subconscious.automation.ChangeSignal
import company.ancilla.subconscious.automation.ControlSession
import company.ancilla.subconscious.automation.ImageSizing
import company.ancilla.subconscious.automation.Observe
import company.ancilla.subconscious.automation.ObservationShaper
import company.ancilla.subconscious.automation.RawNode
import company.ancilla.subconscious.automation.ScrollDirection
import company.ancilla.subconscious.automation.ScrollPlanner
import company.ancilla.subconscious.automation.ShapeOptions
import company.ancilla.subconscious.automation.Target
import company.ancilla.subconscious.automation.TextEdit
import company.ancilla.subconscious.automation.ToolArgs
import company.ancilla.subconscious.automation.ToolCatalog
import company.ancilla.subconscious.automation.ToolException
import company.ancilla.subconscious.automation.ToolKind
import company.ancilla.subconscious.automation.ToolResult
import company.ancilla.subconscious.automation.WindowShaper
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Runs the tools of the `android` group (contract section 3).
 *
 * [execute] must be called from one worker thread at a time (the bridge has a single-thread
 * executor): it blocks while a gesture or screenshot is in flight. Every call is gated by the
 * control session; node actions are tried before gestures; nothing pretends to work on an
 * Android version that lacks the API (`unsupported`).
 */
object AutomationTools {

    /** `ref` -> node of the last observation. Only valid until the next observation. */
    @Volatile
    private var refs: Map<String, RawNode> = emptyMap()

    private var admitted = false
    private var lastScreenshotAt = 0L
    private val direct = Executor { it.run() }

    fun execute(tool: String, rawArgs: Map<String, Any?>): Map<String, Any?> {
        val kind = ToolCatalog.kindOf(tool)
            ?: return ToolResult.failure(AutomationError.INVALID_ARGUMENT, "Unknown tool '$tool'.")
        if (tool == "capabilities") return capabilities()
        if (tool == "request_control") {
            return ToolResult.failure(AutomationError.INVALID_ARGUMENT, "request_control is answered by the app, not the service.")
        }
        val service = AutomationHost.service ?: return ToolResult.failure(
            AutomationError.ACCESSIBILITY_DISABLED,
            "The Subconscious accessibility service is not running. Ask the user to turn it on in Settings.",
        )
        when (val gate = AutomationHost.session.gate(kind)) {
            is ControlSession.Gate.Denied -> return ToolResult.failure(gate.code, gate.message)
            ControlSession.Gate.Allowed -> Unit
        }
        admitted = false
        try {
            val args = ToolArgs(rawArgs)
            return when (tool) {
                "get_screen" -> getScreen(service, args)
                "screenshot" -> screenshot(service, args)
                "tap" -> tap(service, args, rawArgs)
                "long_press" -> longPress(service, args, rawArgs)
                "swipe" -> swipe(service, args, rawArgs)
                "scroll" -> scroll(service, args, rawArgs)
                "type" -> type(service, args, rawArgs)
                "key" -> key(service, args, rawArgs)
                "launch_app" -> launchApp(service, args, rawArgs)
                "wait" -> wait(service, args, rawArgs)
                else -> ToolResult.failure(AutomationError.INVALID_ARGUMENT, "Unknown tool '$tool'.")
            }
        } catch (error: ToolException) {
            return ToolResult.failure(error)
        } catch (error: Exception) {
            return ToolResult.failure(AutomationError.INTERNAL_ERROR, "${error.javaClass.simpleName}: ${error.message}")
        } finally {
            if (kind == ToolKind.ACTION && admitted) AutomationHost.session.afterAction()
            AutomationHost.setActivity(AgentActivity.IDLE)
        }
    }

    // --- capabilities and reading ----------------------------------------------------------------

    private fun capabilities(): Map<String, Any?> {
        val service = AutomationHost.service
        val metrics = service?.resources?.displayMetrics
        return Capabilities.forSdk(
            Build.VERSION.SDK_INT,
            serviceConnected = service != null,
            screenWidth = metrics?.widthPixels ?: 0,
            screenHeight = metrics?.heightPixels ?: 0,
        ) + ("session" to AutomationHost.session.snapshot().toMap())
    }

    private fun getScreen(service: AccessibilityService, args: ToolArgs): Map<String, Any?> {
        val maxNodes = args.int("max_nodes", 400, 1, 2000)
        val includeOffscreen = args.bool("include_offscreen", false)
        admit("get_screen", emptyMap(), null)
        return ToolResult.ok("observation" to observation(service, maxNodes, includeOffscreen))
    }

    private fun observation(service: AccessibilityService, maxNodes: Int, includeOffscreen: Boolean): Map<String, Any?> {
        val reader = NodeReader(service)
        val windows = reader.windows()
        val budget = reader.newBudget(maxNodes)
        val roots = reader.rootsOf(windows, budget, includeOffscreen)
        val shape = ObservationShaper.shape(roots, ShapeOptions(maxNodes, includeOffscreen))
        refs = shape.refs
        val foreground = windows.firstOrNull { it.active }?.packageName
            ?: windows.firstOrNull { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }?.packageName
            ?: AutomationHost.lastWindowPackage
        val result = LinkedHashMap(WindowShaper.observation(foreground, windows.map { it.info }, shape))
        if (budget.exhausted && result["truncated"] == null) result["truncated"] = true
        return result
    }

    // --- screenshots -----------------------------------------------------------------------------

    private fun screenshot(service: AccessibilityService, args: ToolArgs): Map<String, Any?> {
        val target = args.oneOf("target", listOf("display", "window"), "display")
        val windowId = args.int("window_id")
        val maxEdge = args.int("max_edge", ImageSizing.DEFAULT_MAX_EDGE, ImageSizing.MIN_MAX_EDGE, 4096)
        if (target == "window" && Build.VERSION.SDK_INT < ToolCatalog.SDK_SCREENSHOT_WINDOW) {
            throw ToolException(AutomationError.UNSUPPORTED, "Window screenshots need Android 14 (API 34); use target 'display'.")
        }
        if (target == "display" && Build.VERSION.SDK_INT < ToolCatalog.SDK_SCREENSHOT) {
            throw ToolException(AutomationError.UNSUPPORTED, "Screenshots need Android 11 (API 30).")
        }
        admit("screenshot", emptyMap(), null)
        val part = capture(service, target, windowId, maxEdge)
        return ToolResult.ok("media" to listOf(part))
    }

    /** One JPEG media part of the display or of one window, without the island in it. */
    private fun capture(service: AccessibilityService, target: String, windowId: Int?, maxEdge: Int): Map<String, Any?> {
        var bitmap: Bitmap? = null
        var attempts = 0
        while (bitmap == null) {
            attempts += 1
            val wait = SCREENSHOT_MIN_INTERVAL_MS - (SystemClock.uptimeMillis() - lastScreenshotAt)
            if (wait > 0) Thread.sleep(wait)
            try {
                bitmap = if (target == "window") {
                    val id = windowId ?: NodeReader(service).windows().firstOrNull { it.active }?.id
                        ?: throw ToolException(AutomationError.NODE_NOT_FOUND, "There is no active window.")
                    takeOnce(service, window = true, id = id)
                } else {
                    // The island is an accessibility overlay and would be in a display capture.
                    val island = AutomationHost.island
                    if (island != null) island.withHidden { takeOnce(service, window = false, id = Display.DEFAULT_DISPLAY) }
                    else takeOnce(service, window = false, id = Display.DEFAULT_DISPLAY)
                }
            } catch (error: ToolException) {
                if (error.code == AutomationError.SCREENSHOT_THROTTLED && attempts < SCREENSHOT_ATTEMPTS) {
                    Thread.sleep(SCREENSHOT_RETRY_MS)
                    continue
                }
                throw error
            } finally {
                lastScreenshotAt = SystemClock.uptimeMillis()
            }
        }
        return encodeJpeg(bitmap, maxEdge, if (target == "window") "Window" else "Screen")
    }

    private fun takeOnce(service: AccessibilityService, window: Boolean, id: Int): Bitmap {
        if (Build.VERSION.SDK_INT < ToolCatalog.SDK_SCREENSHOT) {
            throw ToolException(AutomationError.UNSUPPORTED, "Screenshots need Android 11 (API 30).")
        }
        val latch = CountDownLatch(1)
        val success = AtomicReference<AccessibilityService.ScreenshotResult?>()
        val failure = AtomicReference<Int?>()
        val callback = object : AccessibilityService.TakeScreenshotCallback {
            override fun onSuccess(screenshot: AccessibilityService.ScreenshotResult) {
                success.set(screenshot)
                latch.countDown()
            }

            override fun onFailure(errorCode: Int) {
                failure.set(errorCode)
                latch.countDown()
            }
        }
        if (window) {
            if (Build.VERSION.SDK_INT < ToolCatalog.SDK_SCREENSHOT_WINDOW) {
                throw ToolException(AutomationError.UNSUPPORTED, "Window screenshots need Android 14 (API 34).")
            }
            service.takeScreenshotOfWindow(id, direct, callback)
        } else {
            service.takeScreenshot(id, direct, callback)
        }
        if (!latch.await(SCREENSHOT_TIMEOUT_MS, TimeUnit.MILLISECONDS)) {
            throw ToolException(AutomationError.INTERNAL_ERROR, "The screenshot timed out.")
        }
        failure.get()?.let { throw ToolCatalog.screenshotError(it) }
        val result = success.get() ?: throw ToolException(AutomationError.INTERNAL_ERROR, "The screenshot was empty.")
        val buffer = result.hardwareBuffer
        try {
            val hardware = Bitmap.wrapHardwareBuffer(buffer, result.colorSpace)
                ?: throw ToolException(AutomationError.INTERNAL_ERROR, "The screenshot could not be read.")
            return hardware.copy(Bitmap.Config.ARGB_8888, false).also { hardware.recycle() }
        } finally {
            buffer.close()
        }
    }

    private fun encodeJpeg(source: Bitmap, maxEdge: Int, label: String): Map<String, Any?> {
        var edge = maxEdge
        var quality = 80
        while (true) {
            val (width, height) = ImageSizing.fit(source.width, source.height, edge)
            val scaled = if (width == source.width && height == source.height) source
            else Bitmap.createScaledBitmap(source, width, height, true)
            val bytes = ByteArrayOutputStream().also { scaled.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()
            if (scaled !== source) scaled.recycle()
            if (bytes.size <= ImageSizing.MAX_PART_BYTES || (quality <= 40 && edge <= ImageSizing.MIN_MAX_EDGE)) {
                source.recycle()
                return linkedMapOf(
                    "kind" to "image",
                    "mime" to "image/jpeg",
                    "width" to width,
                    "height" to height,
                    "data" to Base64.encodeToString(bytes, Base64.NO_WRAP),
                    "label" to label,
                )
            }
            if (quality > 40) quality -= 15 else edge = (edge * 3) / 4
        }
    }

    // --- node actions and gestures ---------------------------------------------------------------

    private fun tap(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val target = args.requiredTarget()
        val observe = args.observe()
        val point = (target as? Target.Point)?.also { checkOnScreen(service, it.x, it.y) }
        val node = (target as? Target.Ref)?.let { resolve(it.ref) }
        admit("tap", raw, node?.let(::subjectOf))
        val since = AutomationHost.signal.version()
        val how: String
        if (node != null) {
            val live = node.first
            val clickable = clickableAncestor(live, longPress = false)
            if (clickable != null && clickable.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                how = "node_action"
            } else {
                val (x, y) = centerOf(live, node.second)
                tapAt(service, x, y)
                how = "gesture"
            }
        } else {
            tapAt(service, point!!.x, point.y)
            how = "gesture"
        }
        return finish(service, ToolResult.ok("method" to how), observe, since)
    }

    private fun longPress(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val target = args.requiredTarget()
        val duration = args.int("duration_ms", 600, 100, 10_000)
        val observe = args.observe()
        val point = (target as? Target.Point)?.also { checkOnScreen(service, it.x, it.y) }
        val node = (target as? Target.Ref)?.let { resolve(it.ref) }
        admit("long_press", raw, node?.let(::subjectOf))
        val since = AutomationHost.signal.version()
        val how: String
        if (node != null) {
            val live = node.first
            val longClickable = clickableAncestor(live, longPress = true)
            if (longClickable != null && longClickable.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK)) {
                how = "node_action"
            } else {
                val (x, y) = centerOf(live, node.second)
                gesture(service, listOf(x to y), duration.toLong())
                how = "gesture"
            }
        } else {
            gesture(service, listOf(point!!.x to point.y), duration.toLong())
            how = "gesture"
        }
        return finish(service, ToolResult.ok("method" to how), observe, since)
    }

    private fun swipe(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val x1 = args.requiredInt("x1")
        val y1 = args.requiredInt("y1")
        val x2 = args.requiredInt("x2")
        val y2 = args.requiredInt("y2")
        val duration = args.int("duration_ms", 300, 50, 10_000)
        val observe = args.observe()
        checkOnScreen(service, x1, y1)
        checkOnScreen(service, x2, y2)
        admit("swipe", raw, null)
        val since = AutomationHost.signal.version()
        gesture(service, listOf(x1 to y1, x2 to y2), duration.toLong())
        return finish(service, ToolResult.ok(), observe, since)
    }

    private fun scroll(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val direction = args.direction()
        val observe = args.observe()
        val ref = args.string("ref")
        val explicit = if (!ref.isNullOrEmpty()) resolve(ref) else null
        admit("scroll", raw, null)
        val since = AutomationHost.signal.version()
        val target: Pair<AccessibilityNodeInfo, RawNode>? = explicit ?: findScrollable(service)
        var scrolled = true
        val how: String
        if (target != null && canNodeScroll(target.first, direction)) {
            scrolled = performScroll(target.first, direction)
            how = "node_action"
        } else {
            val bounds = target?.let { centerBounds(it.first) }
                ?: service.resources.displayMetrics.let { intArrayOf(0, 0, it.widthPixels, it.heightPixels) }
            val swipe = ScrollPlanner.swipeFor(direction, bounds[0], bounds[1], bounds[2], bounds[3])
            gesture(service, listOf(swipe.x1 to swipe.y1, swipe.x2 to swipe.y2), 350)
            how = "gesture"
        }
        val result = ToolResult.ok("method" to how)
        if (!scrolled) {
            result["scrolled"] = false
            result["message"] = "Nothing more to scroll in that direction."
        }
        return finish(service, result, observe, since)
    }

    private fun canNodeScroll(node: AccessibilityNodeInfo, direction: ScrollDirection): Boolean {
        if (!node.isScrollable) return false
        val directional = directionalAction(direction)
        if (directional != null && node.actionList.contains(directional)) return true
        // Without a directional action only vertical lists can use forward / backward honestly.
        return direction == ScrollDirection.UP || direction == ScrollDirection.DOWN ||
            Build.VERSION.SDK_INT < ToolCatalog.SDK_DIRECTIONAL_SCROLL
    }

    private fun directionalAction(direction: ScrollDirection): AccessibilityAction? {
        if (Build.VERSION.SDK_INT < ToolCatalog.SDK_DIRECTIONAL_SCROLL) return null
        return when (direction) {
            ScrollDirection.UP -> AccessibilityAction.ACTION_SCROLL_UP
            ScrollDirection.DOWN -> AccessibilityAction.ACTION_SCROLL_DOWN
            ScrollDirection.LEFT -> AccessibilityAction.ACTION_SCROLL_LEFT
            ScrollDirection.RIGHT -> AccessibilityAction.ACTION_SCROLL_RIGHT
        }
    }

    private fun performScroll(node: AccessibilityNodeInfo, direction: ScrollDirection): Boolean {
        val directional = directionalAction(direction)
        if (directional != null && node.actionList.contains(directional)) return node.performAction(directional.id)
        return node.performAction(
            if (direction == ScrollDirection.DOWN || direction == ScrollDirection.RIGHT) {
                AccessibilityNodeInfo.ACTION_SCROLL_FORWARD
            } else {
                AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
            },
        )
    }

    private fun findScrollable(service: AccessibilityService): Pair<AccessibilityNodeInfo, RawNode>? {
        val reader = NodeReader(service)
        val root = service.rootInActiveWindow ?: return null
        val raw = reader.toRaw(root, reader.newBudget(1500), includeOffscreen = false, depth = 0)
        val best = ObservationShaper.largestScrollable(listOf(raw)) ?: return null
        val node = best.handle as? AccessibilityNodeInfo ?: return null
        return node to best
    }

    private fun type(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val text = args.string("text") ?: throw ToolException(AutomationError.INVALID_ARGUMENT, "'text' is required.")
        val replace = args.bool("replace", true)
        val submit = args.bool("submit", false)
        val observe = args.observe()
        val ref = args.string("ref")
        val resolved = if (!ref.isNullOrEmpty()) resolve(ref) else null
        val node = resolved?.first ?: service.rootInActiveWindow?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?: throw ToolException(
                AutomationError.NODE_NOT_FOUND,
                "No text field has the focus. Tap one first, or pass its 'ref'.",
            )
        if (!node.isEditable) {
            throw ToolException(AutomationError.INVALID_ARGUMENT, "That element is not a text field.")
        }
        val hidden = node.isPassword ||
            (Build.VERSION.SDK_INT >= ToolCatalog.SDK_DATA_SENSITIVE && node.isAccessibilityDataSensitive)
        admit("type", raw, if (hidden) null else resolved?.let { subjectOf(it) })
        val since = AutomationHost.signal.version()

        val showingHint = Build.VERSION.SDK_INT >= ToolCatalog.SDK_HINT_TEXT && node.isShowingHintText
        // The text of a hidden field is not readable, so it can only be typed at the cursor.
        val viaPaste = !replace && hidden
        val current = if (hidden) null else node.text?.toString()
        val target = TextEdit.result(current, node.textSelectionStart, node.textSelectionEnd, text, replace, showingHint)
        var method = "set_text"
        if (viaPaste || !setText(node, target)) {
            pasteText(service, node, text, replace, current?.length ?: 0)
            method = "paste"
        } else if (!hidden) {
            // Some fields accept ACTION_SET_TEXT but drop it; check, then paste instead.
            node.refresh()
            val now = node.text?.toString().orEmpty()
            if (!(node.isShowingHintTextCompat() && target.isEmpty()) && now != target) {
                pasteText(service, node, text, replace, current?.length ?: 0)
                method = "paste"
            }
        }
        val result = ToolResult.ok("method" to method)
        if (submit) {
            val entered = submitText(node)
            if (!entered) {
                result["ok"] = false
                result["error"] = AutomationError.UNSUPPORTED
                result["message"] = "The text was entered, but this Android version cannot press Enter in a field (needs API 30)."
                result["typed"] = true
            }
        }
        return finish(service, result, observe, since)
    }

    private fun AccessibilityNodeInfo.isShowingHintTextCompat(): Boolean =
        Build.VERSION.SDK_INT >= ToolCatalog.SDK_HINT_TEXT && isShowingHintText

    private fun setText(node: AccessibilityNodeInfo, value: String): Boolean {
        val bundle = Bundle()
        bundle.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, value)
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, bundle)
    }

    /** The clipboard way: put the text on the clipboard and paste it into the focused field. */
    private fun pasteText(service: AccessibilityService, node: AccessibilityNodeInfo, text: String, replace: Boolean, currentLength: Int) {
        val clipboard = service.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = ClipData.newPlainText("", text)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // Keeps the text out of the clipboard preview the system shows.
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }
        clipboard.setPrimaryClip(clip)
        node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        if (replace) {
            val selection = Bundle()
            selection.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
            selection.putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, currentLength.coerceAtLeast(node.text?.length ?: 0))
            node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, selection)
        }
        val pasted = node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
        // What was typed (maybe a password) must not stay on the clipboard: clear it once the app had
        // time to read it (API 28+; older versions have no way to clear).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                try {
                    clipboard.clearPrimaryClip()
                } catch (_: Exception) {
                    // Nothing more can be done.
                }
            }, CLIPBOARD_CLEAR_MS)
        }
        if (!pasted) {
            throw ToolException(AutomationError.UNSUPPORTED, "The text field does not accept text from the accessibility service.")
        }
    }

    private fun submitText(node: AccessibilityNodeInfo): Boolean {
        if (Build.VERSION.SDK_INT < ToolCatalog.SDK_IME_ENTER) return false
        return node.performAction(AccessibilityAction.ACTION_IME_ENTER.id)
    }

    private fun key(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val name = args.oneOf("key", ToolCatalog.keys.keys.toList(), "")
        if (name.isEmpty()) {
            throw ToolException(AutomationError.INVALID_ARGUMENT, "'key' is required: ${ToolCatalog.keys.keys.joinToString(", ")}.")
        }
        val observe = args.observe()
        val key = ToolCatalog.keys.getValue(name)
        if (Build.VERSION.SDK_INT < key.minSdk) {
            throw ToolException(AutomationError.UNSUPPORTED, "The '$name' key needs Android API ${key.minSdk}.")
        }
        admit("key", raw, null)
        val since = AutomationHost.signal.version()
        if (!service.performGlobalAction(key.action)) {
            throw ToolException(AutomationError.UNSUPPORTED, "The system did not perform '$name'.")
        }
        return finish(service, ToolResult.ok(), observe, since)
    }

    private fun launchApp(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val packageArg = args.string("package")?.trim().orEmpty()
        val nameArg = args.string("name")?.trim().orEmpty()
        if (packageArg.isEmpty() && nameArg.isEmpty()) {
            throw ToolException(AutomationError.INVALID_ARGUMENT, "Give the 'package' or the 'name' of the app.")
        }
        val observe = args.observe()
        val pm = service.packageManager
        var label: String? = null
        val packageName: String
        if (packageArg.isNotEmpty()) {
            packageName = packageArg
        } else {
            val match = findAppByName(service, nameArg)
                ?: throw ToolException(AutomationError.APP_NOT_FOUND, "No app with a launcher icon is named '$nameArg'.")
            packageName = match.first
            label = match.second
        }
        val intent = pm.getLaunchIntentForPackage(packageName)
            ?: throw ToolException(AutomationError.APP_NOT_FOUND, "The app '$packageName' is not installed or has no launcher activity.")
        admit("launch_app", raw, label ?: nameArg.ifEmpty { packageName })
        val since = AutomationHost.signal.version()
        try {
            service.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED))
        } catch (error: Exception) {
            throw ToolException(AutomationError.LAUNCH_BLOCKED, "Android did not allow starting '$packageName': ${error.message}")
        }
        AutomationHost.signal.awaitSettled(since, ChangeSignal.SETTLE_TIMEOUT_MS)
        // Wait a little longer for the app to take the foreground, then say honestly where we are.
        val deadline = SystemClock.uptimeMillis() + LAUNCH_WAIT_MS
        var foreground = foregroundPackage(service)
        while (foreground != packageName && SystemClock.uptimeMillis() < deadline) {
            Thread.sleep(150)
            foreground = foregroundPackage(service)
        }
        if (foreground != packageName) {
            val extra = LinkedHashMap<String, Any?>()
            extra["foreground"] = foreground
            if (observe.wantsTree) extra["observation"] = observation(service, 400, false)
            throw ToolException(
                AutomationError.LAUNCH_BLOCKED,
                "'$packageName' did not come to the front (it is '$foreground'). Android may block starting apps from the background.",
                extra,
            )
        }
        val result = ToolResult.ok("package" to packageName, "label" to label)
        return finish(service, result, observe, since, settle = false)
    }

    private fun findAppByName(service: AccessibilityService, name: String): Pair<String, String>? {
        val pm = service.packageManager
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = pm.queryIntentActivities(launcher, 0).map { it.activityInfo.packageName to it.loadLabel(pm).toString() }
        val wanted = name.lowercase()
        return apps.firstOrNull { it.second.lowercase() == wanted }
            ?: apps.filter { it.second.lowercase().startsWith(wanted) }.minByOrNull { it.second.length }
            ?: apps.filter { it.second.lowercase().contains(wanted) }.minByOrNull { it.second.length }
    }

    private fun foregroundPackage(service: AccessibilityService): String? =
        NodeReader(service).windows().firstOrNull { it.active }?.packageName ?: AutomationHost.lastWindowPackage

    private fun wait(service: AccessibilityService, args: ToolArgs, raw: Map<String, Any?>): Map<String, Any?> {
        val ms = args.int("ms", 500, 0, 10_000)
        val untilText = args.string("until_text")?.takeIf { it.isNotEmpty() }
        val observe = args.observe()
        admit("wait", raw, null)
        val started = SystemClock.uptimeMillis()
        val deadline = started + ms
        var matched: Boolean? = null
        if (untilText == null) {
            sleepInterruptibly(ms.toLong())
        } else {
            matched = false
            while (true) {
                if (textVisible(service, untilText)) {
                    matched = true
                    break
                }
                if (SystemClock.uptimeMillis() >= deadline) break
                sleepInterruptibly(minOf(WAIT_POLL_MS, (deadline - SystemClock.uptimeMillis()).coerceAtLeast(1)))
            }
        }
        val result = ToolResult.ok("waited_ms" to (SystemClock.uptimeMillis() - started), "matched" to matched)
        return finish(service, result, observe, AutomationHost.signal.version(), settle = false)
    }

    private fun textVisible(service: AccessibilityService, needle: String): Boolean {
        val reader = NodeReader(service)
        val windows = reader.windows()
        val roots = reader.rootsOf(windows, reader.newBudget(600), includeOffscreen = false).map { it.node }
        return ObservationShaper.containsText(roots, needle)
    }

    /** Sleeps in short steps and stops early when the user stopped or paused the session. */
    private fun sleepInterruptibly(totalMs: Long) {
        var left = totalMs
        while (left > 0) {
            val step = minOf(left, 100L)
            Thread.sleep(step)
            left -= step
            val gate = AutomationHost.session.gate(ToolKind.READ)
            if (gate is ControlSession.Gate.Denied) throw ToolException(gate.code, gate.message)
        }
    }

    // --- shared pieces ---------------------------------------------------------------------------

    /** The arguments are accepted: use the budget and tell the island what happens now. */
    private fun admit(tool: String, args: Map<String, Any?>, subject: String?) {
        if (ToolCatalog.kindOf(tool) == ToolKind.ACTION) {
            AutomationHost.session.consume()
            admitted = true
        }
        AutomationHost.setActivity(AgentActivity.WORKING, ActionLabels.describe(tool, args, subject))
    }

    /** Waits for the UI to settle and adds the observation the caller asked for. */
    private fun finish(
        service: AccessibilityService,
        result: MutableMap<String, Any?>,
        observe: Observe,
        since: Long,
        settle: Boolean = true,
    ): Map<String, Any?> {
        if (settle) AutomationHost.signal.awaitSettled(since, ChangeSignal.SETTLE_TIMEOUT_MS)
        if (observe.wantsTree) {
            try {
                result["observation"] = observation(service, 400, false)
            } catch (error: Exception) {
                result["observation_error"] = error.message
            }
        }
        if (observe.wantsScreenshot) {
            try {
                result["media"] = listOf(capture(service, "display", null, ImageSizing.DEFAULT_MAX_EDGE))
            } catch (error: ToolException) {
                // The action worked; only the picture is missing, and the model is told why.
                result["screenshot_error"] = error.code
            }
        }
        return result
    }

    private fun resolve(ref: String): Pair<AccessibilityNodeInfo, RawNode> {
        val raw = refs[ref] ?: throw ToolException(
            AutomationError.NODE_NOT_FOUND,
            "Unknown ref '$ref'. Refs are only valid until the next observation; call get_screen again.",
        )
        val node = raw.handle as? AccessibilityNodeInfo
            ?: throw ToolException(AutomationError.NODE_NOT_FOUND, "The element '$ref' is not available any more.")
        if (!node.refresh()) {
            throw ToolException(AutomationError.NODE_NOT_FOUND, "The element '$ref' is gone from the screen.")
        }
        return node to raw
    }

    private fun subjectOf(resolved: Pair<AccessibilityNodeInfo, RawNode>): String? {
        val raw = resolved.second
        if (raw.password || raw.sensitive) return null
        return raw.text?.takeIf { it.isNotEmpty() } ?: raw.description
    }

    private fun clickableAncestor(node: AccessibilityNodeInfo, longPress: Boolean): AccessibilityNodeInfo? {
        var current: AccessibilityNodeInfo? = node
        var depth = 0
        while (current != null && depth < MAX_ANCESTORS) {
            val matches = if (longPress) current.isLongClickable else current.isClickable
            if (matches && current.isEnabled) return current
            current = current.parent
            depth += 1
        }
        return null
    }

    private fun centerBounds(node: AccessibilityNodeInfo): IntArray {
        val rect = android.graphics.Rect()
        node.getBoundsInScreen(rect)
        return intArrayOf(rect.left, rect.top, rect.right, rect.bottom)
    }

    private fun centerOf(node: AccessibilityNodeInfo, fallback: RawNode): Pair<Int, Int> {
        val rect = android.graphics.Rect()
        node.getBoundsInScreen(rect)
        if (rect.isEmpty) return fallback.centerX to fallback.centerY
        return rect.centerX() to rect.centerY()
    }

    private fun checkOnScreen(service: AccessibilityService, x: Int, y: Int) {
        val metrics = service.resources.displayMetrics
        if (x < 0 || y < 0 || x > metrics.widthPixels || y > metrics.heightPixels) {
            throw ToolException(
                AutomationError.INVALID_ARGUMENT,
                "($x, $y) is outside the screen (${metrics.widthPixels} x ${metrics.heightPixels} pixels).",
            )
        }
    }

    private fun tapAt(service: AccessibilityService, x: Int, y: Int) = gesture(service, listOf(x to y), TAP_MS)

    /** One stroke through [points] (a single point is a press), waiting until the system finished it. */
    private fun gesture(service: AccessibilityService, points: List<Pair<Int, Int>>, durationMs: Long) {
        if (Build.VERSION.SDK_INT < ToolCatalog.SDK_GESTURES) {
            throw ToolException(AutomationError.UNSUPPORTED, "Gestures need Android 7 (API 24).")
        }
        val path = Path()
        path.moveTo(points[0].first.toFloat(), points[0].second.toFloat())
        if (points.size == 1) path.lineTo(points[0].first.toFloat() + 0.1f, points[0].second.toFloat())
        for (point in points.drop(1)) path.lineTo(point.first.toFloat(), point.second.toFloat())
        val duration = durationMs.coerceIn(1, GestureDescription.getMaxGestureDuration())
        val description = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, duration))
            .build()
        val run = {
            val done = CountDownLatch(1)
            var completed = false
            val accepted = service.dispatchGesture(
                description,
                object : AccessibilityService.GestureResultCallback() {
                    override fun onCompleted(gestureDescription: GestureDescription?) {
                        completed = true
                        done.countDown()
                    }

                    override fun onCancelled(gestureDescription: GestureDescription?) {
                        done.countDown()
                    }
                },
                null,
            )
            if (!accepted) throw ToolException(AutomationError.GESTURE_CANCELLED, "The system refused the gesture.")
            done.await(duration + GESTURE_GRACE_MS, TimeUnit.MILLISECONDS)
            if (!completed) throw ToolException(AutomationError.GESTURE_CANCELLED, "The gesture was cancelled (the screen changed or the user touched it).")
        }
        // A press under the island would hit the island: take it away for the gesture.
        val island = AutomationHost.island
        if (island != null && island.covers(*points.toTypedArray())) island.withHidden(run) else run()
    }

    private const val SCREENSHOT_MIN_INTERVAL_MS = 350L
    private const val SCREENSHOT_RETRY_MS = 450L
    private const val SCREENSHOT_ATTEMPTS = 4
    private const val SCREENSHOT_TIMEOUT_MS = 5000L
    private const val CLIPBOARD_CLEAR_MS = 1500L
    private const val TAP_MS = 50L
    private const val GESTURE_GRACE_MS = 3000L
    private const val LAUNCH_WAIT_MS = 2500L
    private const val WAIT_POLL_MS = 250L
    private const val MAX_ANCESTORS = 6
}
