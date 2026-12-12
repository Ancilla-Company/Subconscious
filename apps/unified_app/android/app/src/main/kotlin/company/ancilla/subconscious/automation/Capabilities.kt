package company.ancilla.subconscious.automation

/**
 * What this Android version can do, for the `capabilities` tool. Each entry is gated by
 * the API level that introduced the call, so a tool never pretends to work.
 */
object Capabilities {

    fun forSdk(
        sdkInt: Int,
        serviceConnected: Boolean = true,
        screenWidth: Int = 0,
        screenHeight: Int = 0,
    ): Map<String, Any?> {
        val keys = LinkedHashMap<String, Any?>()
        for ((name, key) in ToolCatalog.keys) keys[name] = sdkInt >= key.minSdk
        val result = LinkedHashMap<String, Any?>()
        result["ok"] = true
        result["platform"] = "android"
        result["sdk_int"] = sdkInt
        result["service_connected"] = serviceConnected
        if (screenWidth > 0 && screenHeight > 0) result["screen"] = mapOf("width" to screenWidth, "height" to screenHeight)
        result["tools"] = ToolCatalog.kinds.keys.toList()
        result["capabilities"] = linkedMapOf<String, Any?>(
            "read_tree" to true,
            "gestures" to (sdkInt >= ToolCatalog.SDK_GESTURES),
            "screenshot_display" to (sdkInt >= ToolCatalog.SDK_SCREENSHOT),
            "screenshot_window" to (sdkInt >= ToolCatalog.SDK_SCREENSHOT_WINDOW),
            // Before API 34 a protected window is captured as black pixels; there is no error to detect.
            "secure_window_detection" to (sdkInt >= ToolCatalog.SDK_SCREENSHOT_WINDOW),
            "directional_scroll" to (sdkInt >= ToolCatalog.SDK_DIRECTIONAL_SCROLL),
            "submit_text" to (sdkInt >= ToolCatalog.SDK_IME_ENTER),
            "hint_text" to (sdkInt >= ToolCatalog.SDK_HINT_TEXT),
            "data_sensitive_flag" to (sdkInt >= ToolCatalog.SDK_DATA_SENSITIVE),
            "keys" to keys,
        )
        return result
    }
}
