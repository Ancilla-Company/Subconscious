package company.ancilla.subconscious.automation

/**
 * The on-device control session: what the user granted (time limit, action budget),
 * and whether it is active, paused or over. Every tool except `capabilities` and
 * `request_control` asks [gate] first.
 *
 * Plain Kotlin with an injected clock, so the state machine is unit tested on the JVM.
 * All methods are safe to call from any thread.
 */
class ControlSession(private val clock: () -> Long = System::currentTimeMillis) {

    enum class State(val wire: String) {
        NONE("none"),
        ACTIVE("active"),
        PAUSED("paused"),
        ENDED("ended"),
    }

    enum class EndReason(val wire: String) {
        STOPPED("stopped"),
        EXPIRED("expired"),
        BUDGET("budget"),
        REPLACED("replaced"),
        SERVICE_DISABLED("service_disabled"),
    }

    sealed class Gate {
        object Allowed : Gate()
        data class Denied(val code: String, val message: String) : Gate()
    }

    data class Snapshot(
        val state: State,
        val reason: String,
        val startedAtMs: Long,
        val expiresAtMs: Long,
        val actionsUsed: Int,
        val actionsMax: Int,
        val endReason: EndReason?,
    ) {
        val isLive: Boolean get() = state == State.ACTIVE || state == State.PAUSED

        fun toMap(): Map<String, Any?> = linkedMapOf(
            "state" to state.wire,
            "reason" to reason,
            "started_at_ms" to startedAtMs,
            "expires_at_ms" to expiresAtMs,
            "actions_used" to actionsUsed,
            "actions_max" to actionsMax,
            "end_reason" to endReason?.wire,
        )
    }

    private val lock = Any()
    private var state = State.NONE
    private var reason = ""
    private var startedAtMs = 0L
    private var expiresAtMs = 0L
    private var actionsUsed = 0
    private var actionsMax = 0
    private var endReason: EndReason? = null

    /** Called (outside the lock) after every change. */
    @Volatile
    var listener: ((Snapshot) -> Unit)? = null

    fun snapshot(): Snapshot = synchronized(lock) { snapshotLocked() }

    private fun snapshotLocked() = Snapshot(
        state, reason, startedAtMs, expiresAtMs, actionsUsed, actionsMax, endReason,
    )

    /** Starts a session the user just granted. Replaces a live one. */
    fun start(reason: String, minutes: Int, maxActions: Int): Snapshot {
        val snapshot = synchronized(lock) {
            val now = clock()
            this.reason = reason
            startedAtMs = now
            expiresAtMs = now + minutes.coerceIn(MIN_MINUTES, MAX_MINUTES) * 60_000L
            actionsUsed = 0
            actionsMax = maxActions.coerceIn(MIN_ACTIONS, MAX_ACTIONS)
            endReason = null
            state = State.ACTIVE
            snapshotLocked()
        }
        listener?.invoke(snapshot)
        return snapshot
    }

    fun pause(): Snapshot? = change {
        if (state != State.ACTIVE) return@change false
        state = State.PAUSED
        true
    }

    fun resume(): Snapshot? = change {
        if (state != State.PAUSED) return@change false
        state = State.ACTIVE
        true
    }

    /** Ends a live session now (the user pressed Stop, or the service went away). */
    fun stop(why: EndReason = EndReason.STOPPED): Snapshot? = change { endLocked(why) }

    /** Ends the session when its time is up. Returns true when it did. */
    fun expireIfDue(): Boolean = change {
        if ((state == State.ACTIVE || state == State.PAUSED) && clock() >= expiresAtMs) {
            endLocked(EndReason.EXPIRED)
        } else {
            false
        }
    } != null

    /** Whether a tool of [kind] may run now. */
    fun gate(kind: ToolKind): Gate {
        if (kind == ToolKind.EXEMPT) return Gate.Allowed
        var denied: Gate.Denied? = null
        change {
            when (state) {
                State.NONE -> {
                    denied = Gate.Denied(
                        AutomationError.NO_CONTROL_SESSION,
                        "No control session. Call request_control and wait for the user to allow it.",
                    )
                    false
                }
                State.ENDED -> {
                    denied = deniedAfterEnd()
                    false
                }
                State.PAUSED -> {
                    denied = Gate.Denied(AutomationError.PAUSED, "The user paused the session.")
                    false
                }
                State.ACTIVE -> {
                    if (clock() >= expiresAtMs) {
                        endLocked(EndReason.EXPIRED)
                        denied = deniedAfterEnd()
                        true
                    } else if (kind == ToolKind.ACTION && actionsUsed >= actionsMax) {
                        endLocked(EndReason.BUDGET)
                        denied = deniedAfterEnd()
                        true
                    } else {
                        false
                    }
                }
            }
        }
        return denied ?: Gate.Allowed
    }

    /** Uses one action of the budget (call after the arguments were accepted). */
    fun consume() {
        change {
            if (state == State.ACTIVE || state == State.PAUSED) actionsUsed += 1
            true
        }
    }

    /** Ends the session when the last action of the budget has run. */
    fun afterAction() {
        change {
            if (state == State.ACTIVE && actionsUsed >= actionsMax) endLocked(EndReason.BUDGET) else false
        }
    }

    private fun deniedAfterEnd(): Gate.Denied = when (endReason) {
        EndReason.EXPIRED -> Gate.Denied(
            AutomationError.SESSION_EXPIRED,
            "The control session ran out of time. Call request_control again.",
        )
        EndReason.BUDGET -> Gate.Denied(
            AutomationError.BUDGET_EXHAUSTED,
            "The action budget of the control session is used up. Call request_control again.",
        )
        else -> Gate.Denied(
            AutomationError.NO_CONTROL_SESSION,
            "The control session has ended. Call request_control and wait for the user to allow it.",
        )
    }

    private fun endLocked(why: EndReason): Boolean {
        if (state != State.ACTIVE && state != State.PAUSED) return false
        state = State.ENDED
        endReason = why
        return true
    }

    /** Runs [block] under the lock; when it reports a change, notifies the listener. */
    private fun change(block: () -> Boolean): Snapshot? {
        val snapshot = synchronized(lock) { if (block()) snapshotLocked() else null }
        if (snapshot != null) listener?.invoke(snapshot)
        return snapshot
    }

    companion object {
        const val MIN_MINUTES = 1
        const val MAX_MINUTES = 60
        const val DEFAULT_MINUTES = 15
        const val MIN_ACTIONS = 1
        const val MAX_ACTIONS = 1000
        const val DEFAULT_ACTIONS = 200
    }
}
