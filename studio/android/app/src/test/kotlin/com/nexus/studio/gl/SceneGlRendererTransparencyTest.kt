package com.nexus.studio.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure-JVM tests for the transparency planning core: alpha classification,
 * view-depth ordering, partition rules, and shared frame-budget accounting.
 * No EGL/GLES — same companion-only pattern as SceneGlRendererMvpTest.
 *
 * Packed layout literals (must match SceneGlFramePacker / NODE_STRIDE 21):
 * model 0..15, rgba at 16..19 (alpha = 19), mesh-table slot at 20.
 */
class SceneGlRendererTransparencyTest {

    private val defaultBudget = SceneGlMeshBudget(100, 100)
    private val defaultStats: (String) -> SceneGlMeshBudget? = { defaultBudget }

    private fun identityVp(): FloatArray = floatArrayOf(
        1f, 0f, 0f, 0f,
        0f, 1f, 0f, 0f,
        0f, 0f, 1f, 0f,
        0f, 0f, 0f, 1f
    )

    /** Column-major GL perspective (camera looks down -z). */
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

    private fun newData(count: Int) =
        FloatArray(SceneGlRenderer.VP_FLOATS + count * SceneGlRenderer.NODE_STRIDE)

    /** Identity model + translation, rgb=1, given alpha, mesh slot. */
    private fun putNode(
        data: FloatArray,
        i: Int,
        tz: Float,
        alpha: Float,
        meshIdx: Int,
        vp: FloatArray = identityVp()
    ) {
        // Header (view-projection) lives at 0..15 of the same array.
        vp.copyInto(data, 0)
        val o = SceneGlRenderer.VP_FLOATS + i * SceneGlRenderer.NODE_STRIDE
        data[o] = 1f
        data[o + 5] = 1f
        data[o + 10] = 1f
        data[o + 15] = 1f
        data[o + 12] = 0f
        data[o + 13] = 0f
        data[o + 14] = tz
        data[o + 16] = 1f
        data[o + 17] = 1f
        data[o + 18] = 1f
        data[o + 19] = alpha
        data[o + 20] = meshIdx.toFloat()
    }

    // ---------- classifyAlpha ----------

    @Test
    fun classifyAlpha_truthTable() {
        // OPAQUE: >= 1 (over-range must never reach the blend equation).
        assertEquals(AlphaClass.OPAQUE, SceneGlRenderer.classifyAlpha(1f))
        assertEquals(AlphaClass.OPAQUE, SceneGlRenderer.classifyAlpha(1.5f))
        assertEquals(AlphaClass.OPAQUE, SceneGlRenderer.classifyAlpha(100f))
        // Non-finite: defensive OPAQUE (frameContractValid already rejects these).
        assertEquals(AlphaClass.OPAQUE, SceneGlRenderer.classifyAlpha(Float.NaN))
        assertEquals(AlphaClass.OPAQUE, SceneGlRenderer.classifyAlpha(Float.POSITIVE_INFINITY))
        assertEquals(AlphaClass.OPAQUE, SceneGlRenderer.classifyAlpha(Float.NEGATIVE_INFINITY))
        // HIDDEN: <= 0 (incl. -0.0f).
        assertEquals(AlphaClass.HIDDEN, SceneGlRenderer.classifyAlpha(0f))
        assertEquals(AlphaClass.HIDDEN, SceneGlRenderer.classifyAlpha(-0.0f))
        assertEquals(AlphaClass.HIDDEN, SceneGlRenderer.classifyAlpha(-0.5f))
        // TRANSPARENT: strictly between 0 and 1.
        assertEquals(AlphaClass.TRANSPARENT, SceneGlRenderer.classifyAlpha(0.5f))
        assertEquals(AlphaClass.TRANSPARENT, SceneGlRenderer.classifyAlpha(0.999f))
        assertEquals(AlphaClass.TRANSPARENT, SceneGlRenderer.classifyAlpha(0.0000001f))
        // Largest float strictly below 1 (1f - Float.MIN_VALUE rounds back to 1f).
        assertEquals(AlphaClass.TRANSPARENT, SceneGlRenderer.classifyAlpha(0.9999999f))
    }

    // ---------- partition ----------

