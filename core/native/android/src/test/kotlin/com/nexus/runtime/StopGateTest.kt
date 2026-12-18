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
        g.requestStop()
        now += 5_001
        g.beginRun()
        assertFalse(g.isStopRequested())
        g.endRun()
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
