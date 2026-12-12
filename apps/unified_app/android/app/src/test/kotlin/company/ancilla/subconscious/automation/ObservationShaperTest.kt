package company.ancilla.subconscious.automation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@Suppress("UNCHECKED_CAST")
class ObservationShaperTest {

    private fun node(
        className: String = "android.widget.TextView",
        text: String? = null,
        description: String? = null,
        viewId: String? = null,
        clickable: Boolean = false,
        editable: Boolean = false,
        password: Boolean = false,
        sensitive: Boolean = false,
        visible: Boolean = true,
        children: List<RawNode> = emptyList(),
        handle: Any? = null,
    ) = RawNode(
        handle = handle,
        className = className,
        text = text,
        description = description,
        viewId = viewId,
        left = 0, top = 0, right = 100, bottom = 50,
        clickable = clickable,
        editable = editable,
        password = password,
        sensitive = sensitive,
        visible = visible,
        children = children,
    )

    private fun shape(vararg roots: RawNode, options: ShapeOptions = ShapeOptions()) =
        ObservationShaper.shape(roots.map { RootEntry(7, it) }, options)

    private fun Map<String, Any?>.kids() = (this["children"] as? List<Map<String, Any?>>).orEmpty()

    @Test
    fun plainContainersAreCollapsedAndTheirChildrenPromoted() {
        val tree = node(
            className = "android.widget.FrameLayout",
            children = listOf(
                node(className = "android.widget.LinearLayout", children = listOf(node(text = "Hello"))),
            ),
        )
        val result = shape(tree)
        assertEquals(1, result.nodes.size)
        assertEquals("Hello", result.nodes[0]["text"])
        assertEquals("text", result.nodes[0]["role"])
        assertEquals(7, result.nodes[0]["window"])
    }

    @Test
    fun refsAreSequentialInDocumentOrderAndMapBackToTheNode() {
        val save = node(className = "android.widget.Button", text = "Save", clickable = true, handle = "save-handle")
        val title = node(text = "Title", handle = "title-handle")
        val list = node(className = "android.widget.LinearLayout", clickable = true, children = listOf(title, save))
        val result = shape(list)
        val top = result.nodes[0]
        assertEquals("n1", top["ref"])
        assertEquals(listOf("n2", "n3"), top.kids().map { it["ref"] })
        assertSame(save, result.refs["n3"])
        assertEquals("save-handle", result.refs["n3"]!!.handle)
    }

    @Test
    fun rolesFollowTheWidgetClass() {
        fun role(className: String, editable: Boolean = false) =
            ObservationShaper.role(node(className = className, editable = editable))
        assertEquals("button", role("android.widget.Button"))
        assertEquals("button", role("com.google.android.material.button.MaterialButton"))
        assertEquals("input", role("android.widget.EditText"))
        assertEquals("input", role("android.view.View", editable = true))
        assertEquals("checkbox", role("android.widget.CheckBox"))
        assertEquals("switch", role("androidx.appcompat.widget.SwitchCompat"))
        assertEquals("radio", role("android.widget.RadioButton"))
        assertEquals("list", role("androidx.recyclerview.widget.RecyclerView"))
        assertEquals("image", role("android.widget.ImageView"))
        assertEquals("web", role("android.webkit.WebView"))
        assertEquals("view", role("android.view.View"))
    }

    @Test
    fun clickableViewWithoutAKnownClassIsAButton() {
        assertEquals("button", ObservationShaper.role(node(className = "android.view.View", clickable = true)))
    }

    @Test
    fun passwordFieldsNeverCarryTheirTextAndAreFlagged() {
        val field = node(className = "android.widget.EditText", text = "hunter2", password = true, editable = true)
        val out = shape(field).nodes[0]
        assertNull(out["text"])
        assertTrue((out["flags"] as List<String>).contains("password"))
        assertTrue((out["flags"] as List<String>).contains("editable"))
        assertFalse(out.toString().contains("hunter2"))
    }

    @Test
    fun sensitiveNodesHideTextAndDescription() {
        val sensitive = node(text = "4111 1111 1111 1111", description = "Card number", sensitive = true)
        val out = shape(sensitive).nodes[0]
        assertNull(out["text"])
        assertNull(out["description"])
        assertTrue((out["flags"] as List<String>).contains("sensitive"))
        assertFalse(out.toString().contains("4111"))
    }

    @Test
    fun aHintIsALabelNotTheUsersText() {
        val field = RawNode(
            className = "android.widget.EditText", text = "Search", hint = "Search", showingHint = true,
            editable = true, right = 10, bottom = 10,
        )
        val out = shape(field).nodes[0]
        assertNull(out["text"])
        assertEquals("Search", out["description"])
    }

