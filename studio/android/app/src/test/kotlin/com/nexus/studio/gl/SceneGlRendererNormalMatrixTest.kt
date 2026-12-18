package com.nexus.studio.gl

import org.junit.Assert.assertArrayEquals
import org.junit.Test

class SceneGlRendererNormalMatrixTest {
    @Test
    fun inverseTransposeHandlesRotationAndNonUniformScale() {
        // A = Rz(90 degrees) * scale(2, 4, 8), in column-major mat4 form.
        val model = floatArrayOf(
            0f, 2f, 0f, 0f,
            -4f, 0f, 0f, 0f,
            0f, 0f, 8f, 0f,
            10f, 20f, 30f, 1f
        )
        val normal = FloatArray(9)

        SceneGlRenderer.writeNormalMatrix3(model, 0, normal)

        // A^-T = Rz(90 degrees) * scale(1/2, 1/4, 1/8).
        assertArrayEquals(
            floatArrayOf(0f, 0.5f, 0f, -0.25f, 0f, 0f, 0f, 0f, 0.125f),
            normal,
            1e-6f
        )
    }
}
