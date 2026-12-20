package com.nexus.runtime

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StopGateTest {
    private var now = 0L
    private fun gate() = StopGate(clockMs = { now }, graceMs = 5_000L)

    @Test
    fun stopDuringRunStaysLatchedUntilRunEnds() {
        val g = gate()
        g.beginRun()
        assertTrue(g.requestStop())
        assertTrue(g.isStopRequested())
        g.endRun()
        assertFalse(g.isStopRequested())
    }

    @Test
    fun stopThenRunAgainIsNotCancelled() {
        val g = gate()
        g.beginRun()
        g.requestStop()
        g.endRun()
        now += 100
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
    }

    @Test
    fun idleStopAfterPreviousRunDoesNotCancelNextRun() {
        val g = gate()
        g.beginRun()
        g.endRun()

        // A late stop (for example, delivered after the prior native run
        // ended but before Dart received its result) must not poison a new run.
        assertFalse(g.requestStop())
        now += 1_000
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
    }

    @Test
    fun idleStopAfterGraceDoesNotCancelLaterRun() {
        val g = gate()
        // Must latch: the previous version used the default latchIfIdle=false,
        // which sets no pending stop, so this test passed without ever
        // exercising the grace-expiry branch of beginRun.
        assertTrue(g.requestStop(latchIfIdle = true))
        now += 5_001
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
    }

    @Test
    fun latchedIdleStopCancelsRunStartedWithinGrace() {
        // The positive latch path: a stop pressed while idle must apply to a
        // run that starts within the grace window - and be consumed by exactly
        // that run (no leakage into the one after it).
        val g = gate()
        assertTrue(g.requestStop(latchIfIdle = true))
        now += 100
        g.beginRun()
        assertTrue(g.isStopRequested())
        g.endRun()
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
    }

    @Test
    fun latchedIdleStopStillAppliesAtExactGraceBoundary() {
        // beginRun uses `now - pending <= graceMs` (inclusive): a run starting
        // exactly graceMs after the latch must still see the stop.
        val g = gate()
        assertTrue(g.requestStop(latchIfIdle = true))
        now += 5_000
        g.beginRun()
        assertTrue(g.isStopRequested())
        g.endRun()
    }

    @Test
    fun doubleStopWhileActiveIsIdempotent() {
        val g = gate()
        g.beginRun()
        assertTrue(g.requestStop())
        assertTrue(g.requestStop())
        assertTrue(g.isStopRequested())
        g.endRun()
        assertFalse(g.isStopRequested())
    }

    @Test
    fun idleStopWithoutLatchLeavesNextRunAlone() {
        val g = gate()
        assertFalse(g.requestStop(latchIfIdle = false))
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
    }
}
