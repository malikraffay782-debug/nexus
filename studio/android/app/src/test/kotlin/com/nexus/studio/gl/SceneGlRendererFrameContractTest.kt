package com.nexus.studio.gl

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The packed-frame contract between `SceneGlFramePacker` (Dart) and the
 * render thread. A frame that breaks it must be rejected before it reaches
 * `glDrawArrays` — drawing garbage is worse than drawing nothing, and the
 * plugin reports the rejection as a FRAME error so Dart can fall back.
 */
class SceneGlRendererFrameContractTest {
    private fun validFrame(count: Int): FloatArray =
        FloatArray(SceneGlRenderer.VP_FLOATS + count * SceneGlRenderer.NODE_STRIDE)

    @Test
    fun acceptsAWellFormedFrame() {
        assertTrue(SceneGlRenderer.frameContractValid(validFrame(3), 3))
        assertTrue(SceneGlRenderer.frameContractValid(validFrame(0), 0))
        assertTrue(
            SceneGlRenderer.frameContractValid(
                validFrame(SceneGlRenderer.MAX_NODES_PER_FRAME),
                SceneGlRenderer.MAX_NODES_PER_FRAME
            )
        )
    }

    @Test
    fun rejectsNegativeOrOversizedNodeCounts() {
        assertFalse(SceneGlRenderer.frameContractValid(validFrame(1), -1))
        assertFalse(
            SceneGlRenderer.frameContractValid(
                validFrame(SceneGlRenderer.MAX_NODES_PER_FRAME + 1),
                SceneGlRenderer.MAX_NODES_PER_FRAME + 1
            )
        )
    }

    @Test
    fun rejectsDataShorterThanTheDeclaredRecordCount() {
        // Header promises 4 records but only 2 are present: reading past the
        // array would be an AIOOBE on the render thread.
        val data = FloatArray(SceneGlRenderer.VP_FLOATS + 2 * SceneGlRenderer.NODE_STRIDE)
        assertFalse(SceneGlRenderer.frameContractValid(data, 4))
    }

    @Test
    fun rejectsNonFiniteValuesAnywhereInTheUsedRange() {
        val nan = validFrame(2)
        nan[SceneGlRenderer.VP_FLOATS + 12] = Float.NaN // a model translation
        assertFalse(SceneGlRenderer.frameContractValid(nan, 2))

        val inf = validFrame(2)
        inf[0] = Float.POSITIVE_INFINITY // the VP header
        assertFalse(SceneGlRenderer.frameContractValid(inf, 2))

        val negInf = validFrame(1)
        negInf[SceneGlRenderer.VP_FLOATS + SceneGlRenderer.NODE_STRIDE - 1] =
            Float.NEGATIVE_INFINITY // the mesh-table slot of record 1
        assertFalse(SceneGlRenderer.frameContractValid(negInf, 1))
    }

    @Test
    fun valuesBeyondTheUsedRangeAreIrrelevant() {
        // Only the declared used range is the contract; extra capacity in the
        // array must not be scanned (and must not reject a valid frame).
        val data = FloatArray(SceneGlRenderer.VP_FLOATS + 4 * SceneGlRenderer.NODE_STRIDE)
        data[SceneGlRenderer.VP_FLOATS + SceneGlRenderer.NODE_STRIDE + 3] = Float.NaN
        assertTrue(SceneGlRenderer.frameContractValid(data, 1))
    }
}
