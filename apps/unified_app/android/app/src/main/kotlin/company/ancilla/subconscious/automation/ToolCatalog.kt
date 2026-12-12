package company.ancilla.subconscious.automation

/** How a tool is treated by the control session. */
enum class ToolKind {
    /** Needs no session (`capabilities`, `request_control`). */
    EXEMPT,

    /** Needs an active session but does not use up the action budget. */
    READ,

    /** Needs an active session and uses one action of the budget. */
    ACTION,
}

/** A system key of the `key` tool. [minSdk] is the first API level that has the global action. */
data class GlobalKey(val name: String, val action: Int, val minSdk: Int)

/** The tools of the group and the Android constants the pure code needs. */
object ToolCatalog {
    val kinds: Map<String, ToolKind> = linkedMapOf(
        "request_control" to ToolKind.EXEMPT,
        "capabilities" to ToolKind.EXEMPT,
        "get_screen" to ToolKind.READ,
        "screenshot" to ToolKind.READ,
        "wait" to ToolKind.READ,
        "tap" to ToolKind.ACTION,
        "long_press" to ToolKind.ACTION,
        "swipe" to ToolKind.ACTION,
        "scroll" to ToolKind.ACTION,
        "type" to ToolKind.ACTION,
        "key" to ToolKind.ACTION,
        "launch_app" to ToolKind.ACTION,
    )

    fun kindOf(tool: String): ToolKind? = kinds[tool]

    /**
     * The values of `AccessibilityService.GLOBAL_ACTION_*` and the API level that added each
     * (verified against the platform's api-versions data and the AccessibilityService reference).
     */
    val keys: Map<String, GlobalKey> = listOf(
        GlobalKey("back", 1, 16),
        GlobalKey("home", 2, 16),
        GlobalKey("recents", 3, 16),
        GlobalKey("notifications", 4, 16),
        GlobalKey("quick_settings", 5, 17),
        GlobalKey("power_dialog", 6, 21),
        GlobalKey("lock_screen", 8, 28),
    ).associateBy { it.name }

    /** `AccessibilityService.takeScreenshot` (display) was added in API 30. */
    const val SDK_SCREENSHOT = 30

    /** `AccessibilityService.takeScreenshotOfWindow`, and `ERROR_TAKE_SCREENSHOT_SECURE_WINDOW`, API 34. */
    const val SDK_SCREENSHOT_WINDOW = 34

    /** `AccessibilityService.dispatchGesture` (and `GestureDescription`) were added in API 24. */
    const val SDK_GESTURES = 24

    /** The directional scroll actions (`ACTION_SCROLL_UP/DOWN/LEFT/RIGHT`) were added in API 23. */
    const val SDK_DIRECTIONAL_SCROLL = 23

    /** `AccessibilityAction.ACTION_IME_ENTER` was added in API 30. */
    const val SDK_IME_ENTER = 30

    /** `AccessibilityNodeInfo.isAccessibilityDataSensitive` was added in API 34. */
    const val SDK_DATA_SENSITIVE = 34

    /** `AccessibilityNodeInfo.getHintText` / `isShowingHintText` were added in API 26. */
    const val SDK_HINT_TEXT = 26

    /** `AccessibilityNodeInfo.getUniqueId` was added in API 33. */
    const val SDK_UNIQUE_ID = 33

    /** Screenshot error codes (`AccessibilityService.ERROR_TAKE_SCREENSHOT_*`). */
    const val SHOT_INTERNAL_ERROR = 1
    const val SHOT_NO_ACCESS = 2
    const val SHOT_INTERVAL_TIME_SHORT = 3
    const val SHOT_INVALID_DISPLAY = 4
    const val SHOT_INVALID_WINDOW = 5
    const val SHOT_SECURE_WINDOW = 6

    /** Maps a screenshot failure code to a tool error. */
    fun screenshotError(code: Int): ToolException = when (code) {
        SHOT_SECURE_WINDOW -> ToolException(
            AutomationError.SECURE_WINDOW,
            "The window is protected (secure content) and cannot be captured.",
        )
        SHOT_INTERVAL_TIME_SHORT -> ToolException(
            AutomationError.SCREENSHOT_THROTTLED,
            "Screenshots are limited to a few per second; try again shortly.",
        )
        SHOT_INVALID_WINDOW -> ToolException(AutomationError.NODE_NOT_FOUND, "That window is gone.")
        SHOT_NO_ACCESS -> ToolException(
            AutomationError.ACCESSIBILITY_DISABLED,
            "The accessibility service may not take screenshots.",
        )
        SHOT_INVALID_DISPLAY -> ToolException(AutomationError.INVALID_ARGUMENT, "Unknown display.")
        else -> ToolException(AutomationError.INTERNAL_ERROR, "The screenshot failed (code $code).")
    }
}
