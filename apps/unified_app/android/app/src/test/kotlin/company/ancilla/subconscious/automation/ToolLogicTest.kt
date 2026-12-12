package company.ancilla.subconscious.automation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

@Suppress("UNCHECKED_CAST")
class ToolLogicTest {

    private fun invalid(block: () -> Unit) {
        try {
            block()
            fail("expected invalid_argument")
        } catch (error: ToolException) {
            assertEquals(AutomationError.INVALID_ARGUMENT, error.code)
        }
    }

    // --- arguments ---------------------------------------------------------------------------

    @Test
    fun numbersAreAcceptedFromAnyJsonNumberType() {
        val args = ToolArgs(mapOf("a" to 3, "b" to 4L, "c" to 5.4, "d" to 5.6))
        assertEquals(3, args.int("a"))
        assertEquals(4, args.int("b"))
        assertEquals(5, args.int("c"))
        assertEquals(6, args.int("d"))
        assertNull(args.int("missing"))
    }

    @Test
    fun wrongTypesAreInvalidArgument() {
        invalid { ToolArgs(mapOf("x" to "12")).int("x") }
        invalid { ToolArgs(mapOf("x" to true)).int("x") }
        invalid { ToolArgs(mapOf("x" to Double.NaN)).int("x") }
        invalid { ToolArgs(mapOf("text" to 5)).string("text") }
        invalid { ToolArgs(mapOf("b" to "yes")).bool("b", false) }
        invalid { ToolArgs(emptyMap()).requiredString("text") }
        invalid { ToolArgs(mapOf("observe" to "everything")).observe() }
    }

    @Test
    fun rangesAreClampedAndDefaultsApply() {
        val args = ToolArgs(mapOf("ms" to 99_999, "n" to -4))
        assertEquals(10_000, args.int("ms", 500, 0, 10_000))
        assertEquals(0, args.int("n", 1, 0, 10))
        assertEquals(500, args.int("absent", 500, 0, 10_000))
        assertTrue(args.bool("flag", true))
    }

    @Test
    fun observeDefaultsToTree() {
        assertEquals(Observe.TREE, ToolArgs(emptyMap()).observe())
        assertEquals(Observe.BOTH, ToolArgs(mapOf("observe" to "both")).observe())
        assertTrue(Observe.BOTH.wantsTree && Observe.BOTH.wantsScreenshot)
        assertFalse(Observe.NONE.wantsTree || Observe.NONE.wantsScreenshot)
    }

    @Test
    fun targetsAreARefOrBothCoordinates() {
        assertEquals(Target.Ref("n4"), ToolArgs(mapOf("ref" to "n4")).requiredTarget())
        assertEquals(Target.Point(10, 20), ToolArgs(mapOf("x" to 10, "y" to 20)).requiredTarget())
        assertEquals(Target.Ref("n1"), ToolArgs(mapOf("ref" to "n1", "x" to 1, "y" to 2)).requiredTarget())
        assertNull(ToolArgs(emptyMap()).optionalTarget())
        invalid { ToolArgs(emptyMap()).requiredTarget() }
        invalid { ToolArgs(mapOf("x" to 3)).requiredTarget() }
    }

    @Test
    fun directionIsRequiredAndValidated() {
        assertEquals(ScrollDirection.DOWN, ToolArgs(mapOf("direction" to "Down")).direction())
        invalid { ToolArgs(emptyMap()).direction() }
        invalid { ToolArgs(mapOf("direction" to "sideways")).direction() }
    }

    // --- catalog and capabilities -------------------------------------------------------------

    @Test
    fun everyToolOfTheContractHasAKind() {
        assertEquals(
            listOf(
                "request_control", "capabilities", "get_screen", "screenshot", "wait", "tap", "long_press",
                "swipe", "scroll", "type", "key", "launch_app",
            ),
            ToolCatalog.kinds.keys.toList(),
        )
        assertEquals(ToolKind.EXEMPT, ToolCatalog.kindOf("capabilities"))
        assertEquals(ToolKind.EXEMPT, ToolCatalog.kindOf("request_control"))
        assertEquals(ToolKind.READ, ToolCatalog.kindOf("get_screen"))
        assertEquals(ToolKind.ACTION, ToolCatalog.kindOf("tap"))
        assertNull(ToolCatalog.kindOf("nope"))
    }

