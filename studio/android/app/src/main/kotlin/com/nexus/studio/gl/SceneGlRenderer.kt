package com.nexus.studio.gl

import android.graphics.Bitmap
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.view.Surface
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * One packed frame from Dart (`SceneGlFramePacker`): 16 floats of
 * view-projection, then [count] records of 21 floats (model 16, rgba 4,
 * mesh-table index 1). Column-major float32; Dart owns every convention and
 * Kotlin only draws. [data] is a fresh array per channel message (the codec
 * decodes a copy), so it is handed to the render thread without copying.
 */
private class PackedFrame(
    val data: FloatArray,
    val count: Int,
    val meshes: List<String>
)

private class GpuMesh(
    val vboId: Int,
    /** Expanded vertices passed to glDrawArrays (one per source index). */
    val vertexCount: Int,
    /** Source triangle indices retained for the frame index budget. */
    val indexCount: Int,
    /**
     * Local-space AABB (minx, miny, minz, maxx, maxy, maxz) computed at
     * upload for frustum culling, or null when it could not be derived
     * (fail-open: nodes without an AABB are never culled).
     */
    val aabb: FloatArray?
)

internal data class SceneGlMeshBudget(
    val drawVertices: Int,
    val sourceIndices: Int
)

/**
 * Budget for the non-indexed VBO produced by [SceneGlRenderer]. Expansion creates
 * one vertex per source index, so the old `vertexCount * 3` charge was both
 * mislabelled and three times too large.
 */
internal fun meshBudgetForExpandedDraw(indexCount: Int) =
    SceneGlMeshBudget(drawVertices = indexCount, sourceIndices = indexCount)

/** Alpha classification for one packed node's rgba[3] (see [SceneGlRenderer.classifyAlpha]). */
internal enum class AlphaClass { OPAQUE, TRANSPARENT, HIDDEN }

/**
 * One planned drawable node. [depth] is the NDC-z sort key and is only
 * meaningful for transparent nodes.
 */
internal data class PlanNode(
    val index: Int,
    val drawVertices: Int,
    val sourceIndices: Int,
    val depth: Float = 0f,
)

/**
 * Frame draw plan produced by [SceneGlRenderer.planDraw]: opaque nodes in
 * frame order, transparent nodes back-to-front (far to near), with the shared
 * frame budget already applied across both lists. [culled] counts nodes the
 * frustum test rejected before resolution/budgeting (0 when no cull
 * predicate is supplied).
 */
internal data class DrawPlan(
    val opaque: List<PlanNode>,
    val transparent: List<PlanNode>,
    val totalDrawVertices: Int,
    val totalSourceIndices: Int,
    val culled: Int = 0,
)

/**
 * Immutable render statistics published through the plugin's "status" reply
 * (additive fields; the existing ready/error keys are untouched). Swapped
 * wholesale on the render thread; readers on the platform thread just observe
 * the previous or next snapshot.
 */
internal data class SceneGlFrameStats(
    val drawnOpaque: Int = 0,
    val drawnTransparent: Int = 0,
    val culled: Int = 0,
    val drawVertices: Int = 0,
    val drawIndices: Int = 0,
    val frameNodes: Int = 0,
    val meshCache: Int = 0,
    val textureCache: Int = 0,
)

/**
 * One queued screenshot: the destination file and the single callback that
 * reports the outcome (exactly one of path/error is non-null). Enqueued on
 * the platform thread, executed and completed on the render thread.
 */
internal class CaptureRequest(
    val file: File,
    val onFinished: (path: String?, error: String?) -> Unit,
    /** Redraw the capture frame with an alpha-0 clear (transparent PNG). */
    val transparent: Boolean = false,
    /** 1 = on-screen framebuffer; 2 = offscreen pbuffer at 2× (with a
     *  graceful fall-back to 1× — the returned path only carries `@2x`
     *  when the readback really was 2×). */
    val scale: Int = 1,
)

/** Sibling file for a successful 2× capture: `scene_1_2.png` →
 *  `scene_1_2@2x.png`. Pure so the JVM harness can pin the naming. */
internal fun highResCaptureFile(base: File): File =
    File(base.parentFile, "${base.nameWithoutExtension}@2x.${base.extension}")

/** EGL pbuffer attribute list for a `width`×`height` offscreen target. */
internal fun pbufferAttribs(width: Int, height: Int): IntArray = intArrayOf(
    EGL14.EGL_WIDTH, width,
    EGL14.EGL_HEIGHT, height,
    EGL14.EGL_NONE,
)

/**
 * FIFO of screenshot jobs, drained on the render thread between `drawFrame`
 * and `eglSwapBuffers` so the readback sees the frame that was just drawn.
 * A stopped render loop must [failAll] instead of leaving callers awaiting
 * a reply that can never arrive.
 */
internal class CaptureScheduler {
    private val pending = ConcurrentLinkedQueue<CaptureRequest>()

    fun enqueue(request: CaptureRequest) {
        pending.add(request)
    }

    fun poll(): CaptureRequest? = pending.poll()

    fun hasPending(): Boolean = pending.isNotEmpty()

    /** Fails every queued job — used on every render-loop exit path. */
    fun failAll(message: String) {
        while (true) {
            val request = pending.poll() ?: break
            request.onFinished(null, message)
        }
    }
}

/**
 * Reorders a raw `glReadPixels` RGBA buffer from GL's bottom-up row order
 * to the top-down order bitmaps expect. Rows keep every byte; only their
 * vertical order changes.
 */
internal fun flipRgbaRows(src: ByteArray, width: Int, height: Int): ByteArray {
    if (width <= 0 || height <= 0 || src.size != width * height * 4) {
        throw IllegalArgumentException(
            "RGBA buffer ${src.size} does not match ${width}x${height}"
        )
    }
    val dst = ByteArray(src.size)
    val stride = width * 4
    for (y in 0 until height) {
        System.arraycopy(src, y * stride, dst, (height - 1 - y) * stride, stride)
    }
    return dst
}

/** Packs RGBA bytes into Android's ARGB_8888 int pixels (a<<24|r<<16|g<<8|b). */
internal fun rgbaToArgbPixels(rgba: ByteArray): IntArray {
    val count = rgba.size / 4
    val out = IntArray(count)
    for (i in 0 until count) {
        val o = i * 4
        val r = rgba[o].toInt() and 0xFF
        val g = rgba[o + 1].toInt() and 0xFF
        val b = rgba[o + 2].toInt() and 0xFF
        val a = rgba[o + 3].toInt() and 0xFF
        out[i] = (a shl 24) or (r shl 16) or (g shl 8) or b
    }
    return out
}

/**
 * Flips, packs, and writes [rgba] to [file] as PNG via [encoder]; returns
 * the absolute path on success and null on any failure (bad sizes, encoder
 * refusal, IO errors — never throws, so the render loop cannot die on a
 * screenshot). [encoder] is a parameter so tests can run the whole pipeline
 * without Android's Bitmap (unmockable in plain JVM unit tests).
 */
internal fun encodeCapture(
    rgba: ByteArray,
    width: Int,
    height: Int,
    file: File,
    encoder: (pixels: IntArray, width: Int, height: Int, file: File) -> Boolean,
): String? {
    try {
        if (width <= 0 || height <= 0 || rgba.size != width * height * 4) return null
        val pixels = rgbaToArgbPixels(flipRgbaRows(rgba, width, height))
        file.parentFile?.mkdirs()
        if (!encoder(pixels, width, height, file)) return null
        return file.absolutePath
    } catch (t: Throwable) {
        return null
    }
}

