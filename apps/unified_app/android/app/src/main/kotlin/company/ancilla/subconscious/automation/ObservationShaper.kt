package company.ancilla.subconscious.automation

/**
 * One accessibility node, copied out of `AccessibilityNodeInfo` so the shaping below needs
 * no Android types. [handle] is the original object, kept so an action can act on a `ref`.
 */
class RawNode(
    val handle: Any? = null,
    val className: String? = null,
    val packageName: String? = null,
    val text: String? = null,
    val description: String? = null,
    val hint: String? = null,
    val showingHint: Boolean = false,
    val viewId: String? = null,
    val left: Int = 0,
    val top: Int = 0,
    val right: Int = 0,
    val bottom: Int = 0,
    val clickable: Boolean = false,
    val longClickable: Boolean = false,
    val editable: Boolean = false,
    val scrollable: Boolean = false,
    val checkable: Boolean = false,
    val checked: Boolean = false,
    val selected: Boolean = false,
    val focused: Boolean = false,
    val enabled: Boolean = true,
    val password: Boolean = false,
    /** `AccessibilityNodeInfo.isAccessibilityDataSensitive` (API 34+), false before. */
    val sensitive: Boolean = false,
    val visible: Boolean = true,
    val children: List<RawNode> = emptyList(),
) {
    val centerX: Int get() = (left + right) / 2
    val centerY: Int get() = (top + bottom) / 2
    val area: Long get() = (right - left).toLong().coerceAtLeast(0) * (bottom - top).toLong().coerceAtLeast(0)
}

/** A top-level window with its root node. */
class RootEntry(val windowId: Int?, val node: RawNode)

data class ShapeOptions(
    val maxNodes: Int = 400,
    val includeOffscreen: Boolean = false,
    val maxTextChars: Int = 500,
)

class ShapeResult(
    /** The observation's `nodes`: a forest of node maps (section 2 of the contract). */
    val nodes: List<Map<String, Any?>>,
    /** `ref` -> the node it names, valid until the next observation. */
    val refs: Map<String, RawNode>,
    val count: Int,
    /** True when [ShapeOptions.maxNodes] stopped the walk. */
    val truncated: Boolean,
)

/** Turns raw nodes into the observation shape of the contract. */
object ObservationShaper {

    fun shape(roots: List<RootEntry>, options: ShapeOptions = ShapeOptions()): ShapeResult {
        val state = Walk(options)
        val out = ArrayList<Map<String, Any?>>()
        for (root in roots) {
            val top = state.visit(root.node)
            if (root.windowId != null) for (node in top) node["window"] = root.windowId
            out.addAll(top)
        }
        return ShapeResult(out, state.refs, state.count, state.truncated)
    }

    /** Finds the first node (depth first) that satisfies [test]. */
    fun find(roots: List<RawNode>, test: (RawNode) -> Boolean): RawNode? {
        for (root in roots) {
            if (test(root)) return root
            find(root.children, test)?.let { return it }
        }
        return null
    }

    /** The best-fitting scrollable node: the largest visible one. */
    fun largestScrollable(roots: List<RawNode>): RawNode? {
        var best: RawNode? = null
        fun walk(node: RawNode) {
            if (node.scrollable && node.visible && (best == null || node.area > best!!.area)) best = node
            node.children.forEach(::walk)
        }
        roots.forEach(::walk)
        return best
    }

    /** Whether any node shows [needle] in its text or description (case-insensitive). */
    fun containsText(roots: List<RawNode>, needle: String): Boolean {
        val wanted = needle.trim().lowercase()
        if (wanted.isEmpty()) return true
        return find(roots) { node ->
            if (node.password || node.sensitive) return@find false
            (node.text?.lowercase()?.contains(wanted) == true) ||
                (node.description?.lowercase()?.contains(wanted) == true)
        } != null
    }

    fun role(node: RawNode): String {
        val name = node.className?.substringAfterLast('.').orEmpty()
        return when {
            node.editable || name.contains("EditText") -> "input"
            name.contains("RadioButton") -> "radio"
            name.contains("CheckBox") -> "checkbox"
            name.contains("Switch") || name.contains("ToggleButton") -> "switch"
            name.contains("Button") -> "button"
            name.contains("Spinner") -> "dropdown"
            name.contains("SeekBar") || name.contains("Slider") -> "slider"
            name.contains("ProgressBar") -> "progress"
            name.contains("TabLayout") || name.contains("TabWidget") -> "tabs"
            name.contains("ImageView") -> "image"
            name.contains("WebView") -> "web"
            name.contains("RecyclerView") || name.contains("ListView") || name.contains("GridView") -> "list"
            name.contains("ScrollView") || name.contains("ViewPager") -> "scroll"
            name.contains("Toolbar") || name.contains("ActionBar") -> "toolbar"
            name.contains("Dialog") -> "dialog"
            name.contains("TextView") -> "text"
            node.checkable -> "checkbox"
            node.clickable -> "button"
            !node.text.isNullOrEmpty() -> "text"
            node.children.isNotEmpty() -> "group"
            else -> "view"
        }
    }