    @Test
    fun planDraw_partitionsOpaqueTransparentHidden_andTotalsExcludeHidden() {
        val data = newData(4)
        putNode(data, 0, tz = 0f, alpha = 1f, meshIdx = 0)       // opaque
        putNode(data, 1, tz = 1f, alpha = 0.5f, meshIdx = 0)     // transparent
        putNode(data, 2, tz = 2f, alpha = 0f, meshIdx = 0)       // hidden
        putNode(data, 3, tz = 3f, alpha = 0.999f, meshIdx = 0)   // transparent
        val meshes = listOf("m0")

        val plan = SceneGlRenderer.planDraw(data, 4, meshes, defaultStats)

        assertEquals(listOf(0), plan.opaque.map { it.index })
        assertEquals(setOf(1, 3), plan.transparent.map { it.index }.toSet())
        // Hidden node consumes no budget: 3 visible nodes (1 opaque + 2
        // transparent) * 100; node 2's slot is never counted.
        assertEquals(300, plan.totalDrawVertices)
        assertEquals(300, plan.totalSourceIndices)
    }

    @Test
    fun planDraw_opaqueKeepsFrameOrder_transparentExcludedFromFrameOrder() {
        val data = newData(5)
        putNode(data, 0, tz = 0f, alpha = 0.5f, meshIdx = 0) // transp
        putNode(data, 1, tz = 0f, alpha = 1f, meshIdx = 0)   // opaque
        putNode(data, 2, tz = 0f, alpha = 0.5f, meshIdx = 0) // transp
        putNode(data, 3, tz = 0f, alpha = 1f, meshIdx = 0)   // opaque
        putNode(data, 4, tz = 0f, alpha = 1f, meshIdx = 0)   // opaque

        val plan = SceneGlRenderer.planDraw(data, 5, listOf("m0"), defaultStats)

        // Opaque draws in frame order regardless of transparent interleaving.
        assertEquals(listOf(1, 3, 4), plan.opaque.map { it.index })
        assertEquals(2, plan.transparent.size)
    }

    @Test
    fun planDraw_zeroCountYieldsEmptyPlan() {
        val plan = SceneGlRenderer.planDraw(newData(0), 0, emptyList(), defaultStats)
        assertTrue(plan.opaque.isEmpty())
        assertTrue(plan.transparent.isEmpty())
        assertEquals(0, plan.totalDrawVertices)
        assertEquals(0, plan.totalSourceIndices)
    }

    // ---------- back-to-front sort ----------

    @Test
    fun planDraw_transparentSortedFarthestFirst_andStableForEqualDepth() {
        // Identity VP => NDC depth == model tz.
        val data = newData(5)
        putNode(data, 0, tz = 0.2f, alpha = 0.5f, meshIdx = 0)
        putNode(data, 1, tz = 0.9f, alpha = 0.5f, meshIdx = 0)
        putNode(data, 2, tz = 0.5f, alpha = 0.5f, meshIdx = 0)
        putNode(data, 3, tz = 0.9f, alpha = 0.5f, meshIdx = 0) // tie with idx1
        putNode(data, 4, tz = 0.1f, alpha = 1f, meshIdx = 0)   // opaque, ignored by sort

        val plan = SceneGlRenderer.planDraw(data, 5, listOf("m0"), defaultStats)

        // Farthest (largest depth) first; the tie (1 vs 3) keeps frame order.
        assertEquals(listOf(1, 3, 2, 0), plan.transparent.map { it.index })
        val depths = plan.transparent.map { it.depth }
        for (i in 1 until depths.size) {
            assertTrue("depths must be non-increasing: $depths", depths[i - 1] >= depths[i])
        }
        assertEquals(0.9f, plan.transparent[0].depth, 1e-6f)
        assertEquals(0.5f, plan.transparent[2].depth, 1e-6f)
    }

    @Test
    fun nodeViewDepth_perspectiveIsMonotonic_andBehindCameraIsFarthest() {
        val vp = perspectiveVp(aspect = 1f, f = 1f, near = 1f, far = 100f)
        val data = newData(1)

        fun depthAt(tz: Float): Float {
            val model = FloatArray(16)
            model[0] = 1f; model[5] = 1f; model[10] = 1f; model[15] = 1f
            model[14] = tz
            return SceneGlRenderer.nodeViewDepth(vp, 0, model, 0)
        }

        val far = depthAt(-10f)
        val near = depthAt(-2f)
        assertTrue("farther must sort larger: far=$far near=$near", far > near)
        assertTrue(near > 0f && far < 1f)
        // Origin at/behind the eye (clip.w <= 0) => +Infinity (drawn first).
        assertEquals(Float.POSITIVE_INFINITY, depthAt(5f), 0f)
        assertEquals(Float.POSITIVE_INFINITY, depthAt(0f), 0f) // clip.w == 0
    }

    // ---------- budget accounting ----------

