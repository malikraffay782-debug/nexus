package com.nexus.runtime

class StopGate(
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000L },
    private val graceMs: Long = DEFAULT_GRACE_MS
) {
    private val lock = Any()
    private var runActive = false
    private var pendingStopAt = NO_PENDING

    @Volatile
    private var stopRequested = false

    fun beginRun() {
        synchronized(lock) {
            val pending = pendingStopAt != NO_PENDING &&
                clockMs() - pendingStopAt <= graceMs
            pendingStopAt = NO_PENDING
            stopRequested = pending
            runActive = true
        }
    }

    fun endRun() {
        synchronized(lock) {
            runActive = false
            stopRequested = false
            pendingStopAt = NO_PENDING
        }
    }

    fun requestStop(latchIfIdle: Boolean = false): Boolean {
        synchronized(lock) {
            if (runActive) {
                stopRequested = true
                return true
            }
            if (latchIfIdle) {
                pendingStopAt = clockMs()
                return true
            }
            return false
        }
    }

    fun isStopRequested(): Boolean = stopRequested

    companion object {
        const val DEFAULT_GRACE_MS = 5_000L
        private const val NO_PENDING = Long.MIN_VALUE
    }
}