    fun flags(node: RawNode, offscreen: Boolean): List<String> {
        val flags = ArrayList<String>()
        if (node.clickable) flags.add("clickable")
        if (node.longClickable) flags.add("long_clickable")
        if (node.editable) flags.add("editable")
        if (node.scrollable) flags.add("scrollable")
        if (node.checkable) flags.add("checkable")
        if (node.checked) flags.add("checked")
        if (node.selected) flags.add("selected")
        if (node.focused) flags.add("focused")
        if (!node.enabled) flags.add("disabled")
        if (node.password) flags.add("password")
        if (node.sensitive) flags.add("sensitive")
        if (offscreen) flags.add("offscreen")
        return flags
    }

    fun clip(value: String, max: Int): String =
        if (value.length <= max) value else value.substring(0, (max - 1).coerceAtLeast(0)) + "\u2026"

    private fun isMeaningful(node: RawNode): Boolean =
        !node.text.isNullOrEmpty() ||
            !node.description.isNullOrEmpty() ||
            (node.showingHint && !node.hint.isNullOrEmpty()) ||
            node.clickable || node.longClickable || node.editable || node.scrollable || node.checkable ||
            node.focused || node.password || node.sensitive ||
            (!node.viewId.isNullOrEmpty() && node.children.isEmpty())

    private class Walk(val options: ShapeOptions) {
        val refs = LinkedHashMap<String, RawNode>()
        var count = 0
        var truncated = false

        fun visit(node: RawNode): List<MutableMap<String, Any?>> {
            if (!node.visible && !options.includeOffscreen) return emptyList()
            if (!isMeaningful(node)) {
                val promoted = ArrayList<MutableMap<String, Any?>>()
                for (child in node.children) promoted.addAll(visit(child))
                return promoted
            }
            if (count >= options.maxNodes) {
                truncated = true
                return emptyList()
            }
            count += 1
            val ref = "n$count"
            refs[ref] = node
            val out = LinkedHashMap<String, Any?>()
            out["ref"] = ref
            out["role"] = role(node)
            val hidden = node.password || node.sensitive
            // A hint is what an empty field shows; it is a label, not the user's text.
            val text = if (hidden || node.showingHint) null else node.text
            if (!text.isNullOrEmpty()) out["text"] = clip(text, options.maxTextChars)
            var description = if (node.sensitive) null else node.description
            if (description.isNullOrEmpty() && node.showingHint && !node.hint.isNullOrEmpty()) {
                description = node.hint
            }
            if (!description.isNullOrEmpty() && description != text) {
                out["description"] = clip(description, options.maxTextChars)
            }
            if (!node.viewId.isNullOrEmpty()) out["id"] = node.viewId
            out["bounds"] = listOf(node.left, node.top, node.right, node.bottom)
            val flags = flags(node, offscreen = !node.visible)
            if (flags.isNotEmpty()) out["flags"] = flags
            val children = ArrayList<MutableMap<String, Any?>>()
            for (child in node.children) children.addAll(visit(child))
            if (children.isNotEmpty()) out["children"] = children
            return listOf(out)
        }
    }
}

/** The `windows` list of an observation. */
object WindowShaper {
    fun typeName(type: Int): String = when (type) {
        1 -> "application"
        2 -> "input_method"
        3 -> "system"
        4 -> "accessibility_overlay"
        5 -> "split_screen_divider"
        6 -> "magnification_overlay"
        else -> "other"
    }

    fun window(
        id: Int,
        type: Int,
        title: String?,
        packageName: String?,
        active: Boolean,
        focused: Boolean,
        layer: Int,
        bounds: IntArray,
    ): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        out["id"] = id
        out["type"] = typeName(type)
        if (!title.isNullOrEmpty()) out["title"] = title
        if (!packageName.isNullOrEmpty()) out["package"] = packageName
        out["active"] = active
        out["focused"] = focused
        out["layer"] = layer
        out["bounds"] = bounds.toList()
        return out
    }

    fun observation(
        packageName: String?,
        windows: List<Map<String, Any?>>,
        shape: ShapeResult?,
    ): Map<String, Any?> {
        val out = LinkedHashMap<String, Any?>()
        out["package"] = packageName ?: ""
        out["windows"] = windows
        out["nodes"] = shape?.nodes ?: emptyList<Map<String, Any?>>()
        if (shape?.truncated == true) out["truncated"] = true
        return out
    }
}
