package com.nexus.studio.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.sqrt

/**
 * Pure-JVM tests for view-frustum culling: Gribb-Hartmann plane extraction,
 * conservative sphere tests, AABB->sphere transforms under rotation/scale,
 * fail-open behaviour, and the cull-vs-budget interplay with planDraw's
 * transparency rules (SceneGlRendererTransparencyTest locks the rest).
 *
 * Packed layout literals (must match SceneGlFramePacker / NODE_STRIDE 21):
 * model 0..15, rgba at 16..19 (alpha = 19), mesh-table slot at 20.
 */
class SceneGlRendererCullingTest {

    // ---------- helpers ----------

    private fun identityVp(): FloatArray = floatArrayOf(
        1f, 0f, 0f, 0f,
        0f, 1f, 0f, 0f,
        0f, 0f, 1f, 0f,
        0f, 0f, 0f, 1f
    )

    /** Column-major GL perspective (camera looks down -z), same as #71. */
    private fun perspectiveVp(aspect: Float, f: Float, near: Float, far: Float): FloatArray {
        val vp = FloatArray(16)
        vp[0] = f / aspect
        vp[5] = f
        vp[10] = (far + near) / (near - far)
        vp[11] = -1f
        vp[14] = 2f * far * near / (near - far)
        vp[15] = 0f
        return vp
    }

    private fun identityModel(): FloatArray = floatArrayOf(
        1f, 0f, 0f, 0f,
        0f, 1f, 0f, 0f,
        0f, 0f, 1f, 0f,
        0f, 0f, 0f, 1f
    )

    private fun translationModel(tx: Float, ty: Float, tz: Float): FloatArray =
        identityModel().also {
            it[12] = tx
            it[13] = ty
            it[14] = tz
        }

    /** 90-degree rotation about z (column-major). */
    private fun rotationZ90Model(): FloatArray = floatArrayOf(
        0f, 1f, 0f, 0f,
        -1f, 0f, 0f, 0f,
        0f, 0f, 1f, 0f,
        0f, 0f, 0f, 1f
    )

    private fun scaleModel(sx: Float, sy: Float, sz: Float): FloatArray =
        identityModel().also {
            it[0] = sx
            it[5] = sy
            it[10] = sz
        }

    private fun newData(count: Int) =
        FloatArray(SceneGlRenderer.VP_FLOATS + count * SceneGlRenderer.NODE_STRIDE)

    private fun putNode(
        data: FloatArray,
        i: Int,
        alpha: Float,
        meshIdx: Int,
        vp: FloatArray = identityVp()
    ) {
        vp.copyInto(data, 0)
        val o = SceneGlRenderer.VP_FLOATS + i * SceneGlRenderer.NODE_STRIDE
        data[o] = 1f
        data[o + 5] = 1f
        data[o + 10] = 1f
        data[o + 15] = 1f
        data[o + 12] = 0f
        data[o + 13] = 0f
        data[o + 14] = 0f
        data[o + 16] = 1f
        data[o + 17] = 1f
        data[o + 18] = 1f
        data[o + 19] = alpha
        data[o + 20] = meshIdx.toFloat()
    }

    // ---------- plane extraction ----------

    @Test
    fun extractFrustumPlanes_identityValuesAreUnitAndCorrect() {
        val planes = SceneGlRenderer.extractFrustumPlanes(identityVp(), 0)
        requireNotNull(planes)
        // left = row0 + row3 = (1,0,0,1); right = row3 - row0 = (-1,0,0,1);
        // bottom = (0,1,0,1); top = (0,-1,0,1);
        // GL near = row2 + row3 = (0,0,1,1); far = row3 - row2 = (0,0,-1,1).
        val expected = floatArrayOf(
            1f, 0f, 0f, 1f,
            -1f, 0f, 0f, 1f,
            0f, 1f, 0f, 1f,
            0f, -1f, 0f, 1f,
            0f, 0f, 1f, 1f,
            0f, 0f, -1f, 1f
        )
        for (i in expected.indices) {
            assertEquals("plane coefficient $i", expected[i], planes[i], 1e-6f)
        }
        // Normals are unit length (d excluded from normalization).
        for (p in 0 until 6) {
            val len = sqrt(
                planes[p * 4] * planes[p * 4] +
                    planes[p * 4 + 1] * planes[p * 4 + 1] +
                    planes[p * 4 + 2] * planes[p * 4 + 2]
            )
            assertEquals("plane $p normal length", 1f, len, 1e-5f)
        }
    }

