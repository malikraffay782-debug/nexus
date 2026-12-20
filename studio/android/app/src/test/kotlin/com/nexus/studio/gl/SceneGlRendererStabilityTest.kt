package com.nexus.studio.gl

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SceneGlRendererStabilityTest {
    @Test
    fun meshLimitsAcceptTheLargestDartGeneratedMesh() {
        assertEquals(512, SceneGlRenderer.MAX_VERTICES_PER_MESH)
        assertEquals(1536, SceneGlRenderer.MAX_INDICES_PER_MESH)

        val vertices = FloatArray(SceneGlRenderer.MAX_VERTICES_PER_MESH * 3)
        val indices = ShortArray(SceneGlRenderer.MAX_INDICES_PER_MESH)
        assertNull(SceneGlRenderer.validateMeshUpload(vertices, indices))
    }

    @Test
    fun oversizedAndMalformedMeshesHaveExplicitRejections() {
        val tooManyVertices = FloatArray((SceneGlRenderer.MAX_VERTICES_PER_MESH + 1) * 3)
        val vertexError = SceneGlRenderer.validateMeshUpload(tooManyVertices, shortArrayOf(0, 1, 2))
        assertNotNull(vertexError)
        assertTrue(vertexError!!.contains("vertices"))

        val tooManyIndices = ShortArray(SceneGlRenderer.MAX_INDICES_PER_MESH + 3)
        val indexError = SceneGlRenderer.validateMeshUpload(FloatArray(9), tooManyIndices)
        assertNotNull(indexError)
        assertTrue(indexError!!.contains("indices"))

        val badIndex = SceneGlRenderer.validateMeshUpload(
            floatArrayOf(0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f, 0f),
            shortArrayOf(0, 1, 3)
        )
        assertNotNull(badIndex)
        assertTrue(badIndex!!.contains("outside"))

        val nonFinite = SceneGlRenderer.validateMeshUpload(
            floatArrayOf(0f, Float.NaN, 0f, 1f, 0f, 0f, 0f, 1f, 0f),
            shortArrayOf(0, 1, 2)
        )
        assertNotNull(nonFinite)
        assertTrue(nonFinite!!.contains("finite"))
    }

    @Test
    fun emptyAndMalformedShapesHaveExplicitRejections() {
        // Zero-vertex / zero-index uploads must never reach glBufferData.
        val noVertices = SceneGlRenderer.validateMeshUpload(FloatArray(0), shortArrayOf(0, 1, 2))
        assertNotNull(noVertices)
        assertTrue(noVertices!!.contains("empty"))

        val noIndices = SceneGlRenderer.validateMeshUpload(FloatArray(9), ShortArray(0))
        assertNotNull(noIndices)
        assertTrue(noIndices!!.contains("empty"))

        // 8 floats is not a whole xyz triple; 2 indices is not a whole triangle.
        val oddVertices = SceneGlRenderer.validateMeshUpload(FloatArray(8), shortArrayOf(0, 1, 2))
        assertNotNull(oddVertices)
        assertTrue(oddVertices!!.contains("triples"))

        val incomplete = SceneGlRenderer.validateMeshUpload(FloatArray(9), shortArrayOf(0, 1))
        assertNotNull(incomplete)
        assertTrue(incomplete!!.contains("complete triangles"))
    }

    @Test
    fun expandedMeshBudgetDoesNotMultiplyVertexCountAgain() {
        // A 36-index cube becomes 36 expanded vertices, not 108. The source
        // index budget remains 36 as well; both values are used by drawFrame.
        val budget = meshBudgetForExpandedDraw(36)
        assertEquals(36, budget.drawVertices)
        assertEquals(36, budget.sourceIndices)
        assertTrue(budget.drawVertices < 36 * 3)
    }
}
