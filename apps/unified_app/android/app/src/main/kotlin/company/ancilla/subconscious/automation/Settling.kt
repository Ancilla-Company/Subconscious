package company.ancilla.subconscious.automation

import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Counts window-content changes so an action can wait for "the UI settled": the next
 * change event, or the timeout, whichever comes first.
 */
class ChangeSignal(private val nanoTime: () -> Long = System::nanoTime) {
    private val lock = ReentrantLock()
    private val changed = lock.newCondition()
    private var version = 0L
    private var lastChangeNanos = 0L

    /** Called for every window-content-changed (or window-state / windows) event. */
    fun bump() {
        lock.withLock {
            version += 1
            lastChangeNanos = nanoTime()
            changed.signalAll()
        }
    }

    fun version(): Long = lock.withLock { version }

    /**
     * Waits until the version moves past [since], then until no further change arrived for
     * [quietMs] (so a screen that updates in a burst is read after the burst), but never longer
     * than [timeoutMs] overall. Returns true when a change was seen.
     */
    fun awaitSettled(since: Long, timeoutMs: Long, quietMs: Long = 120): Boolean {
        val deadline = nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        lock.withLock {
            while (version == since) {
                val remaining = deadline - nanoTime()
                if (remaining <= 0) return false
                changed.awaitNanos(remaining)
            }
            // A change arrived: let a burst of follow-up changes finish.
            while (true) {
                val quietLeft = lastChangeNanos + TimeUnit.MILLISECONDS.toNanos(quietMs) - nanoTime()
                val remaining = deadline - nanoTime()
                if (quietLeft <= 0 || remaining <= 0) return true
                changed.awaitNanos(minOf(quietLeft, remaining))
            }
        }
    }

    companion object {
        /** The contract: wait for the next change event or about 700 ms. */
        const val SETTLE_TIMEOUT_MS = 700L
    }
}

/** Where the `scroll` and `swipe` gestures go when no node action can do the job. */
object ScrollPlanner {
    /** A line from (x1, y1) to (x2, y2) in screen pixels. */
    data class Swipe(val x1: Int, val y1: Int, val x2: Int, val y2: Int)

    /**
     * A swipe across the middle of the area that scrolls its content in [direction]. Scrolling
     * "down" shows what is below, so the finger moves up; the swipe covers the middle 60%.
     */
    fun swipeFor(direction: ScrollDirection, left: Int, top: Int, right: Int, bottom: Int): Swipe {
        val cx = (left + right) / 2
        val cy = (top + bottom) / 2
        val dx = ((right - left) * 0.3).toInt()
        val dy = ((bottom - top) * 0.3).toInt()
        return when (direction) {
            ScrollDirection.DOWN -> Swipe(cx, cy + dy, cx, cy - dy)
            ScrollDirection.UP -> Swipe(cx, cy - dy, cx, cy + dy)
            ScrollDirection.RIGHT -> Swipe(cx + dx, cy, cx - dx, cy)
            ScrollDirection.LEFT -> Swipe(cx - dx, cy, cx + dx, cy)
        }
    }
}

/** Text entry arithmetic, kept out of the Android code so it can be tested. */
object TextEdit {
    /**
     * The new text of a field. With [replace] the whole text becomes [typed]; otherwise [typed]
     * goes where the cursor (or selection) is, or at the end when there is none.
     * [showingHint] means the current text is only the field's placeholder.
     */
    fun result(current: String?, selStart: Int, selEnd: Int, typed: String, replace: Boolean, showingHint: Boolean): String {
        if (replace || showingHint || current.isNullOrEmpty()) return typed
        val start = if (selStart in 0..current.length) selStart else current.length
        val end = if (selEnd in start..current.length) selEnd else start
        return current.substring(0, start) + typed + current.substring(end)
    }
}

/** Screenshot sizing and the text shown in the island. */
object ImageSizing {
    /** The size that fits the longest edge into [maxEdge] without enlarging. */
    fun fit(width: Int, height: Int, maxEdge: Int): Pair<Int, Int> {
        if (width <= 0 || height <= 0) return 1 to 1
        val longest = maxOf(width, height)
        if (longest <= maxEdge) return width to height
        val scale = maxEdge.toDouble() / longest
        return maxOf(1, Math.round(width * scale).toInt()) to maxOf(1, Math.round(height * scale).toInt())
    }

    /** The largest decoded size of one media part (contract section 1). */
    const val MAX_PART_BYTES = 3 * 1024 * 1024
    const val DEFAULT_MAX_EDGE = 1568
    const val MIN_MAX_EDGE = 64
}