    @Test
    fun extractFrustumPlanes_nonFiniteOrDegenerateReturnsNull() {
        // NaN anywhere in the VP header.
        val nanVp = identityVp()
        nanVp[10] = Float.NaN
        assertNull(SceneGlRenderer.extractFrustumPlanes(nanVp, 0))

        // Infinity in a row-3 slot.
        val infVp = identityVp()
        infVp[15] = Float.POSITIVE_INFINITY
        assertNull(SceneGlRenderer.extractFrustumPlanes(infVp, 0))

        // All-zero VP: every plane normal degenerates.
        assertNull(SceneGlRenderer.extractFrustumPlanes(FloatArray(16), 0))

        // Too short for the header.
        assertNull(SceneGlRenderer.extractFrustumPlanes(FloatArray(8), 0))
    }

    @Test
    fun extractFrustumPlanes_perspectiveNearFarBoundaries() {
        val vp = perspectiveVp(aspect = 1f, f = 1f, near = 1f, far = 100f)
        val planes = SceneGlRenderer.extractFrustumPlanes(vp, 0)
        requireNotNull(planes)

        // Perspective matrix with these params: near plane at z = -1,
        // far plane at z = -100 (GL depth range [-1, 1]).
        fun sphereAt(z: Float, radius: Float) =
            SceneGlRenderer.sphereVisible(planes, 0f, 0f, z, radius)

        assertTrue("on the near plane must stay visible", sphereAt(-1f, 0.05f))
        assertTrue("just inside the frustum", sphereAt(-50f, 1f))
        assertTrue("just inside the far plane", sphereAt(-99f, 1f))
        assertFalse("fully between camera and near plane", sphereAt(-0.5f, 0.1f))
        assertFalse("fully beyond the far plane", sphereAt(-150f, 1f))
    }

    // ---------- sphere-vs-frustum ----------

    @Test
    fun sphereVisible_insideOutsideStraddling() {
        val planes = SceneGlRenderer.extractFrustumPlanes(identityVp(), 0)
        requireNotNull(planes)

        // Identity VP => frustum is the [-1,1] cube.
        assertTrue(SceneGlRenderer.sphereVisible(planes, 0f, 0f, 0f, 0.5f))
        assertTrue("straddling the +x face", SceneGlRenderer.sphereVisible(planes, 1f, 0f, 0f, 0.5f))
        assertTrue("straddling the -z face", SceneGlRenderer.sphereVisible(planes, 0f, 0f, -1f, 0.5f))
        assertFalse("fully beyond +x", SceneGlRenderer.sphereVisible(planes, 5f, 0f, 0f, 0.5f))
        assertFalse("fully beyond -z", SceneGlRenderer.sphereVisible(planes, 0f, 0f, -2f, 0.1f))
        assertFalse("fully beyond +y", SceneGlRenderer.sphereVisible(planes, 0f, 3f, 0f, 0.5f))
        // Just barely outside but within slack+radius stays visible (conservative).
        assertTrue(SceneGlRenderer.sphereVisible(planes, 1.4f, 0f, 0f, 0.5f))
    }

    @Test
    fun sphereVisible_failOpenOnUnusableInputs() {
        val planes = SceneGlRenderer.extractFrustumPlanes(identityVp(), 0)
        requireNotNull(planes)

        // Negative radius (AABB transform sentinel) => keep the node.
        assertTrue(SceneGlRenderer.sphereVisible(planes, 5f, 0f, 0f, -1f))
        // Non-finite center or radius => keep.
        assertTrue(SceneGlRenderer.sphereVisible(planes, Float.NaN, 0f, 0f, 0.5f))
        assertTrue(SceneGlRenderer.sphereVisible(planes, 0f, 0f, Float.POSITIVE_INFINITY, 0.5f))
        assertTrue(SceneGlRenderer.sphereVisible(planes, 5f, 0f, 0f, Float.NaN))
        // Short / non-finite plane arrays => keep.
        assertTrue(SceneGlRenderer.sphereVisible(FloatArray(8), 5f, 0f, 0f, 0.5f))
        val badPlanes = planes.clone()
        badPlanes[4] = Float.NaN
        assertTrue(SceneGlRenderer.sphereVisible(badPlanes, 5f, 0f, 0f, 0.5f))
    }

    // ---------- AABB and sphere transform ----------

    @Test
    fun meshAabb_minMaxAndFailOpen() {
        val aabb = SceneGlRenderer.meshAabb(
            floatArrayOf(
                -1f, -2f, -3f,
                1f, 4f, 3f,
                0f, -5f, 1f
            )
        )
        requireNotNull(aabb)
        assertArrayEquals(floatArrayOf(-1f, -5f, -3f, 1f, 4f, 3f), aabb)

        // Single vertex is a valid degenerate box.
        val point = SceneGlRenderer.meshAabb(floatArrayOf(2f, 2f, 2f))
        requireNotNull(point)
        assertArrayEquals(floatArrayOf(2f, 2f, 2f, 2f, 2f, 2f), point)

        assertNull(SceneGlRenderer.meshAabb(FloatArray(0)))
        assertNull(SceneGlRenderer.meshAabb(floatArrayOf(1f, 2f))) // not a triple
        assertNull(SceneGlRenderer.meshAabb(floatArrayOf(0f, Float.NaN, 0f)))
        assertNull(SceneGlRenderer.meshAabb(floatArrayOf(0f, Float.POSITIVE_INFINITY, 0f)))
    }