    @Test
    fun planDraw_budgetSharedOpaqueFirstThenTransparent() {
        val big = SceneGlMeshBudget(20_000, 20_000)
        val stats: (String) -> SceneGlMeshBudget? = { big }
        val data = newData(3)
        putNode(data, 0, tz = 0f, alpha = 1f, meshIdx = 0)     // opaque, fits
        putNode(data, 1, tz = 0f, alpha = 1f, meshIdx = 0)     // opaque, 40k > 32768
        putNode(data, 2, tz = 9f, alpha = 0.5f, meshIdx = 0)   // transparent, no room left

        val plan = SceneGlRenderer.planDraw(data, 3, listOf("m0"), stats)

        assertEquals(listOf(0), plan.opaque.map { it.index })
        assertTrue(plan.transparent.isEmpty())
        assertEquals(20_000, plan.totalDrawVertices)
        assertEquals(20_000, plan.totalSourceIndices)
        assertTrue(plan.totalDrawVertices <= SceneGlRenderer.MAX_VERTS_PER_FRAME)
        assertTrue(plan.totalSourceIndices <= SceneGlRenderer.MAX_INDICES_PER_FRAME)
    }

    @Test
    fun planDraw_transparentUsesRemainingBudgetAfterOpaque() {
        val stats: (String) -> SceneGlMeshBudget? = {
            SceneGlMeshBudget(30_000, 30_000)
        }
        val data = newData(2)
        putNode(data, 0, tz = 0f, alpha = 1f, meshIdx = 0)     // opaque 30000
        putNode(data, 1, tz = 5f, alpha = 0.5f, meshIdx = 0)   // transparent 30000 > remaining 2768

        val plan = SceneGlRenderer.planDraw(data, 2, listOf("m0"), stats)

        assertEquals(listOf(0), plan.opaque.map { it.index })
        assertTrue(plan.transparent.isEmpty())
        assertEquals(30_000, plan.totalDrawVertices)
    }

    @Test
    fun planDraw_allSmallNodesFit_andTotalsMatchSum() {
        val data = newData(6)
        for (i in 0 until 6) {
            putNode(data, i, tz = i.toFloat(), alpha = if (i % 2 == 0) 1f else 0.5f, meshIdx = 0)
        }
        val plan = SceneGlRenderer.planDraw(data, 6, listOf("m0"), defaultStats)
        assertEquals(3, plan.opaque.size)
        assertEquals(3, plan.transparent.size)
        assertEquals(600, plan.totalDrawVertices)
        assertEquals(600, plan.totalSourceIndices)
    }

    @Test
    fun planDraw_hiddenHugeMeshConsumesNoBudget() {
        val stats: (String) -> SceneGlMeshBudget? = { id ->
            if (id == "huge") SceneGlMeshBudget(50_000, 50_000) else defaultBudget
        }
        val data = newData(2)
        putNode(data, 0, tz = 0f, alpha = 0f, meshIdx = 0)       // hidden, huge mesh
        putNode(data, 1, tz = 0f, alpha = 1f, meshIdx = 1)       // visible, small mesh

        val plan = SceneGlRenderer.planDraw(data, 2, listOf("huge", "visible"), stats)

        assertEquals(listOf(1), plan.opaque.map { it.index })
        assertEquals(100, plan.totalDrawVertices)
        assertEquals(100, plan.totalSourceIndices)
    }

    // ---------- skip rules (unchanged contract) ----------

    @Test
    fun planDraw_skipsOutOfRangeMeshSlotAndUncachedMesh() {
        val data = newData(3)
        putNode(data, 0, tz = 0f, alpha = 1f, meshIdx = 0) // resolvable
        putNode(data, 1, tz = 0f, alpha = 1f, meshIdx = 9) // out-of-range slot
        putNode(data, 2, tz = 0f, alpha = 1f, meshIdx = 1) // in table, uncached (null stats)
        val meshes = listOf("m0", "ghost")
        val stats: (String) -> SceneGlMeshBudget? = { id -> if (id == "m0") defaultBudget else null }

        val plan = SceneGlRenderer.planDraw(data, 3, meshes, stats)

        assertEquals(listOf(0), plan.opaque.map { it.index })
        assertTrue(plan.transparent.isEmpty())
        assertEquals(100, plan.totalDrawVertices)
    }

    @Test
    fun planDraw_skipsUncachedTransparentBeforeBudgeting() {
        val data = newData(2)
        putNode(data, 0, tz = 0f, alpha = 0.5f, meshIdx = 1) // transparent but uncached
        putNode(data, 1, tz = 0f, alpha = 1f, meshIdx = 0)   // opaque, cached
        val stats: (String) -> SceneGlMeshBudget? = { id -> if (id == "m0") defaultBudget else null }

        val plan = SceneGlRenderer.planDraw(data, 2, listOf("m0", "ghost"), stats)

        assertTrue(plan.transparent.isEmpty())
        assertEquals(listOf(1), plan.opaque.map { it.index })
        assertEquals(100, plan.totalDrawVertices)
    }
}