    @Test
    fun keysMatchTheAndroidGlobalActions() {
        assertEquals(1, ToolCatalog.keys.getValue("back").action)
        assertEquals(2, ToolCatalog.keys.getValue("home").action)
        assertEquals(3, ToolCatalog.keys.getValue("recents").action)
        assertEquals(4, ToolCatalog.keys.getValue("notifications").action)
        assertEquals(5, ToolCatalog.keys.getValue("quick_settings").action)
        assertEquals(6, ToolCatalog.keys.getValue("power_dialog").action)
        assertEquals(8, ToolCatalog.keys.getValue("lock_screen").action)
        assertEquals(28, ToolCatalog.keys.getValue("lock_screen").minSdk)
        assertEquals(7, ToolCatalog.keys.size)
    }

    @Test
    fun capabilitiesAreGatedByApiLevel() {
        fun caps(sdk: Int) = Capabilities.forSdk(sdk)["capabilities"] as Map<String, Any?>

        val api24 = caps(24)
        assertEquals(true, api24["gestures"])
        assertEquals(false, api24["screenshot_display"])
        assertEquals(false, api24["screenshot_window"])
        assertEquals(true, api24["directional_scroll"])
        assertEquals(false, api24["submit_text"])
        assertEquals(false, (api24["keys"] as Map<String, Any?>)["lock_screen"])

        val api30 = caps(30)
        assertEquals(true, api30["screenshot_display"])
        assertEquals(false, api30["screenshot_window"])
        assertEquals(false, api30["secure_window_detection"])
        assertEquals(true, api30["submit_text"])
        assertEquals(true, (api30["keys"] as Map<String, Any?>)["lock_screen"])

        val api34 = caps(34)
        assertEquals(true, api34["screenshot_window"])
        assertEquals(true, api34["secure_window_detection"])
        assertEquals(true, api34["data_sensitive_flag"])
    }

    @Test
    fun capabilitiesListTheToolsAndTheScreen() {
        val result = Capabilities.forSdk(35, serviceConnected = true, screenWidth = 1080, screenHeight = 2400)
        assertEquals(true, result["ok"])
        assertEquals(35, result["sdk_int"])
        assertEquals(mapOf("width" to 1080, "height" to 2400), result["screen"])
        assertTrue((result["tools"] as List<String>).contains("tap"))
    }

    @Test
    fun screenshotErrorsMapToTheContractCodes() {
        assertEquals(AutomationError.SECURE_WINDOW, ToolCatalog.screenshotError(6).code)
        assertEquals(AutomationError.SCREENSHOT_THROTTLED, ToolCatalog.screenshotError(3).code)
        assertEquals(AutomationError.NODE_NOT_FOUND, ToolCatalog.screenshotError(5).code)
        assertEquals(AutomationError.ACCESSIBILITY_DISABLED, ToolCatalog.screenshotError(2).code)
        assertEquals(AutomationError.INTERNAL_ERROR, ToolCatalog.screenshotError(1).code)
    }

    @Test
    fun resultsCarryOkAndTheStableErrorCode() {
        assertEquals(true, ToolResult.ok()["ok"])
        val failure = ToolResult.failure(AutomationError.PAUSED, "The user paused the session.")
        assertEquals(false, failure["ok"])
        assertEquals("paused", failure["error"])
        assertEquals("The user paused the session.", failure["message"])
        assertNull(ToolResult.failure(AutomationError.PAUSED)["message"])
        assertTrue(AutomationError.all.contains("secure_window"))
    }

    // --- gestures, text, images, settling ---------------------------------------------------

    @Test
    fun scrollingDownSwipesUp() {
        val swipe = ScrollPlanner.swipeFor(ScrollDirection.DOWN, 0, 0, 1000, 2000)
        assertEquals(500, swipe.x1)
        assertEquals(500, swipe.x2)
        assertTrue(swipe.y1 > swipe.y2)
        val right = ScrollPlanner.swipeFor(ScrollDirection.RIGHT, 0, 0, 1000, 2000)
        assertTrue(right.x1 > right.x2)
        assertEquals(1000, right.y1)
        val up = ScrollPlanner.swipeFor(ScrollDirection.UP, 0, 0, 1000, 2000)
        assertTrue(up.y1 < up.y2)
        val left = ScrollPlanner.swipeFor(ScrollDirection.LEFT, 0, 0, 1000, 2000)
        assertTrue(left.x1 < left.x2)
    }

