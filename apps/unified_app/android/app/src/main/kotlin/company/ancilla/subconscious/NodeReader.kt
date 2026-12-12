package company.ancilla.subconscious

import android.accessibilityservice.AccessibilityService
import android.graphics.Rect
import android.os.Build
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import company.ancilla.subconscious.automation.RawNode
import company.ancilla.subconscious.automation.RootEntry
import company.ancilla.subconscious.automation.WindowShaper

/** One window of the screen with its (copied) root node. */
class WindowSnapshot(
    val id: Int,
    val type: Int,
    val info: Map<String, Any?>,
    val packageName: String?,
    val active: Boolean,
    val root: AccessibilityNodeInfo?,
)

/**
 * Reads the accessibility tree into [RawNode]s. Every call to `getChild` is a binder call, so
 * a read is limited by a node budget and a time budget; what is cut off is reported.
 */
class NodeReader(private val service: AccessibilityService) {

    class Budget(val maxVisits: Int, val deadlineMs: Long) {
        var visits = 0
        var exhausted = false

        fun spend(): Boolean {
            if (visits >= maxVisits || SystemClock.uptimeMillis() > deadlineMs) {
                exhausted = true
                return false
            }
            visits += 1
            return true
        }
    }

    fun newBudget(maxNodes: Int): Budget = Budget(
        maxVisits = (maxNodes * 4 + 100).coerceAtMost(8000),
        deadlineMs = SystemClock.uptimeMillis() + READ_TIME_LIMIT_MS,
    )

    /** The windows a user can see, the active application first, our own overlay left out. */
    fun windows(): List<WindowSnapshot> {
        val windows: List<AccessibilityWindowInfo> = try {
            service.windows ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        val out = ArrayList<WindowSnapshot>()
        val sorted = windows.sortedByDescending { it.layer }
        for (window in sorted) {
            if (window.type == AccessibilityWindowInfo.TYPE_ACCESSIBILITY_OVERLAY) continue
            val bounds = Rect()
            window.getBoundsInScreen(bounds)
            val root = window.root
            val title = window.title?.toString()
            val pkg = root?.packageName?.toString()
            out.add(
                WindowSnapshot(
                    id = window.id,
                    type = window.type,
                    info = WindowShaper.window(
                        window.id, window.type, title, pkg, window.isActive, window.isFocused, window.layer,
                        intArrayOf(bounds.left, bounds.top, bounds.right, bounds.bottom),
                    ),
                    packageName = pkg,
                    active = window.isActive,
                    root = root,
                ),
            )
        }
        if (out.isEmpty()) {
            val root = service.rootInActiveWindow
            if (root != null) {
                val bounds = Rect()
                root.getBoundsInScreen(bounds)
                out.add(
                    WindowSnapshot(
                        id = root.windowId,
                        type = AccessibilityWindowInfo.TYPE_APPLICATION,
                        info = WindowShaper.window(
                            root.windowId, AccessibilityWindowInfo.TYPE_APPLICATION, null,
                            root.packageName?.toString(), true, true, 0,
                            intArrayOf(bounds.left, bounds.top, bounds.right, bounds.bottom),
                        ),
                        packageName = root.packageName?.toString(),
                        active = true,
                        root = root,
                    ),
                )
            }
        }
        // The window the user is in goes first so the node budget is spent on it.
        return out.sortedByDescending { if (it.active) 1 else 0 }
    }

    /** The roots whose nodes are listed: application and system windows (not the keyboard). */
    fun rootsOf(windows: List<WindowSnapshot>, budget: Budget, includeOffscreen: Boolean): List<RootEntry> {
        val roots = ArrayList<RootEntry>()
        for (window in windows) {
            if (window.type == AccessibilityWindowInfo.TYPE_INPUT_METHOD) continue
            val root = window.root ?: continue
            roots.add(RootEntry(window.id, toRaw(root, budget, includeOffscreen, 0)))
        }
        return roots
    }

    fun toRaw(node: AccessibilityNodeInfo, budget: Budget, includeOffscreen: Boolean, depth: Int): RawNode {
        val visible = node.isVisibleToUser
        val password = node.isPassword
        val sensitive = Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            node.isAccessibilityDataSensitive
        val hidden = password || sensitive
        val bounds = Rect()
        node.getBoundsInScreen(bounds)
        val showingHint = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && node.isShowingHintText
        val children = ArrayList<RawNode>()
        if ((visible || includeOffscreen) && depth < MAX_DEPTH) {
            for (index in 0 until node.childCount) {
                if (!budget.spend()) break
                val child = node.getChild(index) ?: continue
                children.add(toRaw(child, budget, includeOffscreen, depth + 1))
            }
        }
        return RawNode(
            handle = node,
            className = node.className?.toString(),
            packageName = node.packageName?.toString(),
            // The text of a hidden node is never copied out of the framework object.
            text = if (hidden) null else node.text?.toString(),
            description = if (sensitive) null else node.contentDescription?.toString(),
            hint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !hidden) node.hintText?.toString() else null,
            showingHint = showingHint,
            viewId = node.viewIdResourceName,
            left = bounds.left,
            top = bounds.top,
            right = bounds.right,
            bottom = bounds.bottom,
            clickable = node.isClickable,
            longClickable = node.isLongClickable,
            editable = node.isEditable,
            scrollable = node.isScrollable,
            checkable = node.isCheckable,
            checked = node.isChecked,
            selected = node.isSelected,
            focused = node.isFocused,
            enabled = node.isEnabled,
            password = password,
            sensitive = sensitive,
            visible = visible,
            children = children,
        )
    }

    companion object {
        private const val MAX_DEPTH = 60
        private const val READ_TIME_LIMIT_MS = 4000L
    }
}
