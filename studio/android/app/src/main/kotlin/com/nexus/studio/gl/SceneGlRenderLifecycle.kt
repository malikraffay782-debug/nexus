package com.nexus.studio.gl

import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * JVM-testable state and exit latch for one [SceneGlRenderer] render thread.
 *
 * The latch is counted down only after the render loop has released its EGL
 * resources. In particular, it is not tied to `running`: a thread can still be
 * inside `eglSwapBuffers` while `running` is already false.
 */
internal class SceneGlRenderLifecycle {
    internal val running = AtomicBoolean(true)
    private val started = AtomicBoolean(false)
    private val terminated = CountDownLatch(1)

    @Volatile
    internal var ready = false
        private set

    @Volatile
    internal var lastError: String? = null
        private set

    val isTerminated: Boolean
        get() = terminated.count == 0L

    /** Returns false when another thread already started this lifecycle. */
    fun markStarted(): Boolean = started.compareAndSet(false, true)

    /** Ready is a render-thread state, never a request to keep drawing. */
    @Synchronized
    fun markReady() {
        if (running.get() && started.get() && !isTerminated) ready = true
    }

    /** Records setup/cleanup diagnostics without clearing an earlier error. */
    @Synchronized
    fun recordError(message: String) {
        if (lastError == null) lastError = message
    }

    /** Stop future drawing and retain the first failure for `status`. */
    @Synchronized
    fun fail(message: String) {
        running.set(false)
        recordError(message)
        ready = false
    }

    @Synchronized
    fun requestStop() {
        running.set(false)
        ready = false
    }

    /** Called from the render thread's finally block, after releaseGl(). */
    @Synchronized
    fun complete() {
        ready = false
        terminated.countDown()
    }

    /**
     * Wait without a timeout: releasing a Surface before this returns would
     * race a render thread still drawing into it. Interrupts are remembered and
     * restored rather than turning into an early, unsafe release.
     */
    fun awaitCompletion() {
        if (!started.get()) return
        var interrupted = false
        while (true) {
            try {
                terminated.await()
                break
            } catch (_: InterruptedException) {
                interrupted = true
            }
        }
        if (interrupted) Thread.currentThread().interrupt()
    }
}
