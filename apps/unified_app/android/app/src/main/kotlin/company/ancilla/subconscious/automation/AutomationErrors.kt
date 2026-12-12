package company.ancilla.subconscious.automation

/**
 * The stable `error` codes of the `android` client tool group
 * (`.agents/tasks/desktop-automation/contracts.md`, section 3).
 *
 * Plain Kotlin: no Android types, so it is unit tested on the JVM.
 */
object AutomationError {
    const val NO_CONTROL_SESSION = "no_control_session"
    const val SESSION_EXPIRED = "session_expired"
    const val BUDGET_EXHAUSTED = "budget_exhausted"
    const val PAUSED = "paused"
    const val ACCESSIBILITY_DISABLED = "accessibility_disabled"
    const val SECURE_WINDOW = "secure_window"
    const val SCREENSHOT_THROTTLED = "screenshot_throttled"
    const val NODE_NOT_FOUND = "node_not_found"
    const val GESTURE_CANCELLED = "gesture_cancelled"
    const val UNSUPPORTED = "unsupported"
    const val INVALID_ARGUMENT = "invalid_argument"

    // Additions to the contract (see its section 3).
    const val APP_NOT_FOUND = "app_not_found"
    const val LAUNCH_BLOCKED = "launch_blocked"
    const val INTERNAL_ERROR = "internal_error"

    val all: Set<String> = setOf(
        NO_CONTROL_SESSION,
        SESSION_EXPIRED,
        BUDGET_EXHAUSTED,
        PAUSED,
        ACCESSIBILITY_DISABLED,
        SECURE_WINDOW,
        SCREENSHOT_THROTTLED,
        NODE_NOT_FOUND,
        GESTURE_CANCELLED,
        UNSUPPORTED,
        INVALID_ARGUMENT,
        APP_NOT_FOUND,
        LAUNCH_BLOCKED,
        INTERNAL_ERROR,
    )
}

/** A tool failure that becomes `{"ok": false, "error": code}`. */
class ToolException(
    val code: String,
    override val message: String = code,
    /** Extra result fields to keep (for example the observation after a partial success). */
    val extra: Map<String, Any?> = emptyMap(),
) : Exception(message)

/** Result shaping shared by every tool. */
object ToolResult {
    fun ok(vararg fields: Pair<String, Any?>): MutableMap<String, Any?> {
        val result = LinkedHashMap<String, Any?>()
        result["ok"] = true
        for ((key, value) in fields) if (value != null) result[key] = value
        return result
    }

    fun failure(code: String, message: String? = null, extra: Map<String, Any?> = emptyMap()): MutableMap<String, Any?> {
        val result = LinkedHashMap<String, Any?>()
        result["ok"] = false
        result["error"] = code
        if (message != null && message != code) result["message"] = message
        for ((key, value) in extra) if (value != null) result[key] = value
        return result
    }

    fun failure(error: ToolException): MutableMap<String, Any?> =
        failure(error.code, error.message, error.extra)
}
