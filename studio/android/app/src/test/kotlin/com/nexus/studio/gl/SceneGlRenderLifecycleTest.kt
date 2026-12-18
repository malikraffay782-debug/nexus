package com.nexus.studio.gl

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SceneGlRenderLifecycleTest {
    @Test
    fun completionWaitsForDrawingAndFailureClearsReady() {
        val lifecycle = SceneGlRenderLifecycle()
        assertTrue(lifecycle.markStarted())
        lifecycle.markReady()
        assertTrue(lifecycle.ready)

        val drawing = CountDownLatch(1)
        val finishDrawing = CountDownLatch(1)
        val disposeReturned = CountDownLatch(1)
        val renderThread = Thread {
            drawing.countDown()
            try {
                // Models an uninterruptible native eglSwapBuffers call.
                finishDrawing.await()
            } catch (_: InterruptedException) {
                // The test deliberately does not interrupt this thread.
            }
            lifecycle.fail("eglSwapBuffers failed")
            lifecycle.complete()
        }
        val disposeThread = Thread {
            lifecycle.requestStop()
            lifecycle.awaitCompletion()
            disposeReturned.countDown()
        }

        try {
            renderThread.start()
            assertTrue(drawing.await(2, TimeUnit.SECONDS))
            disposeThread.start()
            assertFalse(
                "dispose must not finish while the render thread is drawing",
                disposeReturned.await(100, TimeUnit.MILLISECONDS)
            )
            assertFalse(lifecycle.isTerminated)

            finishDrawing.countDown()
            assertTrue(disposeReturned.await(2, TimeUnit.SECONDS))
            renderThread.join(2000)
            disposeThread.join(2000)
            assertTrue(lifecycle.isTerminated)
            assertFalse(lifecycle.ready)
            assertEquals("eglSwapBuffers failed", lifecycle.lastError)
        } finally {
            finishDrawing.countDown()
            lifecycle.complete()
            renderThread.join(2000)
            disposeThread.join(2000)
        }
    }

    @Test
    fun laterFailureClearsReadyAndStopsDrawing() {
        val lifecycle = SceneGlRenderLifecycle()
        assertTrue(lifecycle.markStarted())
        lifecycle.markReady()
        assertTrue(lifecycle.ready)

        lifecycle.fail("render loop failed")

        assertFalse(lifecycle.ready)
        assertFalse(lifecycle.running.get())
        assertEquals("render loop failed", lifecycle.lastError)
        lifecycle.markReady()
        assertFalse(lifecycle.ready)
        lifecycle.complete()
    }

    @Test
    fun stoppedRendererCannotBecomeReadyAgain() {
        val lifecycle = SceneGlRenderLifecycle()
        assertTrue(lifecycle.markStarted())
        lifecycle.markReady()
        lifecycle.requestStop()
        lifecycle.markReady()
        assertFalse(lifecycle.ready)

        lifecycle.fail("later render failure")
        assertFalse(lifecycle.ready)
        assertEquals("later render failure", lifecycle.lastError)
        lifecycle.complete()
        lifecycle.complete() // idempotent for repeated dispose calls
        assertTrue(lifecycle.isTerminated)
    }
}