    private fun assertArrayEquals(expected: FloatArray, actual: FloatArray) {
        assertEquals(expected.size, actual.size)
        for (i in expected.indices) {
            assertEquals("index $i", expected[i], actual[i], 1e-6f)
        }
    }

    @Test
    fun transformAabbToSphere_identity() {
        val aabb = floatArrayOf(-1f, -2f, -3f, 1f, 2f, 3f)
        val center = FloatArray(3)
        val radius = SceneGlRenderer.transformAabbToSphere(aabb, identityModel(), 0, center)
        assertEquals(0f, center[0], 1e-6f)
        assertEquals(0f, center[1], 1e-6f)
        assertEquals(0f, center[2], 1e-6f)
        assertEquals(sqrt(14f), radius, 1e-5f)
    }

    @Test
    fun transformAabbToSphere_translationMovesCenterKeepsRadius() {
        val aabb = floatArrayOf(-1f, -2f, -3f, 1f, 2f, 3f)
        val center = FloatArray(3)
        val radius = SceneGlRenderer.transformAabbToSphere(
            aabb, translationModel(10f, -4f, 2f), 0, center
        )
        assertEquals(10f, center[0], 1e-6f)
        assertEquals(-4f, center[1], 1e-6f)
        assertEquals(2f, center[2], 1e-6f)
        assertEquals(sqrt(14f), radius, 1e-5f)
    }

    @Test
    fun transformAabbToSphere_rotationPreservesRadius() {
        // A sphere around the center is rotation-invariant; a world-space
        // AABB would inflate under rotation — this is why the sphere form
        // is used for the cull test.
        val aabb = floatArrayOf(-1f, -2f, -3f, 1f, 2f, 3f)
        val center = FloatArray(3)
        val radius = SceneGlRenderer.transformAabbToSphere(
            aabb, rotationZ90Model(), 0, center
        )
        assertEquals(sqrt(14f), radius, 1e-5f)
        // Center at the origin rotates to the origin.
        assertEquals(0f, center[0], 1e-6f)
        assertEquals(0f, center[1], 1e-6f)
        assertEquals(0f, center[2], 1e-6f)

        // Off-center box: center rotates 90° about z: (x,y) -> (-y,x).
        val offCenter = floatArrayOf(0f, 0f, 0f, 2f, 4f, 6f)
        SceneGlRenderer.transformAabbToSphere(offCenter, rotationZ90Model(), 0, center)
        assertEquals(-2f, center[0], 1e-6f) // -(y) with y=2
        assertEquals(1f, center[1], 1e-6f)  // x=1
        assertEquals(3f, center[2], 1e-6f)
    }

    @Test
    fun transformAabbToSphere_nonUniformScaleExactRadius() {
        // Unit box under scale(3,1,1): corners at (+-1.5, +-0.5, +-0.5).
        val aabb = floatArrayOf(-0.5f, -0.5f, -0.5f, 0.5f, 0.5f, 0.5f)
        val center = FloatArray(3)
        val radius = SceneGlRenderer.transformAabbToSphere(
            aabb, scaleModel(3f, 1f, 1f), 0, center
        )
        assertEquals(0f, center[0], 1e-6f)
        assertEquals(sqrt(2.75f), radius, 1e-5f)
        assertTrue("scale must not shrink the bounds", radius > 0.86f)
    }

    @Test
    fun transformAabbToSphere_nonFiniteInputsFailOpen() {
        val aabb = floatArrayOf(-1f, -1f, -1f, 1f, 1f, 1f)
        val center = FloatArray(3)

        val nanModel = identityModel()
        nanModel[0] = Float.NaN
        assertEquals(-1f, SceneGlRenderer.transformAabbToSphere(aabb, nanModel, 0, center), 0f)

        val infModel = identityModel()
        infModel[12] = Float.POSITIVE_INFINITY
        assertEquals(-1f, SceneGlRenderer.transformAabbToSphere(aabb, infModel, 0, center), 0f)

        assertEquals(
            -1f,
            SceneGlRenderer.transformAabbToSphere(
                floatArrayOf(0f, 0f, 0f, Float.NaN, 1f, 1f), identityModel(), 0, center
            ),
            0f
        )
        assertEquals(-1f, SceneGlRenderer.transformAabbToSphere(FloatArray(3), identityModel(), 0, center), 0f)
        assertEquals(-1f, SceneGlRenderer.transformAabbToSphere(aabb, FloatArray(8), 0, center), 0f)
    }

