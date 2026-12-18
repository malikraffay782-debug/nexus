package com.nexus.studio.gl

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertTrue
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

    @Test
    fun degenerateZeroScaleFallsBackToIdentityInsteadOfNaN() {
        // det == 0: a zero-extent model (or a corrupted record) must degrade
        // to the identity normal matrix, never to 1/0 = Infinity/NaN rows
        // that would light-break every fragment of the mesh.
        val model = FloatArray(16) // upper 3x3 all zeros, translation only
        model[12] = 5f
        model[13] = 6f
        model[14] = 7f
        model[15] = 1f
        val normal = FloatArray(9)

        SceneGlRenderer.writeNormalMatrix3(model, 0, normal)

        assertArrayEquals(
            floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f),
            normal,
            0f
        )
        for (v in normal) {
            assertTrue("normal matrix entry must stay finite", v.isFinite())
        }
    }

    @Test
    fun nonFiniteModelDegradesToIdentityNormalMatrix() {
        // NaN / Infinity that slipped into a packed model record: det is
        // non-finite, so the guard must return identity — finite output is
        // the contract the shader relies on.
        val model = floatArrayOf(
            Float.NaN, 0f, 0f, 0f,
            0f, Float.NaN, 0f, 0f,
            0f, 0f, Float.NaN, 0f,
            0f, 0f, 0f, 1f
        )
        val normal = FloatArray(9)

        SceneGlRenderer.writeNormalMatrix3(model, 0, normal)

        assertArrayEquals(
            floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f),
            normal,
            0f
        )
    }
}
