package company.ancilla.subconscious.automation

/** The one line of text the island shows for the action that is running or just ran. */
object ActionLabels {
    private const val MAX = 48

    /**
     * [subject] is what the action touches (a node's text or description, an app name), when known.
     * Typed text is never shown, only that typing happens.
     */
    fun describe(tool: String, args: Map<String, Any?>, subject: String? = null): String {
        val name = subject?.trim()?.takeIf { it.isNotEmpty() }?.let { "\u201C${clip(it)}\u201D" }
        return when (tool) {
            "get_screen" -> "Reading the screen"
            "screenshot" -> "Taking a screenshot"
            "wait" -> "Waiting"
            "tap" -> if (name != null) "Tapping $name" else "Tapping"
            "long_press" -> if (name != null) "Pressing and holding $name" else "Pressing and holding"
            "swipe" -> "Swiping"
            "scroll" -> "Scrolling ${args["direction"] ?: ""}".trim()
            "type" -> if (name != null) "Typing in $name" else "Typing"
            "key" -> when (args["key"]) {
                "back" -> "Going back"
                "home" -> "Going to the home screen"
                "recents" -> "Opening recent apps"
                "notifications" -> "Opening notifications"
                "quick_settings" -> "Opening quick settings"
                "power_dialog" -> "Opening the power menu"
                "lock_screen" -> "Locking the screen"
                else -> "Pressing a key"
            }
            "launch_app" -> if (name != null) "Opening $name" else "Opening an app"
            "request_control" -> "Waiting for your permission"
            else -> "Working"
        }
    }

    private fun clip(value: String): String {
        val oneLine = value.replace(Regex("\\s+"), " ")
        return if (oneLine.length <= MAX) oneLine else oneLine.substring(0, MAX - 1) + "\u2026"
    }
}