    @Test
    fun descriptionEqualToTextIsNotRepeated() {
        val out = shape(node(text = "OK", description = "OK", clickable = true)).nodes[0]
        assertEquals("OK", out["text"])
        assertNull(out["description"])
    }

    @Test
    fun offscreenNodesAreSkippedUnlessAsked() {
        val tree = node(
            className = "android.widget.LinearLayout",
            clickable = true,
            children = listOf(node(text = "seen"), node(text = "hidden", visible = false)),
        )
        val plain = shape(tree).nodes[0].kids()
        assertEquals(listOf("seen"), plain.map { it["text"] })
        val all = shape(tree, options = ShapeOptions(includeOffscreen = true)).nodes[0].kids()
        assertEquals(listOf("seen", "hidden"), all.map { it["text"] })
        assertTrue((all[1]["flags"] as List<String>).contains("offscreen"))
    }

    @Test
    fun maxNodesStopsTheWalkAndSaysSo() {
        val items = (1..10).map { node(text = "item $it") }
        val tree = node(className = "android.widget.LinearLayout", clickable = true, children = items)
        val result = shape(tree, options = ShapeOptions(maxNodes = 4))
        assertEquals(4, result.count)
        assertTrue(result.truncated)
        assertEquals(4, result.refs.size)
        val notTruncated = shape(tree, options = ShapeOptions(maxNodes = 100))
        assertFalse(notTruncated.truncated)
    }

    @Test
    fun longTextIsClipped() {
        val out = shape(node(text = "a".repeat(2000))).nodes[0]
        val text = out["text"] as String
        assertEquals(500, text.length)
        assertTrue(text.endsWith("\u2026"))
    }

    @Test
    fun boundsAndIdAreReported() {
        val out = shape(node(text = "x", viewId = "com.example:id/save")).nodes[0]
        assertEquals(listOf(0, 0, 100, 50), out["bounds"])
        assertEquals("com.example:id/save", out["id"])
    }

    @Test
    fun flagsUseTheContractNames() {
        val out = ObservationShaper.flags(
            RawNode(
                clickable = true, longClickable = true, editable = true, scrollable = true, checkable = true,
                checked = true, selected = true, focused = true, enabled = false, password = true, sensitive = true,
            ),
            offscreen = true,
        )
        assertEquals(
            listOf(
                "clickable", "long_clickable", "editable", "scrollable", "checkable", "checked", "selected",
                "focused", "disabled", "password", "sensitive", "offscreen",
            ),
            out,
        )
    }

    @Test
    fun containsTextIgnoresCaseAndNeverLooksInsideHiddenNodes() {
        val tree = node(
            className = "android.widget.LinearLayout",
            clickable = true,
            children = listOf(node(text = "Welcome back"), node(text = "secret", password = true)),
        )
        assertTrue(ObservationShaper.containsText(listOf(tree), "welcome"))
        assertFalse(ObservationShaper.containsText(listOf(tree), "secret"))
        assertFalse(ObservationShaper.containsText(listOf(tree), "missing"))
    }

    @Test
    fun largestScrollableChoosesTheBiggestVisibleOne() {
        val small = RawNode(scrollable = true, right = 10, bottom = 10, handle = "small")
        val big = RawNode(scrollable = true, right = 100, bottom = 100, handle = "big")
        val hiddenBigger = RawNode(scrollable = true, right = 1000, bottom = 1000, visible = false, handle = "hidden")
        val root = RawNode(children = listOf(small, big, hiddenBigger))
        assertEquals("big", ObservationShaper.largestScrollable(listOf(root))!!.handle)
        assertNull(ObservationShaper.largestScrollable(listOf(RawNode())))
    }

    @Test
    fun observationPayloadHasPackageWindowsAndNodes() {
        val shape = shape(node(text = "x"))
        val window = WindowShaper.window(7, 1, "Title", "com.example", true, true, 3, intArrayOf(0, 0, 1080, 2400))
        val obs = WindowShaper.observation("com.example", listOf(window), shape)
        assertEquals("com.example", obs["package"])
        assertEquals(listOf(window), obs["windows"])
        assertNotNull(obs["nodes"])
        assertNull(obs["truncated"])
        assertEquals("application", window["type"])
        assertEquals(listOf(0, 0, 1080, 2400), window["bounds"])
    }

    @Test
    fun windowTypesHaveNames() {
        assertEquals("input_method", WindowShaper.typeName(2))
        assertEquals("accessibility_overlay", WindowShaper.typeName(4))
        assertEquals("other", WindowShaper.typeName(99))
    }
}
