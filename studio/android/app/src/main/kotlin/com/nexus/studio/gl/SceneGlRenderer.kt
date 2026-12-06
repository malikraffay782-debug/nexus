package com.nexus.studio.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.opengl.Matrix
import android.view.Surface
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

data class GlNodeInstance(
    val id: String,
    val meshId: String,
    val x: Float,
    val y: Float,
    val z: Float,
    val sx: Float,
    val sy: Float,
    val sz: Float,
    val rx: Float,
    val ry: Float,
    val rz: Float,
    val r: Float,
    val g: Float,
    val b: Float,
    val a: Float
)

data class GlCameraState(
    val x: Float = 0f,
    val y: Float = 0f,
    val z: Float = -6f,
    val fovDeg: Float = 55f,
    val near: Float = 0.1f,
    val far: Float = 100f
)

data class GlSceneSnapshot(
    val camera: GlCameraState = GlCameraState(),
    val nodes: List<GlNodeInstance> = emptyList()
)

private class GpuMesh(
    val vboId: Int,
    val iboId: Int,
    val indexCount: Int
)

class SceneGlRenderer(
    private val surface: Surface,
    private val width: Int,
    private val height: Int
) {
    companion object {
        // Hard caps for 2 GB low-end Android devices
        const val MAX_CACHED_MESHES = 16
        const val MAX_VERTICES_PER_MESH = 2048
        const val MAX_INDICES_PER_MESH = 4096
        const val MAX_NODES_PER_FRAME = 128
        private const val TARGET_FRAME_MS = 33L // ~30 fps cap

        private const val VERTEX_SHADER = """
            uniform mat4 uMvp;
            attribute vec3 aPos;
            void main() {
                gl_Position = uMvp * vec4(aPos, 1.0);
            }
        """

        private const val FRAGMENT_SHADER = """
            precision mediump float;
            uniform vec4 uColor;
            void main() {
                gl_FragColor = uColor;
            }
        """
    }

    private val running = AtomicBoolean(true)
    private val snapshotRef = AtomicReference(GlSceneSnapshot())
    private val glTasks = ConcurrentLinkedQueue<Runnable>()
    private val meshCache = LinkedHashMap<String, GpuMesh>(16, 0.75f, true)

    // Pre-allocated matrices (no per-frame allocation, no multiplyMM aliasing)
    private val projMatrix = FloatArray(16)
    private val viewMatrix = FloatArray(16)
    private val tempMatrix = FloatArray(16)
    private val vpMatrix = FloatArray(16)
    private val modelMatrix = FloatArray(16)
    private val mvpMatrix = FloatArray(16)
    private val zFlipMatrix = FloatArray(16)

    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var program = 0
    private var uMvpLoc = -1
    private var uColorLoc = -1
    private var aPosLoc = -1

    private var thread: Thread? = null

    fun start() {
        // Convert Nexus +Z forward convention -> OpenGL -Z convention once
        Matrix.setIdentityM(zFlipMatrix, 0)
        zFlipMatrix[10] = -1f

        thread = Thread({ runLoop() }, "nexus-scene-gl").apply { start() }
    }

    fun updateScene(snapshot: GlSceneSnapshot) {
        val capped = if (snapshot.nodes.size > MAX_NODES_PER_FRAME) {
            snapshot.copy(nodes = snapshot.nodes.subList(0, MAX_NODES_PER_FRAME))
        } else {
            snapshot
        }
        snapshotRef.set(capped)
    }

    fun queueMeshUpload(meshId: String, vertices: FloatArray, indices: ShortArray) {
        if (vertices.isEmpty() || indices.isEmpty()) return
        if (vertices.size / 3 > MAX_VERTICES_PER_MESH || indices.size > MAX_INDICES_PER_MESH) {
            return
        }
        // Reject malformed meshes before they reach the GPU (bad indices can crash drivers).
        if (vertices.size % 3 != 0 || indices.size % 3 != 0) return
        val vertexCount = vertices.size / 3
        for (i in indices.indices) {
            if ((indices[i].toInt() and 0xFFFF) >= vertexCount) return
        }
        glTasks.add(Runnable { uploadMeshInternal(meshId, vertices, indices) })
    }

    fun queueUnloadUnused(activeMeshIds: Set<String>) {
        glTasks.add(Runnable {
            val it = meshCache.entries.iterator()
            while (it.hasNext()) {
                val entry = it.next()
                if (entry.key !in activeMeshIds && !isBuiltin(entry.key)) {
                    deleteGpuMesh(entry.value)
                    it.remove()
                }
            }
        })
    }

    fun dispose() {
        running.set(false)
        thread?.join(1000)
        thread = null
    }

    private fun runLoop() {
        if (!initEgl()) return
        initShaders()
        uploadBuiltinMeshes()

        while (running.get()) {
            val startMs = System.currentTimeMillis()
            while (true) {
                val task = glTasks.poll() ?: break
                task.run()
            }
            drawFrame()
            EGL14.eglSwapBuffers(eglDisplay, eglSurface)

            val elapsed = System.currentTimeMillis() - startMs
            val sleepMs = TARGET_FRAME_MS - elapsed
            if (sleepMs > 0) {
                try {
                    Thread.sleep(sleepMs)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }

        releaseGl()
    }

    private fun initEgl(): Boolean {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) return false
        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) return false

        val configAttribs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_DEPTH_SIZE, 16,
            EGL14.EGL_NONE
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numConfigs = IntArray(1)
        if (!EGL14.eglChooseConfig(eglDisplay, configAttribs, 0, configs, 0, 1, numConfigs, 0)) {
            return false
        }
        val config = configs[0] ?: return false

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(eglDisplay, config, EGL14.EGL_NO_CONTEXT, ctxAttribs, 0)
        val surfAttribs = intArrayOf(EGL14.EGL_NONE)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, config, surface, surfAttribs, 0)
        return EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
    }

    private fun initShaders() {
        val vs = compileShader(GLES20.GL_VERTEX_SHADER, VERTEX_SHADER)
        val fs = compileShader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT_SHADER)
        program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vs)
        GLES20.glAttachShader(program, fs)
        GLES20.glLinkProgram(program)
        GLES20.glDeleteShader(vs)
        GLES20.glDeleteShader(fs)

        uMvpLoc = GLES20.glGetUniformLocation(program, "uMvp")
        uColorLoc = GLES20.glGetUniformLocation(program, "uColor")
        aPosLoc = GLES20.glGetAttribLocation(program, "aPos")

        GLES20.glViewport(0, 0, width, height)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
    }

    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES20.glCreateShader(type)
        GLES20.glShaderSource(shader, src)
        GLES20.glCompileShader(shader)
        return shader
    }

    private fun drawFrame() {
        GLES20.glClearColor(0.05f, 0.06f, 0.09f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
        GLES20.glUseProgram(program)
        GLES20.glEnableVertexAttribArray(aPosLoc)

        val snap = snapshotRef.get()
        val cam = snap.camera
        val aspect = width.toFloat() / height.coerceAtLeast(1).toFloat()
        val safeNear = cam.near.coerceAtLeast(0.05f)
        val safeFar = cam.far.coerceAtLeast(safeNear + 1f)

        Matrix.perspectiveM(projMatrix, 0, cam.fovDeg.coerceIn(20f, 110f), aspect, safeNear, safeFar)

        // Correct look-at for Nexus +Z forward + zFlipMatrix.
        // Default cam.z = -6 means we place eye at +6 in GL space after flip.
        val eyeZ = -cam.z
        Matrix.setLookAtM(
            viewMatrix, 0,
            cam.x, cam.y, eyeZ,
            cam.x, cam.y, eyeZ - 1f,
            0f, 1f, 0f
        )

        // Apply +Z -> GL conversion once in VP matrix using separate tempMatrix
        Matrix.multiplyMM(tempMatrix, 0, viewMatrix, 0, zFlipMatrix, 0)
        Matrix.multiplyMM(vpMatrix, 0, projMatrix, 0, tempMatrix, 0)

        for (node in snap.nodes) {
            val mesh = meshCache[node.meshId] ?: meshCache["crate"] ?: continue

            Matrix.setIdentityM(modelMatrix, 0)
            Matrix.translateM(modelMatrix, 0, node.x, node.y, node.z)
            if (node.rz != 0f) Matrix.rotateM(modelMatrix, 0, node.rz, 0f, 0f, 1f)
            if (node.ry != 0f) Matrix.rotateM(modelMatrix, 0, node.ry, 0f, 1f, 0f)
            if (node.rx != 0f) Matrix.rotateM(modelMatrix, 0, node.rx, 1f, 0f, 0f)
            Matrix.scaleM(modelMatrix, 0, node.sx, node.sy, node.sz)
            Matrix.multiplyMM(mvpMatrix, 0, vpMatrix, 0, modelMatrix, 0)

            GLES20.glUniformMatrix4fv(uMvpLoc, 1, false, mvpMatrix, 0)
            GLES20.glUniform4f(uColorLoc, node.r, node.g, node.b, node.a)

            GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, mesh.vboId)
            GLES20.glVertexAttribPointer(aPosLoc, 3, GLES20.GL_FLOAT, false, 12, 0)
            GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, mesh.iboId)
            GLES20.glDrawElements(GLES20.GL_TRIANGLES, mesh.indexCount, GLES20.GL_UNSIGNED_SHORT, 0)
        }

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)
        GLES20.glDisableVertexAttribArray(aPosLoc)
    }

    private fun uploadMeshInternal(meshId: String, vertices: FloatArray, indices: ShortArray) {
        meshCache.remove(meshId)?.let { deleteGpuMesh(it) }

        while (meshCache.size >= MAX_CACHED_MESHES) {
            val eldest = meshCache.entries.firstOrNull { !isBuiltin(it.key) } ?: break
            deleteGpuMesh(eldest.value)
            meshCache.remove(eldest.key)
        }

        val vboBuf = ByteBuffer.allocateDirect(vertices.size * 4)
            .order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
                put(vertices)
                position(0)
            }
        val iboBuf = ByteBuffer.allocateDirect(indices.size * 2)
            .order(ByteOrder.nativeOrder()).asShortBuffer().apply {
                put(indices)
                position(0)
            }

        val ids = IntArray(2)
        GLES20.glGenBuffers(2, ids, 0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, ids[0])
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, vertices.size * 4, vboBuf, GLES20.GL_STATIC_DRAW)

        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, ids[1])
        GLES20.glBufferData(GLES20.GL_ELEMENT_ARRAY_BUFFER, indices.size * 2, iboBuf, GLES20.GL_STATIC_DRAW)

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glBindBuffer(GLES20.GL_ELEMENT_ARRAY_BUFFER, 0)

        meshCache[meshId] = GpuMesh(ids[0], ids[1], indices.size)
    }

    private fun uploadBuiltinMeshes() {
        val cubeIndices = shortArrayOf(
            0, 1, 2, 0, 2, 3, 1, 5, 6, 1, 6, 2,
            5, 4, 7, 5, 7, 6, 4, 0, 3, 4, 3, 7,
            3, 2, 6, 3, 6, 7, 4, 5, 1, 4, 1, 0
        )
        // 1. crate & metalcase: unit cube
        val cubeVerts = floatArrayOf(
            -0.5f, -0.5f,  0.5f,  0.5f, -0.5f,  0.5f,  0.5f,  0.5f,  0.5f, -0.5f,  0.5f,  0.5f,
            -0.5f, -0.5f, -0.5f,  0.5f, -0.5f, -0.5f,  0.5f,  0.5f, -0.5f, -0.5f,  0.5f, -0.5f
        )
        uploadMeshInternal("crate", cubeVerts, cubeIndices)
        uploadMeshInternal("metalcase", cubeVerts, cubeIndices)

        // 2. chest: wider, slightly shorter box
        val chestVerts = floatArrayOf(
            -0.5f, -0.35f,  0.35f,  0.5f, -0.35f,  0.35f,  0.5f,  0.35f,  0.35f, -0.5f,  0.35f,  0.35f,
            -0.5f, -0.35f, -0.35f,  0.5f, -0.35f, -0.35f,  0.5f,  0.35f, -0.35f, -0.5f,  0.35f, -0.35f
        )
        uploadMeshInternal("chest", chestVerts, cubeIndices)

        // 3. sword: low-poly slim blade + hilt diamond prism
        val swordVerts = floatArrayOf(
            0.0f,  0.55f,  0.0f,   // tip
           -0.12f, 0.10f,  0.08f,  // mid left front
            0.12f, 0.10f,  0.08f,  // mid right front
            0.0f,  0.10f, -0.08f,  // mid back
           -0.25f,-0.15f,  0.05f,  // guard left
            0.25f,-0.15f,  0.05f,  // guard right
            0.0f, -0.50f,  0.0f    // pommel
        )
        val swordIndices = shortArrayOf(
            0, 1, 2, 0, 2, 3, 0, 3, 1,
            1, 4, 2, 2, 5, 3, 4, 6, 5, 5, 6, 3
        )
        uploadMeshInternal("sword", swordVerts, swordIndices)
    }

    private fun isBuiltin(meshId: String): Boolean =
        meshId == "crate" || meshId == "metalcase" || meshId == "chest" || meshId == "sword"

    private fun deleteGpuMesh(mesh: GpuMesh) {
        val ids = intArrayOf(mesh.vboId, mesh.iboId)
        GLES20.glDeleteBuffers(2, ids, 0)
    }

    private fun releaseGl() {
        for (mesh in meshCache.values) {
            deleteGpuMesh(mesh)
        }
        meshCache.clear()
        if (program != 0) {
            GLES20.glDeleteProgram(program)
            program = 0
        }
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (eglSurface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(eglDisplay, eglSurface)
            if (eglContext != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(eglDisplay, eglContext)
            EGL14.eglTerminate(eglDisplay)
        }
        // Do NOT call surface.release() — ownership belongs to Flutter TextureRegistry
    }
}
