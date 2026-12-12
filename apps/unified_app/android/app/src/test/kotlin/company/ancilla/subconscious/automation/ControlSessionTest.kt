package company.ancilla.subconscious.automation

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ControlSessionTest {
    private var now = 1_000_000L
    private val session = ControlSession { now }
    private val seen = ArrayList<ControlSession.Snapshot>()

    init {
        session.listener = { seen.add(it) }
    }

    private fun code(kind: ToolKind): String? = (session.gate(kind) as? ControlSession.Gate.Denied)?.code

    @Test
    fun withoutASessionEveryToolButTheExemptOnesIsDenied() {
        assertEquals(AutomationError.NO_CONTROL_SESSION, code(ToolKind.READ))
        assertEquals(AutomationError.NO_CONTROL_SESSION, code(ToolKind.ACTION))
        assertNull(code(ToolKind.EXEMPT))
        assertEquals(ControlSession.State.NONE, session.snapshot().state)
    }

    @Test
    fun grantedSessionAllowsToolsAndReportsItsLimits() {
        val snapshot = session.start("Fill in the form", minutes = 15, maxActions = 200)
        assertEquals(ControlSession.State.ACTIVE, snapshot.state)
        assertEquals(now + 15 * 60_000L, snapshot.expiresAtMs)
        assertEquals(200, snapshot.actionsMax)
        assertNull(code(ToolKind.READ))
        assertNull(code(ToolKind.ACTION))
        assertEquals("Fill in the form", snapshot.reason)
    }

    @Test
    fun limitsAreClampedToTheContractRanges() {
        val high = session.start("x", minutes = 500, maxActions = 99_999)
        assertEquals(now + 60 * 60_000L, high.expiresAtMs)
        assertEquals(1000, high.actionsMax)
        val low = session.start("x", minutes = 0, maxActions = 0)
        assertEquals(now + 60_000L, low.expiresAtMs)
        assertEquals(1, low.actionsMax)
    }

    @Test
    fun pausedSessionReturnsPausedUntilResumed() {
        session.start("x", 5, 10)
        session.pause()
        assertEquals(AutomationError.PAUSED, code(ToolKind.READ))
        assertEquals(AutomationError.PAUSED, code(ToolKind.ACTION))
        assertNull(code(ToolKind.EXEMPT))
        session.resume()
        assertNull(code(ToolKind.ACTION))
    }

    @Test
    fun pauseAndResumeAreNoOpsWhenNotApplicable() {
        assertNull(session.pause())
        assertNull(session.resume())
        session.start("x", 5, 10)
        assertNull(session.resume())
        assertTrue(seen.size == 1)
    }

    @Test
    fun timeLimitEndsTheSession() {
        session.start("x", 1, 10)
        now += 59_999
        assertNull(code(ToolKind.READ))
        now += 1
        assertEquals(AutomationError.SESSION_EXPIRED, code(ToolKind.READ))
        val snapshot = session.snapshot()
        assertEquals(ControlSession.State.ENDED, snapshot.state)
        assertEquals(ControlSession.EndReason.EXPIRED, snapshot.endReason)
        // Still expired (not "no session") until a new one starts.
        assertEquals(AutomationError.SESSION_EXPIRED, code(ToolKind.ACTION))
    }

    @Test
    fun expireIfDueEndsAPausedSessionToo() {
        session.start("x", 1, 10)
        session.pause()
        now += 60_000
        assertTrue(session.expireIfDue())
        assertFalse(session.snapshot().isLive)
        assertEquals(ControlSession.EndReason.EXPIRED, session.snapshot().endReason)
        assertFalse(session.expireIfDue())
    }

    @Test
    fun actionBudgetEndsTheSessionAfterTheLastAction() {
        session.start("x", 5, 2)
        assertNull(code(ToolKind.ACTION))
        session.consume()
        session.afterAction()
        assertNull(code(ToolKind.ACTION))
        session.consume()
        session.afterAction()
        // The last action ran; the session is over now.
        assertEquals(ControlSession.State.ENDED, session.snapshot().state)
        assertEquals(ControlSession.EndReason.BUDGET, session.snapshot().endReason)
        assertEquals(AutomationError.BUDGET_EXHAUSTED, code(ToolKind.ACTION))
        assertEquals(AutomationError.BUDGET_EXHAUSTED, code(ToolKind.READ))
    }

    @Test
    fun readsDoNotUseTheBudget() {
        session.start("x", 5, 1)
        repeat(20) { assertNull(code(ToolKind.READ)) }
        assertEquals(0, session.snapshot().actionsUsed)
        assertNull(code(ToolKind.ACTION))
    }

    @Test
    fun stopEndsImmediatelyAndMeansNoSession() {
        session.start("x", 5, 10)
        session.stop()
        assertEquals(AutomationError.NO_CONTROL_SESSION, code(ToolKind.ACTION))
        assertEquals(ControlSession.EndReason.STOPPED, session.snapshot().endReason)
        assertNull(session.stop())
    }

    @Test
    fun aNewGrantReplacesTheOldSessionAndResetsTheBudget() {
        session.start("first", 5, 3)
        session.consume()
        session.start("second", 5, 3)
        val snapshot = session.snapshot()
        assertEquals("second", snapshot.reason)
        assertEquals(0, snapshot.actionsUsed)
        assertEquals(ControlSession.State.ACTIVE, snapshot.state)
    }

    @Test
    fun aNewGrantAfterTheEndStartsFresh() {
        session.start("x", 1, 1)
        now += 120_000
        assertEquals(AutomationError.SESSION_EXPIRED, code(ToolKind.READ))
        session.start("y", 5, 5)
        assertNull(code(ToolKind.ACTION))
    }

    @Test
    fun listenerHearsEveryChange() {
        session.start("x", 5, 5)
        session.pause()
        session.resume()
        session.stop()
        assertEquals(
            listOf(
                ControlSession.State.ACTIVE,
                ControlSession.State.PAUSED,
                ControlSession.State.ACTIVE,
                ControlSession.State.ENDED,
            ),
            seen.map { it.state },
        )
    }

    @Test
    fun serviceLossEndsTheSessionWithoutPretendingTheUserStoppedIt() {
        session.start("x", 5, 5)
        session.stop(ControlSession.EndReason.SERVICE_DISABLED)
        assertEquals(ControlSession.EndReason.SERVICE_DISABLED, session.snapshot().endReason)
        assertEquals(AutomationError.NO_CONTROL_SESSION, code(ToolKind.READ))
    }

    @Test
    fun snapshotMapUsesWireNames() {
        session.start("why", 2, 7)
        val map = session.snapshot().toMap()
        assertEquals("active", map["state"])
        assertEquals("why", map["reason"])
        assertEquals(7, map["actions_max"])
        assertNull(map["end_reason"])
    }
}
