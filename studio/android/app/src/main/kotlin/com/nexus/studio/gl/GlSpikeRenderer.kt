package com.nexus.studio.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.GLES20
import android.opengl.Matrix
import android.os.SystemClock
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * GL spike: one rotating, vertex-coloured cube drawn with OpenGL ES 2.0 into a
 * Flutter-owned [Surface] (SurfaceTexture -> Flutter `Texture` widget).
 *
 * This is a rendering surface only. It is NOT part of the proot runtime; the
 * proot/Python side never touches the GPU (see README architecture rule).
 *
 * Low-end (2 GB) design choices:
 *  - small fixed texture size, chosen by the caller (default 512x512)
 *  - frame loop capped at ~30 fps (saves GPU, battery, thermals)
 *  - one VBO + one IBO uploaded once; no per-frame allocation
 *  - matrices live in pre-allocated arrays
 *  - RGBA8888 + 16-bit depth (RGB565 is a possible later optimisation)
 *
 * Remember for the real pipeline: this spike uses the standard OpenGL camera
 * (looks down -Z). The Dart scene uses look +Z / clip w = +depth, so a real
 * mesh path must convert that convention once, not per vertex.
 */
class GlSpikeRenderer(
    private val surface: Surface,
    private val width: Int,
    private val height: Int,
) : Thread("nexus-gl-spike") {

    @Volatile private var running = true
    @Volatile private var paused = false

    @Volatile var frames: Long = 0L
        private set

    @Volatile var fps: Float = 0f
        private set

    @Volatile var glRenderer: String = ""
        private set

    @Volatile var error: String? = null
        private set

    private var program = 0
    private var uMvp = -1
    private var aPos = -1
    private var aColor = -1
    private var vbo = 0
    private var ibo = 0

    private val proj = FloatArray(16)
    private val view = FloatArray(16)
    private val model = FloatArray(16)
    private val tmp = FloatArray(16)
    private val mvp = FloatArray(16)

    // Named *Loop: this class IS a Thread, and Thread already declares pause()/
    // resume() (deprecated), so a plain `fun resume()` fails to compile with
    // "'resume' hides member of supertype 'Thread'". The channel method names
    // stay "pause"/"resume" (see GlSpikePlugin) — only the Kotlin API changes.
    fun pauseLoop() {
        paused = true
    }

    fun resumeLoop() {
        paused = false
    }

    /**
     * Ask the render thread to stop and wait, bounded, for it to exit.
     *
     * Returns true once the thread is dead so the caller can safely release
     * the Surface — releasing it while the thread is still alive races a
     * producer that may be inside eglSwapBuffers (the hazard SceneGlPlugin
     * avoids by waiting for its completion latch). Both sleeps are
     * interruptible, so only a wedged native EGL call can outlive this
     * bound; unlike SceneGl's latch we never wait forever here, because the
     * spike must not ANR the platform thread. Interrupts are remembered and
     * restored, mirroring SceneGlRenderLifecycle.awaitCompletion.
     */
    fun shutdown(): Boolean {
        running = false
        paused = false
        interrupt()
        val deadline = System.currentTimeMillis() + SHUTDOWN_WAIT_MS
        var interrupted = false
        while (isAlive) {
            val remaining = deadline - System.currentTimeMillis()
            if (remaining <= 0) break
            try {
                join(remaining)
            } catch (_: InterruptedException) {
                interrupted = true
            }
        }
        if (interrupted) Thread.currentThread().interrupt()
        return !isAlive
    }

    override fun run() {
        var display = EGL14.EGL_NO_DISPLAY
        var context = EGL14.EGL_NO_CONTEXT
        var eglSurface = EGL14.EGL_NO_SURFACE
        try {
            display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
            check(display != EGL14.EGL_NO_DISPLAY) { "no EGL display" }
            val ver = IntArray(2)
            check(EGL14.eglInitialize(display, ver, 0, ver, 1)) { "eglInitialize failed" }

            val cfgAttrs = intArrayOf(
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_DEPTH_SIZE, 16,
                EGL14.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val num = IntArray(1)
            val okCfg = EGL14.eglChooseConfig(display, cfgAttrs, 0, configs, 0, 1, num, 0)
            check(okCfg && num[0] > 0 && configs[0] != null) { "no suitable EGL config" }
            val config = configs[0]!!

            val ctxAttrs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
            context = EGL14.eglCreateContext(display, config, EGL14.EGL_NO_CONTEXT, ctxAttrs, 0)
            check(context != EGL14.EGL_NO_CONTEXT) { "eglCreateContext failed" }

            val surfAttrs = intArrayOf(EGL14.EGL_NONE)
            eglSurface = EGL14.eglCreateWindowSurface(display, config, surface, surfAttrs, 0)
            check(eglSurface != EGL14.EGL_NO_SURFACE) { "eglCreateWindowSurface failed" }
            check(EGL14.eglMakeCurrent(display, eglSurface, eglSurface, context)) {
                "eglMakeCurrent failed"
            }

            glRenderer = GLES20.glGetString(GLES20.GL_RENDERER) ?: "unknown"
            setupGl()
            renderLoop(display, eglSurface)
        } catch (e: InterruptedException) {
            // normal shutdown
        } catch (t: Throwable) {
            error = t.message ?: t.javaClass.simpleName
            Log.e(TAG, "GL spike failed", t)
        } finally {
            if (display != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(
                    display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT,
                )
                if (eglSurface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, eglSurface)
                if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
                EGL14.eglTerminate(display)
            }
        }
    }

    private fun renderLoop(display: android.opengl.EGLDisplay, eglSurface: android.opengl.EGLSurface) {
        GLES20.glViewport(0, 0, width, height)
        var fpsStart = SystemClock.uptimeMillis()
        var fpsCount = 0
        while (running) {
            if (paused) {
                try {
                    Thread.sleep(200)
                } catch (_: InterruptedException) {
                    break
                }
                continue
            }
            val t0 = SystemClock.uptimeMillis()
            drawFrame(t0)
            if (!EGL14.eglSwapBuffers(display, eglSurface)) {
                error = "eglSwapBuffers failed (0x" + Integer.toHexString(EGL14.eglGetError()) + ")"
                return
            }
            frames++
            fpsCount++
            val now = SystemClock.uptimeMillis()
            if (now - fpsStart >= 1000L) {
                fps = fpsCount * 1000f / (now - fpsStart)
                fpsCount = 0
                fpsStart = now
            }
            val sleepMs = FRAME_MS - (now - t0)
            if (sleepMs > 0) Thread.sleep(sleepMs)
        }
    }

    private fun setupGl() {
        val vs = compile(
            GLES20.GL_VERTEX_SHADER,
            "uniform mat4 uMvp;" +
                "attribute vec3 aPos;" +
                "attribute vec3 aColor;" +
                "varying vec3 vColor;" +
                "void main(){ vColor = aColor; gl_Position = uMvp * vec4(aPos, 1.0); }",
        )
        val fs = compile(
            GLES20.GL_FRAGMENT_SHADER,
            "precision mediump float;" +
                "varying vec3 vColor;" +
                "void main(){ gl_FragColor = vec4(vColor, 1.0); }",
        )
        program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vs)
        GLES20.glAttachShader(program, fs)
        GLES20.glLinkProgram(program)
        val linked = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0)
        check(linked[0] == GLES20.GL_TRUE) { "link: " + GLES20.glGetProgramInfoLog(program) }
        GLES20.glDeleteShader(vs)
        GLES20.glDeleteShader(fs)

        uMvp = GLES20.glGetUniformLocation(program, "uMvp")
        aPos = GLES20.glGetAttribLocation(program, "aPos")
        aColor = GLES20.glGetAttribLocation(program, "aColor")

        // 6 faces x 4 corners, interleaved (x,y,z,r,g,b). Corners are CCW seen from outside.
        val verts = FloatArray(6 * 4 * 6)
        var o = 0
        for (f in 0 until 6) {
            val c = FACE_COLORS[f]
            for (v in 0 until 4) {
                verts[o++] = FACES[f][v * 3]
                verts[o++] = FACES[f][v * 3 + 1]
                verts[o++] = FACES[f][v * 3 + 2]
                verts[o++] = c[0]
                verts[o++] = c[1]
                verts[o++] = c[2]
            }
        }
        val idx = ShortArray(36)
        for (f in 0 until 6) {
            val b = (f * 4).toShort()
            val i = f * 6
            idx[i] = b
            idx[i + 1] = (b + 1).toShort()
            idx[i + 2] = (b + 2).toShort()
            idx[i + 3] = b
            idx[i + 4] = (b + 2).toShort()
            idx[i + 5] = (b + 3).toShort()
        }

        val vb = ByteBuffer.allocateDirect(verts.size * 4).order(ByteOrder.nativeOrder())
        vb.asFloatBuffer().put(verts)
        val ib = ByteBuffer.allocateDirect(idx.size * 2).order(ByteOrder.nativeOrder())
        ib.asShortBuffer().put(idx)

        val bufs = IntArray(2)
        GLES20.glGenBuffers(2, bufs, 0)
        vbo = bufs[0]
        ibo = bufs[1]
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, verts.size * 4, vb, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, idx.size * 2, ib, GLES20.GL_STATIC_DRAW)

        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        GLES20.glEnable(GLES20.GL_CULL_FACE)
        GLES20.glClearColor(0.04f, 0.04f, 0.07f, 1f)

        val aspect = width.toFloat() / height.toFloat()
        Matrix.perspectiveM(proj, 0, 45f, aspect, 0.1f, 20f)
        Matrix.setLookAtM(view, 0, 0f, 1.4f, 5.5f, 0f, 0f, 0f, 0f, 1f, 0f)
    }

    private fun drawFrame(nowMs: Long) {
        val angle = (nowMs % 8000L) / 8000f * 360f
        Matrix.setIdentityM(model, 0)
        Matrix.rotateM(model, 0, angle, 0.3f, 1f, 0.2f)
        Matrix.multiplyMM(tmp, 0, view, 0, model, 0)
        Matrix.multiplyMM(mvp, 0, proj, 0, tmp, 0)

        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
        GLES20.glUseProgram(program)
        GLES20.glUniformMatrix4fv(uMvp, 1, false, mvp, 0)

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, vbo)
        GLES20.glEnableVertexAttribArray(aPos)
        GLES20.glVertexAttribPointer(aPos, 3, GLES20.GL_FLOAT, false, STRIDE, 0)
        GLES20.glEnableVertexAttribArray(aColor)
        GLES20.glVertexAttribPointer(aColor, 3, GLES20.GL_FLOAT, false, STRIDE, 12)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ibo)
        GLES20.glDrawElements(GLES20.GL_TRIANGLES, 36, GLES20.GL_UNSIGNED_SHORT, 0)
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type)
        GLES20.glShaderSource(s, src)
        GLES20.glCompileShader(s)
        val ok = IntArray(1)
        GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0)
        check(ok[0] == GLES20.GL_TRUE) { "shader: " + GLES20.glGetShaderInfoLog(s) }
        return s
    }

    private companion object {
        const val TAG = "NexusGlSpike"
        const val FRAME_MS = 33L // ~30 fps cap
        const val STRIDE = 6 * 4

        /** Bounded shutdown wait: healthy threads exit within one frame of interrupt(). */
        const val SHUTDOWN_WAIT_MS = 500L

        val FACE_COLORS = arrayOf(
            floatArrayOf(0.90f, 0.30f, 0.30f),
            floatArrayOf(0.30f, 0.80f, 0.40f),
            floatArrayOf(0.30f, 0.50f, 0.95f),
            floatArrayOf(0.95f, 0.85f, 0.30f),
            floatArrayOf(0.75f, 0.40f, 0.90f),
            floatArrayOf(0.30f, 0.85f, 0.85f),
        )

        // +X, -X, +Y, -Y, +Z, -Z (4 corners each, CCW from outside)
        val FACES = arrayOf(
            floatArrayOf(1f, -1f, -1f, 1f, 1f, -1f, 1f, 1f, 1f, 1f, -1f, 1f),
            floatArrayOf(-1f, -1f, 1f, -1f, 1f, 1f, -1f, 1f, -1f, -1f, -1f, -1f),
            floatArrayOf(-1f, 1f, -1f, -1f, 1f, 1f, 1f, 1f, 1f, 1f, 1f, -1f),
            floatArrayOf(-1f, -1f, 1f, -1f, -1f, -1f, 1f, -1f, -1f, 1f, -1f, 1f),
            floatArrayOf(-1f, -1f, 1f, 1f, -1f, 1f, 1f, 1f, 1f, -1f, 1f, 1f),
            floatArrayOf(1f, -1f, -1f, -1f, -1f, -1f, -1f, 1f, -1f, 1f, 1f, -1f),
        )
    }
}
