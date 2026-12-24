package com.nexus.studio.gl

import android.opengl.EGL14
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Unit tests for the captureFrame pipeline pieces that are pure JVM:
 * row flipping (GL bottom-up -> bitmap top-down), RGBA -> ARGB packing,
 * the encode pipeline seam, and the scheduler that guarantees queued
 * screenshot callers are always answered. Bitmap/GL call sites are
 * intentionally untested here (unmockable in plain JVM unit tests) and
 * are covered by the compile + on-device path instead.
 */
class SceneGlCaptureTest {

    @Test
    fun `highResCaptureFile inserts @2x before the extension`() {
        val out = highResCaptureFile(File("/data/app/cache/scene_captures/scene_1700000000000_3.png"))
        assertEquals("scene_1700000000000_3@2x.png", out.name)
        assertEquals("/data/app/cache/scene_captures", out.parent)
    }

    @Test
    fun `pbufferAttribs pins EGL width height none order`() {
        val attribs = pbufferAttribs(2160, 1200)
        assertArrayEquals(
            intArrayOf(EGL14.EGL_WIDTH, 2160, EGL14.EGL_HEIGHT, 1200, EGL14.EGL_NONE),
            attribs,
        )
    }


    // --- flipRgbaRows ----------------------------------------------------

    @Test
    fun flipReversesRowOrderKeepsBytes() {
        // 2x3 pixels: rows tagged 1,2,3 (GL bottom-up order).
        val src = byteArrayOf(
            11, 12, 13, 14, 15, 16, 17, 18,   // row y=0 (bottom)
            21, 22, 23, 24, 25, 26, 27, 28,   // row y=1
            31, 32, 33, 34, 35, 36, 37, 38,   // row y=2 (top)
        )
        val flipped = flipRgbaRows(src, width = 2, height = 3)
        val expected = byteArrayOf(
            31, 32, 33, 34, 35, 36, 37, 38,
            21, 22, 23, 24, 25, 26, 27, 28,
            11, 12, 13, 14, 15, 16, 17, 18,
        )
        assertArrayEquals(expected, flipped)
        // Source must be untouched (shared buffer would corrupt retries).
        assertEquals(11, src[0].toInt())
        assertEquals(31, src[16].toInt())
    }

    @Test
    fun flipSingleRowIsIdentity() {
        val src = byteArrayOf(9, 8, 7, 6, 5, 4, 3, 2)
        assertArrayEquals(src, flipRgbaRows(src, width = 2, height = 1))
    }

    @Test
    fun flipRejectsSizeMismatch() {
        assertThrows(IllegalArgumentException::class.java) {
            flipRgbaRows(ByteArray(7), width = 2, height = 1)
        }
        assertThrows(IllegalArgumentException::class.java) {
            flipRgbaRows(ByteArray(8), width = 0, height = 2)
        }
    }

    // --- rgbaToArgbPixels ------------------------------------------------

    @Test
    fun rgbaPacksIntoArgbInt() {
        // One pixel: r=0x11 g=0x22 b=0x33 a=0x44 -> 0x44112233.
        val pixels = rgbaToArgbPixels(byteArrayOf(0x11, 0x22, 0x33, 0x44))
        assertEquals(1, pixels.size)
        assertEquals(0x44112233, pixels[0])
    }

    @Test
    fun rgbaPackingPreservesPerPixelOrder() {
        val pixels = rgbaToArgbPixels(
            byteArrayOf(
                0xFF.toByte(), 0x00, 0x00, 0xFF.toByte(), // opaque red
                0x00, 0x00, 0xFF.toByte(), 0xFF.toByte(), // opaque blue
            )
        )
        assertEquals(2, pixels.size)
        assertEquals(0xFFFF0000.toInt(), pixels[0])
        assertEquals(0xFF0000FF.toInt(), pixels[1])
    }

    // --- encodeCapture ---------------------------------------------------

    @Test
    fun encodeCallsEncoderWithFlippedTopDownPixelsAndReturnsPath() {
        // 1x2: GL bottom row = red, top row = blue.
        val rgba = byteArrayOf(
            0xFF.toByte(), 0x00, 0x00, 0xFF.toByte(),
            0x00, 0x00, 0xFF.toByte(), 0xFF.toByte(),
        )
        val target = File(System.getProperty("java.io.tmpdir"), "cap-test-1.png")
        var seenPixels: IntArray? = null
        var seenSize: Pair<Int, Int>? = null
        val path = encodeCapture(rgba, 1, 2, target) { pixels, w, h, file ->
            seenPixels = pixels
            seenSize = w to h
            file.writeBytes(byteArrayOf(1)) // pretend PNG
            true
        }

        assertEquals(target.absolutePath, path)
        assertEquals(1 to 2, seenSize)
        // Top-down order for the encoder: blue (top) first, then red.
        assertEquals(0xFF0000FF.toInt(), seenPixels!![0])
        assertEquals(0xFFFF0000.toInt(), seenPixels!![1])
    }

    @Test
    fun encodeReturnsNullWhenEncoderRefuses() {
        val target = File(System.getProperty("java.io.tmpdir"), "cap-test-2.png")
        val path = encodeCapture(ByteArray(4), 1, 1, target) { _, _, _, _ -> false }
        assertNull(path)
    }

    @Test
    fun encodeReturnsNullWhenEncoderThrows() {
        val target = File(System.getProperty("java.io.tmpdir"), "cap-test-3.png")
        val path = encodeCapture(ByteArray(4), 1, 1, target) { _, _, _, _ ->
            throw IllegalStateException("disk gone")
        }
        assertNull(path)
    }

    @Test
    fun encodeReturnsNullOnPixelBufferSizeMismatch() {
        val target = File(System.getProperty("java.io.tmpdir"), "cap-test-4.png")
        var called = false
        val path = encodeCapture(ByteArray(5), 1, 1, target) { _, _, _, _ ->
            called = true
            true
        }
        assertNull(path)
        assertFalse("encoder must not run on a bad buffer", called)
    }

    // --- CaptureScheduler ------------------------------------------------

    @Test
    fun schedulerDrainsInFifoOrder() {
        val scheduler = CaptureScheduler()
        val order = mutableListOf<String>()
        scheduler.enqueue(request("a.png") { _, _ -> order.add("a") })
        scheduler.enqueue(request("b.png") { _, _ -> order.add("b") })
        scheduler.enqueue(request("c.png") { _, _ -> order.add("c") })

        assertTrue(scheduler.hasPending())
        // serviceCaptures-style drain: each job completes as it is polled.
        while (true) {
            val job = scheduler.poll() ?: break
            job.onFinished("ok", null)
        }
        assertEquals(listOf("a", "b", "c"), order)
        assertFalse(scheduler.hasPending())
        assertNull(scheduler.poll())
    }

    @Test
    fun schedulerFailAllAnswersEveryQueuedCaller() {
        val scheduler = CaptureScheduler()
        val outcomes = mutableListOf<Pair<String?, String?>>()
        scheduler.enqueue(request("a.png") { p, e -> outcomes.add(p to e) })
        scheduler.enqueue(request("b.png") { p, e -> outcomes.add(p to e) })

        scheduler.failAll("Scene renderer stopped")

        assertEquals(2, outcomes.size)
        for ((path, error) in outcomes) {
            assertNull(path)
            assertEquals("Scene renderer stopped", error)
        }
        assertFalse(scheduler.hasPending())
    }

    private fun request(name: String, onFinished: (String?, String?) -> Unit) =
        CaptureRequest(File(name), onFinished)
}