class SceneGlRenderer(
    private val surface: Surface,
    private val width: Int,
    private val height: Int
) {
    companion object {
        // Hard caps for 2 GB low-end Android devices
        const val MAX_CACHED_MESHES = 16
        // SceneMeshGpu emits 8 vertices / 24 indices per valid edge (64 max).
        const val MAX_VERTICES_PER_MESH = 512   // matches Dart SceneMeshGpu/Cache
        const val MAX_INDICES_PER_MESH = 1536   // 512 triangles (matches Dart)
        const val MAX_NODES_PER_FRAME = 128

        // Frame-level caps: total verts and indices across all nodes in a single packed frame.
        const val MAX_VERTS_PER_FRAME = 32768
        const val MAX_INDICES_PER_FRAME = 49152

        // Packed frame layout: must match SceneGlFramePacker (Dart).
        const val VP_FLOATS = 16
        const val NODE_STRIDE = 21
        private const val COLOR_OFFSET = 16
        private const val MESH_OFFSET = 20
        private const val TARGET_FRAME_MS = 33L // ~30 fps cap

        /** Frustum plane normals shorter than this are degenerate -> no culling. */
        internal const val CULL_PLANE_EPSILON = 1e-6f
        /**
         * Conservative outward slack (world units) on the sphere-vs-plane
         * test: plane-normalization float error must never turn a visible
         * node into a culled one.
         */
        internal const val CULL_PLANE_SLACK = 1e-3f

        /** Returns a user-visible rejection reason, or null for a valid upload. */
        internal fun validateMeshUpload(vertices: FloatArray, indices: ShortArray): String? {
            if (vertices.isEmpty() || indices.isEmpty()) return "Mesh must not be empty"
            if (vertices.size % 3 != 0) return "Vertices must be xyz triples"
            if (vertices.any { !it.isFinite() }) return "Mesh vertices must be finite"
            val vertexCount = vertices.size / 3
            if (vertexCount > MAX_VERTICES_PER_MESH) {
                return "Mesh has $vertexCount vertices; limit is $MAX_VERTICES_PER_MESH"
            }
            if (indices.size % 3 != 0) return "Indices must describe complete triangles"
            if (indices.size > MAX_INDICES_PER_MESH) {
                return "Mesh has ${indices.size} indices; limit is $MAX_INDICES_PER_MESH"
            }
            for (index in indices) {
                val i = index.toInt() and 0xFFFF
                if (i >= vertexCount) {
                    return "Mesh index $i is outside $vertexCount vertices"
                }
            }
            return null
        }

        private const val VERTEX_SHADER = """
            uniform mat4 uMvp;
            uniform mat3 uNormalMatrix;
            attribute vec3 aPos;
            attribute vec3 aNormal;
            attribute vec2 aUv;
            varying vec3 vWorldNormal;
            varying vec2 vUv;
            void main() {
                gl_Position = uMvp * vec4(aPos, 1.0);
                vWorldNormal = uNormalMatrix * aNormal;
                vUv = aUv;
            }
        """

        private const val FRAGMENT_SHADER = """
            precision mediump float;
            uniform vec4 uColor;
            uniform vec3 uLightDir;
    uniform float uAmbient;
            uniform sampler2D uTex;
            uniform float uHasTex;
            varying vec3 vWorldNormal;
            varying vec2 vUv;
            void main() {
                float nLen = length(vWorldNormal);
                vec3 n = nLen > 0.0001 ? (vWorldNormal / nLen) : vec3(0.0, 0.0, 1.0);
                float diff = max(dot(n, uLightDir), 0.0);
                float fill = max(dot(n, normalize(vec3(-0.6, 0.2, -0.5))), 0.0) * 0.25;
                float hemi = mix(0.72, 1.05, n.y * 0.5 + 0.5);
                float shade = clamp((uAmbient * hemi) + (1.0 - uAmbient) * (diff + fill), 0.0, 1.15);
                vec4 tex = uHasTex > 0.5 ? texture2D(uTex, vUv) : vec4(1.0);
                gl_FragColor = vec4(uColor.rgb * tex.rgb * shade, uColor.a * tex.a);
            }
        """

        /**
         * Writes `viewProjection × model` for one packed node record, column-major.
         *
         * Dart bakes the whole camera (including the play-time orbit/zoom and
         * Player follow) into the frame header, so this is the *only* transform
         * Kotlin applies: `gl_Position = uMvp * vec4(aPos, 1)` with
         * `transpose = false`. Pure Kotlin on purpose — `android.opengl.Matrix`
         * is a stub in local unit tests; `SceneGlRendererMvpTest` locks this
         * against the same column-major `VP · model` the Dart bridge uses.
         */
        internal fun writeMvp(
            viewProjection: FloatArray,
            vpOffset: Int,
            model: FloatArray,
            modelOffset: Int,
            out: FloatArray
        ) {
            for (col in 0 until 4) {
                for (row in 0 until 4) {
                    var sum = 0f
                    for (k in 0 until 4) {
                        sum += viewProjection[vpOffset + k * 4 + row] * model[modelOffset + col * 4 + k]
                    }
                    out[col * 4 + row] = sum
                }
            }
        }

        /** Writes inverse-transpose(model[0..2, 0..2]) in column-major order. */
        internal fun writeNormalMatrix3(model: FloatArray, offset: Int, out: FloatArray) {
            val a00 = model[offset]
            val a01 = model[offset + 4]
            val a02 = model[offset + 8]
            val a10 = model[offset + 1]
            val a11 = model[offset + 5]
            val a12 = model[offset + 9]
            val a20 = model[offset + 2]
            val a21 = model[offset + 6]
            val a22 = model[offset + 10]

            // Cofactor matrix C = det(A) * inverse-transpose(A).
            val c00 = a11 * a22 - a12 * a21
            val c01 = a12 * a20 - a10 * a22
            val c02 = a10 * a21 - a11 * a20
            val c10 = a02 * a21 - a01 * a22
            val c11 = a00 * a22 - a02 * a20
            val c12 = a01 * a20 - a00 * a21
            val c20 = a01 * a12 - a02 * a11
            val c21 = a02 * a10 - a00 * a12
            val c22 = a00 * a11 - a01 * a10
            val det = a00 * c00 + a01 * c01 + a02 * c02

            if (!det.isFinite() || kotlin.math.abs(det) < 1e-12f) {
                out[0] = 1f; out[1] = 0f; out[2] = 0f
                out[3] = 0f; out[4] = 1f; out[5] = 0f
                out[6] = 0f; out[7] = 0f; out[8] = 1f
                return
            }

            val invDet = 1f / det
            // OpenGL mat3 arrays are column-major.
            out[0] = c00 * invDet
            out[1] = c10 * invDet
            out[2] = c20 * invDet
            out[3] = c01 * invDet
            out[4] = c11 * invDet
            out[5] = c21 * invDet
            out[6] = c02 * invDet
            out[7] = c12 * invDet
            out[8] = c22 * invDet
        }

        /**
         * Packed-frame contract, testable without an EGL context: a sane node
         * count, enough floats for the header plus every record, and only
         * finite values. A NaN/Infinity that slipped past the Dart packer
         * would rasterize undefined geometry — reject the whole frame
         * explicitly (plugin reports FRAME) instead of drawing garbage.
         */
        internal fun frameContractValid(data: FloatArray, count: Int): Boolean {
            if (count < 0 || count > MAX_NODES_PER_FRAME) return false
            val used = VP_FLOATS + count * NODE_STRIDE
            if (data.size < used) return false
            for (i in 0 until used) {
                if (!data[i].isFinite()) return false
            }
            return true
        }

        /**
         * Classifies a packed node's alpha:
         *  - >= 1, or non-finite (defensive — [frameContractValid] already
         *    rejects NaN/Inf in the frame) => OPAQUE. Blend stays off for
         *    these, so an over-range value can never reach the blend equation.
         *  - <= 0 => HIDDEN: invisible, consumes no frame budget.
         *  - otherwise (0 < a < 1, blend-safe by construction) => TRANSPARENT.
         */
        internal fun classifyAlpha(alpha: Float): AlphaClass = when {
            !alpha.isFinite() || alpha >= 1f -> AlphaClass.OPAQUE
            alpha <= 0f -> AlphaClass.HIDDEN
            else -> AlphaClass.TRANSPARENT
        }

        /**
         * View-depth of a node for transparent ordering: NDC z = clip.z / clip.w
         * from the frame's view-projection (at [vpOffset]) and the model's
         * translation column (the node's local origin). The packed frame carries
         * only VP — Dart owns the camera — and NDC z is monotonic with
         * view-space depth for standard perspective/ortho projections, so this
         * is the back-to-front key without inverting VP.
         *
         * Returns +Infinity for a non-finite or at/behind-the-eye origin
         * (clip.w <= 0): such nodes sort farthest and draw first, which is
         * conservative when the origin sits behind the camera while geometry
         * is still partially visible.
         */
        internal fun nodeViewDepth(
            viewProjection: FloatArray,
            vpOffset: Int,
            model: FloatArray,
            modelOffset: Int
        ): Float {
            val x = model[modelOffset + 12]
            val y = model[modelOffset + 13]
            val z = model[modelOffset + 14]
            val clipW = viewProjection[vpOffset + 3] * x +
                viewProjection[vpOffset + 7] * y +
                viewProjection[vpOffset + 11] * z +
                viewProjection[vpOffset + 15]
            if (!clipW.isFinite() || clipW <= 0f) return Float.POSITIVE_INFINITY
            val clipZ = viewProjection[vpOffset + 2] * x +
                viewProjection[vpOffset + 6] * y +
                viewProjection[vpOffset + 10] * z +
                viewProjection[vpOffset + 14]
            val depth = clipZ / clipW
            return if (depth.isFinite()) depth else Float.POSITIVE_INFINITY
        }

        /**
         * Pure draw planner (no GL state): resolves nodes against the packed
         * frame with the same skip rules as before — an out-of-range
         * mesh-table slot or an uncached mesh skips the node, never a
         * substitute — classifies alpha, and applies the shared frame budget
         * ([MAX_VERTS_PER_FRAME] / [MAX_INDICES_PER_FRAME]) as one running
         * total: opaque nodes in frame order first, then transparent nodes
         * back-to-front (farthest NDC z first; the sort is stable, so equal
         * depths keep frame order). A budget overflow stops that list
         * (first-fit prefix, matching the previous behaviour). Hidden nodes
         * are excluded before budgeting.
         *
         * The caller draws [DrawPlan].opaque with depth-write ON / blend OFF
         * and [DrawPlan].transparent with blend ON / depth-write OFF.
         *
         * [isVisible] is the frustum-cull hook, evaluated FIRST: a node it
         * rejects is counted in [DrawPlan].culled and never resolves a mesh,
         * classifies alpha, or consumes frame budget — so culling can only
         * free budget for the nodes that remain. The default predicate keeps
         * every node (no culling).
         */
        internal fun planDraw(
            data: FloatArray,
            count: Int,
            meshes: List<String>,
            meshStats: (String) -> SceneGlMeshBudget?,
            isVisible: (Int) -> Boolean = { true }
        ): DrawPlan {
            val opaque = mutableListOf<PlanNode>()
            val transparent = mutableListOf<PlanNode>()
            var culled = 0
            for (i in 0 until count) {
                if (!isVisible(i)) {
                    culled++
                    continue
                }
                val o = VP_FLOATS + i * NODE_STRIDE
                // Out-of-range table index = corrupt frame; skip the node, never
                // silently substitute an unrelated builtin for it.
                val meshId = meshes.getOrNull(data[o + MESH_OFFSET].toInt()) ?: continue
                // A missing custom mesh is not a request to draw a substitute.
                val stats = meshStats(meshId) ?: continue
                when (classifyAlpha(data[o + COLOR_OFFSET + 3])) {
                    AlphaClass.HIDDEN -> continue
                    AlphaClass.OPAQUE -> opaque.add(
                        PlanNode(i, stats.drawVertices, stats.sourceIndices)
                    )
                    AlphaClass.TRANSPARENT -> transparent.add(
                        PlanNode(
                            i,
                            stats.drawVertices,
                            stats.sourceIndices,
                            depth = nodeViewDepth(data, 0, data, o)
                        )
                    )
                }
            }

            var totalVerts = 0
            var totalIdx = 0
            val planOpaque = ArrayList<PlanNode>(opaque.size)
            for (node in opaque) {
                if (totalVerts + node.drawVertices > MAX_VERTS_PER_FRAME ||
                    totalIdx + node.sourceIndices > MAX_INDICES_PER_FRAME
                ) break
                totalVerts += node.drawVertices
                totalIdx += node.sourceIndices
                planOpaque.add(node)
            }

            // Farthest first for painter's ordering; sortedByDescending is a
            // stable TimSort, so equal depths keep frame order.
            val planTransparent = ArrayList<PlanNode>(transparent.size)
            for (node in transparent.sortedByDescending { it.depth }) {
                if (totalVerts + node.drawVertices > MAX_VERTS_PER_FRAME ||
                    totalIdx + node.sourceIndices > MAX_INDICES_PER_FRAME
                ) break
                totalVerts += node.drawVertices
                totalIdx += node.sourceIndices
                planTransparent.add(node)
            }
            return DrawPlan(planOpaque, planTransparent, totalVerts, totalIdx, culled)
        }

        /**
         * Local-space AABB (minx, miny, minz, maxx, maxy, maxz) of an xyz
         * vertex array, computed once at mesh upload (builtins and uploaded
         * meshes share [SceneGlRenderer.uploadMeshInternal]). Returns null for
         * degenerate or non-finite input — callers must fail open (never cull)
         * on null.
         */
        internal fun meshAabb(vertices: FloatArray): FloatArray? {
            if (vertices.size < 3) return null
            var minX = Float.POSITIVE_INFINITY
            var minY = Float.POSITIVE_INFINITY
            var minZ = Float.POSITIVE_INFINITY
            var maxX = Float.NEGATIVE_INFINITY
            var maxY = Float.NEGATIVE_INFINITY
            var maxZ = Float.NEGATIVE_INFINITY
            var i = 0
            while (i + 2 < vertices.size) {
                val x = vertices[i]
                val y = vertices[i + 1]
                val z = vertices[i + 2]
                if (!x.isFinite() || !y.isFinite() || !z.isFinite()) return null
                if (x < minX) minX = x
                if (y < minY) minY = y
                if (z < minZ) minZ = z
                if (x > maxX) maxX = x
                if (y > maxY) maxY = y
                if (z > maxZ) maxZ = z
                i += 3
            }
            if (minX > maxX || minY > maxY || minZ > maxZ) return null
            return floatArrayOf(minX, minY, minZ, maxX, maxY, maxZ)
        }

        /**
         * Gribb-Hartmann frustum extraction from the packed column-major VP:
         * the six GL clip planes (-w <= x,y,z <= w; GL depth range is
         * [-1, 1] so near = row2 + row3) as unit-normal (a, b, c, d) tuples
         * where `ax + by + cz + d >= 0` is the visible half-space.
         *
         * Returns null when any coefficient is non-finite or a plane normal
         * is degenerate (< [CULL_PLANE_EPSILON]): callers must fail open and
         * skip culling entirely for such a frame.
         */
        internal fun extractFrustumPlanes(viewProjection: FloatArray, vpOffset: Int): FloatArray? {
            if (viewProjection.size < vpOffset + VP_FLOATS) return null
            val out = FloatArray(6 * 4)
            // plane = sign * row_r + row3 for (r, sign) in the six pairs below.
            val rows = intArrayOf(0, 0, 1, 1, 2, 2)
            val signs = floatArrayOf(1f, -1f, 1f, -1f, 1f, -1f)
            for (p in 0 until 6) {
                val row = rows[p]
                val sign = signs[p]
                val a = sign * viewProjection[vpOffset + row] + viewProjection[vpOffset + 3]
                val b = sign * viewProjection[vpOffset + 4 + row] + viewProjection[vpOffset + 7]
                val c = sign * viewProjection[vpOffset + 8 + row] + viewProjection[vpOffset + 11]
                val d = sign * viewProjection[vpOffset + 12 + row] + viewProjection[vpOffset + 15]
                if (!a.isFinite() || !b.isFinite() || !c.isFinite() || !d.isFinite()) return null
                val len = kotlin.math.sqrt((a * a + b * b + c * c).toDouble()).toFloat()
                if (!len.isFinite() || len < CULL_PLANE_EPSILON) return null
                out[p * 4] = a / len
                out[p * 4 + 1] = b / len
                out[p * 4 + 2] = c / len
                out[p * 4 + 3] = d / len
            }
            return out
        }

        /**
         * Conservative world-space bounding sphere for a mesh local AABB under
         * an affine [model]: transforms all eight corners (exact for rotation,
         * non-uniform scale and shear — a rotated world-AABB would inflate,
         * while a sphere stays tight under rotation) and returns the
         * circumradius about the transformed center, which is written to
         * `outCenter[0..2]`.
         *
         * Returns -1 (fail-open sentinel) when the AABB, the model, or any
         * derived value is non-finite — callers must then keep the node.
         */
        internal fun transformAabbToSphere(
            aabb: FloatArray,
            model: FloatArray,
            modelOffset: Int,
            outCenter: FloatArray
        ): Float {
            if (aabb.size < 6 || model.size < modelOffset + VP_FLOATS || outCenter.size < 3) return -1f
            for (i in 0 until 6) if (!aabb[i].isFinite()) return -1f
            for (i in 0 until VP_FLOATS) if (!model[modelOffset + i].isFinite()) return -1f
            val minX = aabb[0]
            val minY = aabb[1]
            val minZ = aabb[2]
            val maxX = aabb[3]
            val maxY = aabb[4]
            val maxZ = aabb[5]
            if (minX > maxX || minY > maxY || minZ > maxZ) return -1f
            val m = modelOffset
            // Transformed center of the local AABB.
            val lx = (minX + maxX) * 0.5f
            val ly = (minY + maxY) * 0.5f
            val lz = (minZ + maxZ) * 0.5f
            val ccx = model[m] * lx + model[m + 4] * ly + model[m + 8] * lz + model[m + 12]
            val ccy = model[m + 1] * lx + model[m + 5] * ly + model[m + 9] * lz + model[m + 13]
            val ccz = model[m + 2] * lx + model[m + 6] * ly + model[m + 10] * lz + model[m + 14]
            if (!ccx.isFinite() || !ccy.isFinite() || !ccz.isFinite()) return -1f
            var maxR2 = 0f
            for (corner in 0 until 8) {
                val px = if (corner and 1 == 0) minX else maxX
                val py = if (corner and 2 == 0) minY else maxY
                val pz = if (corner and 4 == 0) minZ else maxZ
                val wx = model[m] * px + model[m + 4] * py + model[m + 8] * pz + model[m + 12]
                val wy = model[m + 1] * px + model[m + 5] * py + model[m + 9] * pz + model[m + 13]
                val wz = model[m + 2] * px + model[m + 6] * py + model[m + 10] * pz + model[m + 14]
                if (!wx.isFinite() || !wy.isFinite() || !wz.isFinite()) return -1f
                val dx = wx - ccx
                val dy = wy - ccy
                val dz = wz - ccz
                val r2 = dx * dx + dy * dy + dz * dz
                if (!r2.isFinite()) return -1f
                if (r2 > maxR2) maxR2 = r2
            }
            val radius = kotlin.math.sqrt(maxR2.toDouble()).toFloat()
            if (!radius.isFinite()) return -1f
            outCenter[0] = ccx
            outCenter[1] = ccy
            outCenter[2] = ccz
            return radius
        }

        /**
         * Sphere-vs-frustum test over the six unit-normal planes from
         * [extractFrustumPlanes]: the node is visible unless the sphere lies
         * strictly beyond some plane by more than its radius plus
         * [CULL_PLANE_SLACK] (conservative slack absorbs plane-normalization
         * float error — we would rather draw an off-screen node than clip a
         * visible one). Unusable inputs (wrong size, negative/non-finite
         * radius or center, non-finite plane) fail open and return true.
         */
        internal fun sphereVisible(
            planes: FloatArray,
            cx: Float,
            cy: Float,
            cz: Float,
            radius: Float
        ): Boolean {
            if (planes.size < 6 * 4) return true
            if (radius < 0f || !radius.isFinite()) return true
            if (!cx.isFinite() || !cy.isFinite() || !cz.isFinite()) return true
            for (p in 0 until 6) {
                val o = p * 4
                val a = planes[o]
                val b = planes[o + 1]
                val c = planes[o + 2]
                val d = planes[o + 3]
                if (!a.isFinite() || !b.isFinite() || !c.isFinite() || !d.isFinite()) return true
                val dist = a * cx + b * cy + c * cz + d
                if (!dist.isFinite()) return true
                if (dist < -(radius + CULL_PLANE_SLACK)) return false
            }
            return true
        }
    }

    private val lifecycle = SceneGlRenderLifecycle()
    private val running get() = lifecycle.running
    private val paused = AtomicBoolean(false)

    val lastError: String?
        get() = lifecycle.lastError

    /** True once EGL, shaders and the built-in meshes are set up (render thread). */
    val ready: Boolean
        get() = lifecycle.ready

    /** True only after releaseGl() has finished on the render thread. */
    val isTerminated: Boolean
        get() = lifecycle.isTerminated
    private val frameRef = AtomicReference<PackedFrame?>(null)
    private val glTasks = ConcurrentLinkedQueue<Runnable>()
    private val captureScheduler = CaptureScheduler()
    private val meshCache = LinkedHashMap<String, GpuMesh>(16, 0.75f, true)

    // Render statistics for the plugin's additive "status" fields; the render
    // thread is the only writer, the platform thread only reads snapshots.
    private val statsRef = AtomicReference(SceneGlFrameStats())
    // Culling scratch for the planDraw predicate (render thread only).
    private val sphereCenter = FloatArray(3)

    // Pre-allocated (no per-frame allocation). Dart owns every other matrix.
    private val mvpMatrix = FloatArray(16)
    private val normalMatrix = FloatArray(9)

    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    /** Chosen at init; kept so a 2× capture can build a pbuffer from it. */
    private var eglConfig: EGLConfig? = null
    private var eglPbuffer: EGLSurface = EGL14.EGL_NO_SURFACE
    private var pbufferWidth = 0
    private var pbufferHeight = 0
    private var program = 0
    private var uMvpLoc = -1
    private var uNormalMatrixLoc = -1
    private var uColorLoc = -1
    private var uLightDirLoc = -1
    private var uAmbientLoc = -1
    private var uTexLoc = -1
    private var uHasTexLoc = -1
    private var aPosLoc = -1
    private var aNormalLoc = -1
    private var aUvLoc = -1
    private val textureCache = mutableMapOf<String, Int>()
    private val nodeTexturesRef = AtomicReference<List<String>>(emptyList())
    private val lightRef = AtomicReference(floatArrayOf(0.4466f, 0.7444f, 0.4963f, 0.32f))

    private var thread: Thread? = null

    @Synchronized
    fun start() {
        if (thread != null || !running.get() || lifecycle.isTerminated) return
        if (!lifecycle.markStarted()) return
        try {
            val renderThread = Thread({ runLoop() }, "nexus-scene-gl")
            thread = renderThread
            renderThread.start()
        } catch (t: Throwable) {
            thread = null
            lifecycle.fail("Unable to start render thread: ${t.message ?: t.javaClass.simpleName}")
            lifecycle.complete()
        }
    }

    /**
     * Accepts a packed frame from Dart. Returns false (frame ignored) when it
     * breaks the size contract, so the plugin can report it instead of drawing
     * garbage.
     */
    fun updateFrame(data: FloatArray, count: Int, meshes: List<String>): Boolean {
        if (!frameContractValid(data, count)) return false
        frameRef.set(PackedFrame(data, count, meshes))
        return true
    }

    /** Immutable stats snapshot consumed by the plugin's "status" reply. */
    internal fun frameStats(): SceneGlFrameStats = statsRef.get()

    /** Publishes full per-frame stats (draw + cache occupancy). Render thread only. */
    private fun publishFrameStats(plan: DrawPlan, nodes: Int) {
        statsRef.set(
            SceneGlFrameStats(
                drawnOpaque = plan.opaque.size,
                drawnTransparent = plan.transparent.size,
                culled = plan.culled,
                drawVertices = plan.totalDrawVertices,
                drawIndices = plan.totalSourceIndices,
                frameNodes = nodes,
                meshCache = meshCache.size,
                textureCache = textureCache.size
            )
        )
    }

    /** Refreshes only the cache-occupancy fields after uploads/unloads. */
    private fun publishCacheStats() {
        val prev = statsRef.get()
        statsRef.set(prev.copy(meshCache = meshCache.size, textureCache = textureCache.size))
    }

    /** Returns null when queued, or an explicit rejection reason. */
    fun queueMeshUpload(meshId: String, vertices: FloatArray, indices: ShortArray): String? {
        val error = validateMeshUpload(vertices, indices)
        if (error != null) return error
        if (!running.get() || lifecycle.isTerminated) return "Scene renderer is not running"
        glTasks.add(Runnable { uploadMeshInternal(meshId, vertices, indices) })
        return null
    }

    /**
     * Queues a screenshot: the render loop draws one frame, reads the back
     * buffer, encodes the PNG, and completes [request] — all on the render
     * thread, before that frame is swapped away. Returns null when queued,
     * or an explicit rejection reason (same guard as [queueMeshUpload]).
     */
    internal fun queueCapture(request: CaptureRequest): String? {
        if (!running.get() || lifecycle.isTerminated) return "Scene renderer is not running"
        captureScheduler.enqueue(request)
        return null
    }

    /** Render thread only: between drawFrame and eglSwapBuffers. */
    private fun serviceCaptures() {
        while (true) {
            val request = captureScheduler.poll() ?: break
            performCapture(request)
        }
    }

    /** Render thread only: GL readback of the just-drawn frame + encode. */
    /** Reads the current framebuffer (`w`×`h`, RGBA) and encodes it into
     *  [file]. Returns the path or null on failure. */
    private fun readbackEncode(w: Int, h: Int, file: File): String? {
        val bytes = w * h * 4
        val buffer = ByteBuffer.allocateDirect(bytes)
        GLES20.glReadPixels(
            0, 0, w, h,
            GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buffer
        )
        buffer.rewind()
        val rgba = ByteArray(bytes)
        buffer.get(rgba)
        return encodeCapture(rgba, w, h, file, ::bitmapPngEncoder)
    }

    /** Creates (or reuses) the 2× pbuffer and makes it current. Returns
     *  false on any EGL failure — the previous current surface is then
     *  unchanged per spec, so the on-screen path keeps working. */
    private fun bindHighResSurface(): Boolean {
        val display = eglDisplay
        val config = eglConfig ?: return false
        if (display == EGL14.EGL_NO_DISPLAY) return false
        val pw = width * 2
        val ph = height * 2
        var pbuffer = eglPbuffer
        if (pbuffer == EGL14.EGL_NO_SURFACE || pbufferWidth != pw || pbufferHeight != ph) {
            if (pbuffer != EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroySurface(display, pbuffer)
                pbuffer = EGL14.EGL_NO_SURFACE
            }
            pbuffer = EGL14.eglCreatePbufferSurface(display, config, pbufferAttribs(pw, ph), 0)
            if (pbuffer == EGL14.EGL_NO_SURFACE) {
                eglPbuffer = EGL14.EGL_NO_SURFACE
                pbufferWidth = 0
                pbufferHeight = 0
                return false
            }
            eglPbuffer = pbuffer
            pbufferWidth = pw
            pbufferHeight = ph
        }
        if (!EGL14.eglMakeCurrent(display, pbuffer, pbuffer, eglContext)) return false
        return true
    }

    /** Back to the on-screen surface; the viewport was set once at init, so
     *  restore it explicitly (GL viewport is per-context state). */
    private fun endHighResDraw() {
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) return
        EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
        GLES20.glViewport(0, 0, width, height)
    }

    /** 2× capture through the pbuffer. Any failure returns null so the
     *  caller falls back to the on-screen 1× path — the file only gets the
     *  `@2x` name when the readback really was 2× (no silent claim). */
    private fun tryHighResCapture(request: CaptureRequest): String? {
        var bound = false
        return try {
            if (!bindHighResSurface()) {
                null
            } else {
                bound = true
                GLES20.glViewport(0, 0, width * 2, height * 2)
                drawFrame(transparent = request.transparent)
                readbackEncode(width * 2, height * 2, highResCaptureFile(request.file))
            }
        } catch (t: Throwable) {
            null
        } finally {
            if (bound) endHighResDraw()
        }
    }

    private fun performCapture(request: CaptureRequest) {
        var path: String? = null
        try {
            if (request.scale >= 2) {
                path = tryHighResCapture(request)
            }
            if (path == null) {
                // Transparent capture: redraw the scene with an alpha-0 clear
                // so the readback keeps background alpha, then restore the
                // opaque frame — the swap after this method always shows the
                // normal preview, so the on-screen texture never flickers.
                // (The 2× path never touches the on-screen surface.)
                if (request.transparent) drawFrame(transparent = true)
                try {
                    path = readbackEncode(width, height, request.file)
                } finally {
                    if (request.transparent) drawFrame()
                }
            }
        } catch (t: Throwable) {
            path = null
        }
        if (path != null) {
            request.onFinished(path, null)
        } else {
            request.onFinished(null, "Screenshot capture failed")
        }
    }

    /** PNG encoder for [encodeCapture]; runs on the render thread. */
    private fun bitmapPngEncoder(
        pixels: IntArray,
        width: Int,
        height: Int,
        file: File,
    ): Boolean {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            bitmap.setPixels(pixels, 0, width, 0, 0, width, height)
            return FileOutputStream(file).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
            }
        } finally {
            bitmap.recycle()
        }
    }

    fun queueUnloadUnused(activeMeshIds: Set<String>) {
        // Same guard as queueMeshUpload: after stop/failure the render thread
        // never drains glTasks again, so enqueueing only retains the closure.
        if (!running.get() || lifecycle.isTerminated) return
        glTasks.add(Runnable {
            val it = meshCache.entries.iterator()
            while (it.hasNext()) {
                val entry = it.next()
                if (entry.key !in activeMeshIds && !isBuiltin(entry.key)) {
                    deleteGpuMesh(entry.value)
                    it.remove()
                }
            }
            publishCacheStats()
        })
    }

    /** Stop burning GPU/CPU while the surface is not visible (app backgrounded). */
    fun pause() {
        paused.set(true)
    }

    fun resume() {
        paused.set(false)
    }

    @Synchronized
    fun dispose() {
        val renderThread = thread
        lifecycle.requestStop()
        paused.set(false)
        renderThread?.interrupt()
        if (renderThread == null) {
            // No render thread can be drawing, so native owners may release.
            // Nothing will ever drain the queue, so fail any queued capture.
            captureScheduler.failAll("Scene renderer stopped")
            lifecycle.complete()
            return
        }
        if (renderThread == Thread.currentThread()) {
            // The render thread will count down in runLoop's finally block.
            // Callers must not release the Surface until isTerminated is true.
            return
        }
        lifecycle.awaitCompletion()
        thread = null
    }

    private fun runLoop() {
        try {
            if (!initEgl()) {
                lifecycle.fail("EGL init failed (no config or surface)")
                return
            }
            if (!initShaders()) {
                lifecycle.fail(lastError ?: "Shader setup failed")
                return
            }
            uploadBuiltinMeshes()
            lifecycle.markReady()

            while (running.get()) {
                // Drain mesh tasks even while paused so uploads/unloads stay consistent.
                while (true) {
                    val task = glTasks.poll() ?: break
                    task.run()
                }

                // Paused means "don't burn frames", not "never draw again":
                // a queued screenshot draws exactly one fresh frame on demand.
                if (paused.get() && !captureScheduler.hasPending()) {
                    try {
                        Thread.sleep(200)
                    } catch (_: InterruptedException) {
                        if (running.get()) lifecycle.fail("Render thread interrupted")
                        break
                    }
                    continue
                }

                val startMs = System.currentTimeMillis()
                drawFrame()
                // Screenshots must read the back buffer after this draw and
                // before the swap discards it.
                serviceCaptures()
                if (!EGL14.eglSwapBuffers(eglDisplay, eglSurface)) {
                    val error = EGL14.eglGetError()
                    lifecycle.fail("eglSwapBuffers failed (0x${Integer.toHexString(error)})")
                    break
                }

                val elapsed = System.currentTimeMillis() - startMs
                val sleepMs = TARGET_FRAME_MS - elapsed
                if (sleepMs > 0) {
                    try {
                        Thread.sleep(sleepMs)
                    } catch (_: InterruptedException) {
                        if (running.get()) lifecycle.fail("Render thread interrupted")
                        break
                    }
                }
            }
        } catch (t: Throwable) {
            // A later upload/draw/swap failure must not leave status ready=true.
            lifecycle.fail(t.message ?: t.javaClass.simpleName)
        } finally {
            // Every exit path (init failure, loop break, crash) must release
            // queued screenshot callers instead of leaving them awaiting a
            // reply that can never arrive.
            captureScheduler.failAll("Scene renderer stopped")
            lifecycle.requestStop()
            try {
                releaseGl() // partial EGL state (display/context) must not leak
            } catch (t: Throwable) {
                lifecycle.recordError("GL cleanup failed: ${t.message ?: t.javaClass.simpleName}")
            } finally {
                // This is the only point at which native Surface owners may
                // proceed after dispose(), and it is always reached.
                lifecycle.complete()
            }
        }
    }

    private fun initEgl(): Boolean {
        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        if (eglDisplay == EGL14.EGL_NO_DISPLAY) return false
        val version = IntArray(2)
        if (!EGL14.eglInitialize(eglDisplay, version, 0, version, 1)) return false

        val configAttribs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            // Window (on-screen) + pbuffer (2× offscreen capture) surfaces.
            EGL14.EGL_SURFACE_TYPE,
            EGL14.EGL_WINDOW_BIT or EGL14.EGL_PBUFFER_BIT,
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
        eglConfig = config

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(eglDisplay, config, EGL14.EGL_NO_CONTEXT, ctxAttribs, 0)
        val surfAttribs = intArrayOf(EGL14.EGL_NONE)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, config, surface, surfAttribs, 0)
        return EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
    }

    /** Builds the program; on failure sets [lastError] and returns false. */
    private fun initShaders(): Boolean {
        val vs = compileShader(GLES20.GL_VERTEX_SHADER, VERTEX_SHADER)
        val fs = compileShader(GLES20.GL_FRAGMENT_SHADER, FRAGMENT_SHADER)
        if (vs == 0 || fs == 0) {
            if (vs != 0) GLES20.glDeleteShader(vs)
            if (fs != 0) GLES20.glDeleteShader(fs)
            return false
        }
        program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vs)
        GLES20.glAttachShader(program, fs)
        GLES20.glLinkProgram(program)
        GLES20.glDeleteShader(vs)
        GLES20.glDeleteShader(fs)

        val linked = IntArray(1)
        GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linked, 0)
        if (linked[0] == 0) {
            lifecycle.recordError("Shader link failed: ${GLES20.glGetProgramInfoLog(program)}")
            GLES20.glDeleteProgram(program)
            program = 0
            return false
        }

        uMvpLoc = GLES20.glGetUniformLocation(program, "uMvp")
        uNormalMatrixLoc = GLES20.glGetUniformLocation(program, "uNormalMatrix")
        uColorLoc = GLES20.glGetUniformLocation(program, "uColor")
        uLightDirLoc = GLES20.glGetUniformLocation(program, "uLightDir")
        uAmbientLoc = GLES20.glGetUniformLocation(program, "uAmbient")
        uTexLoc = GLES20.glGetUniformLocation(program, "uTex")
        uHasTexLoc = GLES20.glGetUniformLocation(program, "uHasTex")
        aPosLoc = GLES20.glGetAttribLocation(program, "aPos")
        aNormalLoc = GLES20.glGetAttribLocation(program, "aNormal")
        aUvLoc = GLES20.glGetAttribLocation(program, "aUv")
        if (uMvpLoc < 0 || uNormalMatrixLoc < 0 || uColorLoc < 0 || uLightDirLoc < 0 || uAmbientLoc < 0 || uTexLoc < 0 || uHasTexLoc < 0 || aPosLoc < 0 || aNormalLoc < 0 || aUvLoc < 0) {
            lifecycle.recordError("Shader locations missing")
            return false
        }

        GLES20.glViewport(0, 0, width, height)
        GLES20.glEnable(GLES20.GL_DEPTH_TEST)
        // Match SceneGlBridge: stage CCW front faces, cull back faces.
        GLES20.glEnable(GLES20.GL_CULL_FACE)
        GLES20.glCullFace(GLES20.GL_BACK)
        GLES20.glFrontFace(GLES20.GL_CCW)
        return true
    }

    /** Returns the shader id, or 0 (with [lastError] set) when it does not compile. */
    private fun compileShader(type: Int, src: String): Int {
        val shader = GLES20.glCreateShader(type)
        if (shader == 0) {
            lifecycle.recordError("glCreateShader failed")
            return 0
        }
        GLES20.glShaderSource(shader, src)
        GLES20.glCompileShader(shader)
        val ok = IntArray(1)
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, ok, 0)
        if (ok[0] == 0) {
            lifecycle.recordError("Shader compile failed: ${GLES20.glGetShaderInfoLog(shader)}")
            GLES20.glDeleteShader(shader)
            return 0
        }
        return shader
    }

    private fun drawFrame(transparent: Boolean = false) {
        // A previous frame's transparent pass must never leak depth-write-off
        // into this frame's clear (glClear honours the depth write mask) or
        // blend state into the opaque pass.
        GLES20.glDepthMask(true)
        GLES20.glDisable(GLES20.GL_BLEND)
        if (transparent) {
            // Alpha-0 clear: undrawn background keeps a=0 for a transparent
            // PNG; the opaque pass writes a=1 where sprites land.
            GLES20.glClearColor(0f, 0f, 0f, 0f)
        } else {
            GLES20.glClearColor(0.11f, 0.14f, 0.21f, 1f)
        }
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT or GLES20.GL_DEPTH_BUFFER_BIT)
        GLES20.glUseProgram(program)
        GLES20.glEnableVertexAttribArray(aPosLoc)
        GLES20.glEnableVertexAttribArray(aNormalLoc)
        GLES20.glEnableVertexAttribArray(aUvLoc)
        val lt = lightRef.get()
        GLES20.glUniform3f(uLightDirLoc, lt[0], lt[1], lt[2])
        GLES20.glUniform1f(uAmbientLoc, lt[3])

        val frame = frameRef.get() ?: run {
            GLES20.glDisableVertexAttribArray(aPosLoc)
            GLES20.glDisableVertexAttribArray(aNormalLoc)
            GLES20.glDisableVertexAttribArray(aUvLoc)
            return
        }
        val data = frame.data
        val nodeTextures = nodeTexturesRef.get()

        // Frustum planes from this frame's Dart-owned VP. Null (non-finite or
        // degenerate VP) means fail-open: the predicate below keeps everything.
        val planes = extractFrustumPlanes(data, 0)
        val isVisible: (Int) -> Boolean = if (planes == null) {
            { true }
        } else {
            { i ->
                val o = VP_FLOATS + i * NODE_STRIDE
                // Missing/out-of-range mesh or absent AABB => never cull;
                // planDraw's own skip rules still apply downstream.
                val aabb = frame.meshes.getOrNull(data[o + MESH_OFFSET].toInt())
                    ?.let { meshCache[it] }?.aabb
                if (aabb == null) {
                    true
                } else {
                    val radius = transformAabbToSphere(aabb, data, o, sphereCenter)
                    if (radius < 0f) {
                        true // fail-open: non-finite transform inputs
                    } else {
                        sphereVisible(
                            planes, sphereCenter[0], sphereCenter[1], sphereCenter[2], radius
                        )
                    }
                }
            }
        }

        // Resolve, cull, classify and budget the whole frame in one pure pass
        // (SceneGlRendererTransparencyTest + SceneGlRendererCullingTest).
        val plan = planDraw(data, frame.count, frame.meshes, { id ->
            meshCache[id]?.let { SceneGlMeshBudget(it.vertexCount, it.indexCount) }
        }, isVisible)

        // Opaque pass: depth test on, depth write ON, blend OFF (state forced
        // at frame start). Frame order — the depth test resolves visibility.
        for (node in plan.opaque) {
            drawNode(data, frame.meshes, nodeTextures, node.index)
        }

        // Transparent pass: back-to-front so nearer surfaces composite over
        // farther ones; blend ON with depth write OFF so prior depth stays
        // intact for later test-only comparisons. Geometry is still depth
        // TESTED against the opaque depth buffer, so transparents behind
        // opaque surfaces are correctly rejected.
        if (plan.transparent.isNotEmpty()) {
            GLES20.glEnable(GLES20.GL_BLEND)
            GLES20.glBlendFunc(GLES20.GL_SRC_ALPHA, GLES20.GL_ONE_MINUS_SRC_ALPHA)
            GLES20.glDepthMask(false)
            for (node in plan.transparent) {
                drawNode(data, frame.meshes, nodeTextures, node.index)
            }
            // Restore before the frame ends: the next frame's glClear needs
            // depth writes, and the opaque pass must never inherit blend.
            GLES20.glDepthMask(true)
            GLES20.glDisable(GLES20.GL_BLEND)
        }

        publishFrameStats(plan, frame.count)

        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)
        GLES20.glDisableVertexAttribArray(aPosLoc)
        GLES20.glDisableVertexAttribArray(aNormalLoc)
        GLES20.glDisableVertexAttribArray(aUvLoc)
    }

    /**
     * Draws one planned node. [SceneGlRenderer.planDraw] already resolved the
     * mesh and alpha; both lookups are re-checked anyway (belt) so an
     * evicted/never-uploaded VBO skips instead of substituting a builtin.
     */
    private fun drawNode(
        data: FloatArray,
        meshes: List<String>,
        nodeTextures: List<String>,
        nodeIndex: Int
    ) {
        val o = VP_FLOATS + nodeIndex * NODE_STRIDE
        val meshId = meshes.getOrNull(data[o + MESH_OFFSET].toInt()) ?: return
        val mesh = meshCache[meshId] ?: return

        val texKey = nodeTextures.getOrNull(nodeIndex)
        val texId = if (!texKey.isNullOrEmpty()) textureCache[texKey] else null
        if (texId != null) {
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texId)
            GLES20.glUniform1i(uTexLoc, 0)
            GLES20.glUniform1f(uHasTexLoc, 1f)
        } else {
            GLES20.glUniform1f(uHasTexLoc, 0f)
        }

        writeMvp(data, 0, data, o, mvpMatrix)
        GLES20.glUniformMatrix4fv(uMvpLoc, 1, false, mvpMatrix, 0)
        writeNormalMatrix3(data, o, normalMatrix)
        GLES20.glUniformMatrix3fv(uNormalMatrixLoc, 1, false, normalMatrix, 0)
        GLES20.glUniform4f(
            uColorLoc,
            data[o + COLOR_OFFSET],
            data[o + COLOR_OFFSET + 1],
            data[o + COLOR_OFFSET + 2],
            data[o + COLOR_OFFSET + 3]
        )

        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, mesh.vboId)
        GLES20.glVertexAttribPointer(aPosLoc, 3, GLES20.GL_FLOAT, false, 32, 0)
        GLES20.glVertexAttribPointer(aNormalLoc, 3, GLES20.GL_FLOAT, false, 32, 12)
        GLES20.glVertexAttribPointer(aUvLoc, 2, GLES20.GL_FLOAT, false, 32, 24)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLES, 0, mesh.vertexCount)
    }

    fun setLight(lx: Float, ly: Float, lz: Float, ambient: Float) {
        val len = kotlin.math.sqrt((lx * lx + ly * ly + lz * lz).toDouble()).toFloat()
        val nx: Float
        val ny: Float
        val nz: Float
        if (len > 1e-6f && len.isFinite()) {
            nx = lx / len; ny = ly / len; nz = lz / len
        } else {
            nx = 0.4466f; ny = 0.7444f; nz = 0.4963f
        }
        val amb = if (ambient.isFinite()) ambient.coerceIn(0f, 1f) else 0.32f
        lightRef.set(floatArrayOf(nx, ny, nz, amb))
    }

    fun setNodeTextures(textures: List<String>) {
        nodeTexturesRef.set(textures)
    }

    fun queueTextureUpload(texId: String, width: Int, height: Int, rgba: ByteArray) {
        if (width !in 1..512 || height !in 1..512) return
        if (rgba.size != width * height * 4) return
        // A dead render thread never drains glTasks: without this guard every
        // post-failure upload retains its RGBA buffer (up to 1 MB) until the
        // plugin disposes the renderer.
        if (!running.get() || lifecycle.isTerminated) return
        glTasks.add(Runnable { uploadTextureInternal(texId, width, height, rgba) })
    }

    fun queueUnloadUnusedTextures(activeIds: Set<String>) {
        // See queueTextureUpload: no drain means no work, only retention.
        if (!running.get() || lifecycle.isTerminated) return
        glTasks.add(Runnable {
            val it = textureCache.entries.iterator()
            while (it.hasNext()) {
                val e = it.next()
                if (e.key !in activeIds) {
                    GLES20.glDeleteTextures(1, intArrayOf(e.value), 0)
                    it.remove()
                }
            }
            publishCacheStats()
        })
    }

    private fun uploadTextureInternal(texId: String, width: Int, height: Int, rgba: ByteArray) {
        textureCache.remove(texId)?.let { GLES20.glDeleteTextures(1, intArrayOf(it), 0) }
        while (textureCache.size >= 8) {
            val eldest = textureCache.entries.firstOrNull() ?: break
            GLES20.glDeleteTextures(1, intArrayOf(eldest.value), 0)
            textureCache.remove(eldest.key)
        }
        val buf = ByteBuffer.allocateDirect(rgba.size).order(ByteOrder.nativeOrder()).apply {
            put(rgba)
            position(0)
        }
        val ids = IntArray(1)
        GLES20.glGenTextures(1, ids, 0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, ids[0])
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, width, height, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buf)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, 0)
        textureCache[texId] = ids[0]
        publishCacheStats()
    }

    private fun uploadMeshInternal(meshId: String, vertices: FloatArray, indices: ShortArray) {
        meshCache.remove(meshId)?.let { deleteGpuMesh(it) }

        while (meshCache.size >= MAX_CACHED_MESHES) {
            val eldest = meshCache.entries.firstOrNull { !isBuiltin(it.key) } ?: break
            deleteGpuMesh(eldest.value)
            meshCache.remove(eldest.key)
        }

        val expanded = FloatArray(indices.size * 8)
        var out = 0
        var i = 0
        while (i + 2 < indices.size) {
            val i0 = (indices[i].toInt() and 0xFFFF) * 3
            val i1 = (indices[i + 1].toInt() and 0xFFFF) * 3
            val i2 = (indices[i + 2].toInt() and 0xFFFF) * 3
            val x0 = vertices[i0]; val y0 = vertices[i0 + 1]; val z0 = vertices[i0 + 2]
            val x1 = vertices[i1]; val y1 = vertices[i1 + 1]; val z1 = vertices[i1 + 2]
            val x2 = vertices[i2]; val y2 = vertices[i2 + 1]; val z2 = vertices[i2 + 2]
            val e1x = x1 - x0; val e1y = y1 - y0; val e1z = z1 - z0
            val e2x = x2 - x0; val e2y = y2 - y0; val e2z = z2 - z0
            var nx = e1y * e2z - e1z * e2y
            var ny = e1z * e2x - e1x * e2z
            var nz = e1x * e2y - e1y * e2x
            val len = kotlin.math.sqrt((nx * nx + ny * ny + nz * nz).toDouble()).toFloat()
            if (len > 1e-6f) { nx /= len; ny /= len; nz /= len } else { nx = 0f; ny = 0f; nz = 1f }
            val ax = kotlin.math.abs(nx); val ay = kotlin.math.abs(ny); val az = kotlin.math.abs(nz)
            fun uv(x: Float, y: Float, z: Float): Pair<Float, Float> = when {
                ax >= ay && ax >= az -> (y + 0.5f) to (z + 0.5f)
                ay >= ax && ay >= az -> (x + 0.5f) to (z + 0.5f)
                else -> (x + 0.5f) to (y + 0.5f)
            }
            val (u0, v0) = uv(x0, y0, z0)
            val (u1, v1) = uv(x1, y1, z1)
            val (u2, v2) = uv(x2, y2, z2)
            expanded[out++] = x0; expanded[out++] = y0; expanded[out++] = z0
            expanded[out++] = nx; expanded[out++] = ny; expanded[out++] = nz
            expanded[out++] = u0; expanded[out++] = v0
            expanded[out++] = x1; expanded[out++] = y1; expanded[out++] = z1
            expanded[out++] = nx; expanded[out++] = ny; expanded[out++] = nz
            expanded[out++] = u1; expanded[out++] = v1
            expanded[out++] = x2; expanded[out++] = y2; expanded[out++] = z2
            expanded[out++] = nx; expanded[out++] = ny; expanded[out++] = nz
            expanded[out++] = u2; expanded[out++] = v2
            i += 3
        }

        val vboBuf = ByteBuffer.allocateDirect(expanded.size * 4)
            .order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
                put(expanded)
                position(0)
            }

        val ids = IntArray(1)
        GLES20.glGenBuffers(1, ids, 0)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, ids[0])
        GLES20.glBufferData(GLES20.GL_ARRAY_BUFFER, expanded.size * 4, vboBuf, GLES20.GL_STATIC_DRAW)
        GLES20.glBindBuffer(GLES20.GL_ARRAY_BUFFER, 0)

        val budget = meshBudgetForExpandedDraw(indices.size)
        meshCache[meshId] = GpuMesh(
            ids[0],
            vertexCount = budget.drawVertices,
            indexCount = budget.sourceIndices,
            // Local AABB for frustum culling; null (non-finite input, which
            // validateMeshUpload already rejects) fails open downstream.
            aabb = meshAabb(vertices)
        )
        publishCacheStats()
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
        val ids = intArrayOf(mesh.vboId)
        GLES20.glDeleteBuffers(1, ids, 0)
    }

    private fun releaseGl() {
        for (mesh in meshCache.values) {
            deleteGpuMesh(mesh)
        }
        meshCache.clear()
        textureCache.values.forEach { GLES20.glDeleteTextures(1, intArrayOf(it), 0) }
        textureCache.clear()
        statsRef.set(SceneGlFrameStats()) // caches are gone; frame counts are stale
        if (program != 0) {
            GLES20.glDeleteProgram(program)
            program = 0
        }
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (eglPbuffer != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(eglDisplay, eglPbuffer)
            if (eglSurface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(eglDisplay, eglSurface)
            if (eglContext != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(eglDisplay, eglContext)
            EGL14.eglTerminate(eglDisplay)
        }
        // Do NOT call surface.release() — ownership belongs to Flutter TextureRegistry
    }
}
