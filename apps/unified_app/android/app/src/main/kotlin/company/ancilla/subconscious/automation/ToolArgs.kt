package company.ancilla.subconscious.automation

import kotlin.math.roundToInt

/** How a tool describes where to act: a node of the last observation, or a screen point. */
sealed class Target {
    data class Ref(val ref: String) : Target()
    data class Point(val x: Int, val y: Int) : Target()
}

/** What an action tool returns besides its own result. */
enum class Observe(val wire: String) {
    NONE("none"),
    TREE("tree"),
    SCREENSHOT("screenshot"),
    BOTH("both");

    val wantsTree: Boolean get() = this == TREE || this == BOTH
    val wantsScreenshot: Boolean get() = this == SCREENSHOT || this == BOTH

    companion object {
        fun parse(value: String): Observe? = values().firstOrNull { it.wire == value }
    }
}

/** The directions of the `scroll` tool. */
enum class ScrollDirection(val wire: String) {
    UP("up"),
    DOWN("down"),
    LEFT("left"),
    RIGHT("right");

    companion object {
        fun parse(value: String): ScrollDirection? = values().firstOrNull { it.wire == value }
    }
}

/**
 * Typed, validated reading of the JSON arguments of a tool call. Anything that is
 * present but has the wrong type is `invalid_argument`; numbers outside their range
 * are clamped, which is kinder to a model that asks for 120 minutes than an error.
 */
class ToolArgs(private val values: Map<String, Any?>) {

    fun has(name: String): Boolean = values[name] != null

    fun string(name: String): String? = when (val value = values[name]) {
        null -> null
        is String -> value
        else -> throw invalid("'$name' must be a string.")
    }

    fun requiredString(name: String): String {
        val value = string(name)
        if (value == null || value.isEmpty()) throw invalid("'$name' is required.")
        return value
    }

    fun int(name: String): Int? = when (val value = values[name]) {
        null -> null
        is Boolean -> throw invalid("'$name' must be a number.")
        is Number -> {
            val d = value.toDouble()
            if (d.isNaN() || d.isInfinite()) throw invalid("'$name' must be a finite number.")
            d.roundToInt()
        }
        else -> throw invalid("'$name' must be a number.")
    }

    /** An integer clamped to [min]..[max]; [default] when absent. */
    fun int(name: String, default: Int, min: Int, max: Int): Int =
        (int(name) ?: default).coerceIn(min, max)

    fun requiredInt(name: String): Int = int(name) ?: throw invalid("'$name' is required.")

    fun bool(name: String, default: Boolean): Boolean = when (val value = values[name]) {
        null -> default
        is Boolean -> value
        else -> throw invalid("'$name' must be true or false.")
    }

    fun oneOf(name: String, allowed: List<String>, default: String): String {
        val value = string(name) ?: return default
        val normalized = value.trim().lowercase()
        if (normalized !in allowed) {
            throw invalid("'$name' must be one of: ${allowed.joinToString(", ")}.")
        }
        return normalized
    }

    fun observe(): Observe {
        val value = oneOf("observe", Observe.values().map { it.wire }, Observe.TREE.wire)
        return Observe.parse(value) ?: Observe.TREE
    }

    fun direction(): ScrollDirection {
        val value = oneOf("direction", ScrollDirection.values().map { it.wire }, "")
        return ScrollDirection.parse(value) ?: throw invalid("'direction' is required (up, down, left or right).")
    }

    /** `ref`, or `x` and `y`; null when neither is given. */
    fun optionalTarget(): Target? {
        val ref = string("ref")
        val x = int("x")
        val y = int("y")
        if (ref != null && ref.isNotEmpty()) return Target.Ref(ref)
        if (x != null && y != null) return Target.Point(x, y)
        if (x != null || y != null) throw invalid("Give both 'x' and 'y', or a 'ref'.")
        return null
    }

    fun requiredTarget(): Target =
        optionalTarget() ?: throw invalid("Give a 'ref' from the last observation, or 'x' and 'y'.")

    private fun invalid(message: String) = ToolException(AutomationError.INVALID_ARGUMENT, message)
}