    @Test
    fun typingReplacesOrInsertsAtTheCursor() {
        assertEquals("new", TextEdit.result("old", 0, 0, "new", replace = true, showingHint = false))
        assertEquals("hello world", TextEdit.result("hello ", 6, 6, "world", replace = false, showingHint = false))
        assertEquals("heXllo", TextEdit.result("hello", 2, 2, "X", replace = false, showingHint = false))
        assertEquals("hXo", TextEdit.result("hello", 1, 4, "X", replace = false, showingHint = false))
        assertEquals("helloX", TextEdit.result("hello", -1, -1, "X", replace = false, showingHint = false))
        assertEquals("X", TextEdit.result("Search", 0, 0, "X", replace = false, showingHint = true))
        assertEquals("X", TextEdit.result(null, 0, 0, "X", replace = false, showingHint = false))
    }

    @Test
    fun screenshotsAreScaledToTheLongestEdge() {
        assertEquals(1080 to 2400, ImageSizing.fit(1080, 2400, 4000))
        assertEquals(706 to 1568, ImageSizing.fit(1080, 2400, 1568))
        assertEquals(1568 to 706, ImageSizing.fit(2400, 1080, 1568))
        assertEquals(1 to 1, ImageSizing.fit(0, 0, 1568))
    }

    @Test
    fun islandTextNeverEchoesTypedText() {
        assertEquals("Typing", ActionLabels.describe("type", mapOf("text" to "my password")))
        assertEquals("Tapping \u201CSave\u201D", ActionLabels.describe("tap", emptyMap(), "Save"))
        assertEquals("Tapping", ActionLabels.describe("tap", emptyMap(), "  "))
        assertEquals("Going back", ActionLabels.describe("key", mapOf("key" to "back")))
        assertEquals("Scrolling down", ActionLabels.describe("scroll", mapOf("direction" to "down")))
        assertEquals("Opening \u201CSettings\u201D", ActionLabels.describe("launch_app", emptyMap(), "Settings"))
        val long = ActionLabels.describe("tap", emptyMap(), "x".repeat(200))
        assertTrue(long.length < 70)
    }

    @Test
    fun settleReturnsFalseAfterTheTimeoutWhenNothingChanges() {
        val signal = ChangeSignal()
        val started = System.nanoTime()
        assertFalse(signal.awaitSettled(signal.version(), 80))
        assertTrue((System.nanoTime() - started) / 1_000_000 >= 70)
    }

    @Test
    fun settleReturnsTrueAfterAChangeAndAQuietPeriod() {
        val signal = ChangeSignal()
        val since = signal.version()
        thread {
            Thread.sleep(30)
            signal.bump()
        }
        val started = System.nanoTime()
        assertTrue(signal.awaitSettled(since, 2000, quietMs = 40))
        assertTrue((System.nanoTime() - started) / 1_000_000 < 1500)
    }

    @Test
    fun aChangeBeforeTheWaitCountsAsAlreadySettledAfterTheQuietTime() {
        val signal = ChangeSignal()
        val since = signal.version()
        signal.bump()
        assertTrue(signal.awaitSettled(since, 1000, quietMs = 20))
    }

    @Test
    fun aBurstOfChangesIsWaitedOutButCappedByTheTimeout() {
        val signal = ChangeSignal()
        val since = signal.version()
        val stop = AtomicBoolean(false)
        val worker = thread {
            while (!stop.get()) {
                signal.bump()
                Thread.sleep(10)
            }
        }
        val started = System.nanoTime()
        assertTrue(signal.awaitSettled(since, 200, quietMs = 100))
        val elapsed = (System.nanoTime() - started) / 1_000_000
        stop.set(true)
        worker.join()
        assertTrue("took $elapsed ms", elapsed in 150..800)
        assertNotNull(signal.version())
    }
}