    // ---------- cull vs budget / transparency interplay ----------

    @Test
    fun planDraw_defaultPredicateNeverCulls() {
        val data = newData(3)
        putNode(data, 0, alpha = 1f, meshIdx = 0)
        putNode(data, 1, alpha = 0.5f, meshIdx = 0)
        putNode(data, 2, alpha = 1f, meshIdx = 0)
        val plan = SceneGlRenderer.planDraw(
            data, 3, listOf("m0"),
            { SceneGlMeshBudget(100, 100) }
        )
        assertEquals(0, plan.culled)
        assertEquals(2, plan.opaque.size)
        assertEquals(1, plan.transparent.size)
        assertEquals(300, plan.totalDrawVertices)
    }

    @Test
    fun planDraw_culledHugeNodeFreesBudgetForVisibleNodes() {
        // Without culling, the frame-order-first huge opaque would take the
        // whole budget and the second node would be dropped.
        val data = newData(2)
        putNode(data, 0, alpha = 1f, meshIdx = 0) // huge, off-screen
        putNode(data, 1, alpha = 1f, meshIdx = 1)  // small, on-screen
        val meshes = listOf("huge", "ok")
        val stats: (String) -> SceneGlMeshBudget? = { id ->
            if (id == "huge") SceneGlMeshBudget(50_000, 50_000) else SceneGlMeshBudget(30_000, 30_000)
        }

        val plan = SceneGlRenderer.planDraw(data, 2, meshes, stats) { i -> i != 0 }

        assertEquals(1, plan.culled)
        assertEquals(listOf(1), plan.opaque.map { it.index })
        assertEquals(30_000, plan.totalDrawVertices)
        assertEquals(30_000, plan.totalSourceIndices)
        assertTrue(plan.totalDrawVertices <= SceneGlRenderer.MAX_VERTS_PER_FRAME)
    }

    @Test
    fun planDraw_cullPreservesTransparencyPartitionAndSort() {
        val data = newData(5)
        putNode(data, 0, alpha = 0.5f, meshIdx = 0) // transparent z=0 -> sorted first (frame order)
        putNode(data, 1, alpha = 0.5f, meshIdx = 0) // transparent, CULLED
        putNode(data, 2, alpha = 1f, meshIdx = 0)   // opaque
        putNode(data, 3, alpha = 0.5f, meshIdx = 0) // transparent z=0 tie with 0
        putNode(data, 4, alpha = 1f, meshIdx = 0)   // opaque, CULLED
        val plan = SceneGlRenderer.planDraw(
            data, 5, listOf("m0"),
            { SceneGlMeshBudget(100, 100) },
            { i -> i != 1 && i != 4 }
        )

        assertEquals(2, plan.culled)
        assertEquals(listOf(2), plan.opaque.map { it.index }) // frame order kept, culled gone
        // Stable back-to-front among survivors: equal depths keep frame order.
        assertEquals(listOf(0, 3), plan.transparent.map { it.index })
        assertEquals(300, plan.totalDrawVertices)
    }

    @Test
    fun planDraw_cullRunsBeforeMeshAndAlphaRules() {
        val data = newData(3)
        putNode(data, 0, alpha = 1f, meshIdx = 99) // off-screen, corrupt slot => culled
        putNode(data, 1, alpha = 1f, meshIdx = 99) // on-screen, corrupt slot => skipped, not culled
        putNode(data, 2, alpha = 1f, meshIdx = 0)   // visible and valid
        val meshes = listOf("m0")

        val plan = SceneGlRenderer.planDraw(
            data, 3, meshes,
            { SceneGlMeshBudget(100, 100) },
            { i -> i != 0 }
        )

        assertEquals(1, plan.culled)
        assertEquals(listOf(2), plan.opaque.map { it.index })
        assertEquals(100, plan.totalDrawVertices)
    }

    @Test
    fun planDraw_hiddenNodeOffScreenCountsAsCulledNotDrawn() {
        // Cull runs before alpha classification: an off-screen hidden node is
        // reported as culled and still consumes nothing.
        val data = newData(2)
        putNode(data, 0, alpha = 0f, meshIdx = 0) // hidden AND off-screen
        putNode(data, 1, alpha = 1f, meshIdx = 0)
        val plan = SceneGlRenderer.planDraw(
            data, 2, listOf("m0"),
            { SceneGlMeshBudget(100, 100) },
            { i -> i != 0 }
        )
        assertEquals(1, plan.culled)
        assertEquals(listOf(1), plan.opaque.map { it.index })
        assertTrue(plan.transparent.isEmpty())
        assertEquals(100, plan.totalDrawVertices)
    }
}
