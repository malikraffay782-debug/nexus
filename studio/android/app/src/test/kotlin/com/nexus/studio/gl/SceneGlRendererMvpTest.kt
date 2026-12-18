package com.nexus.studio.gl

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Locks the one transform Kotlin applies to a packed frame:
 * `gl_Position = uMvp * vec4(aPos, 1)` with `uMvp = viewProjection × model`
 * (column-major, `transpose = false`).
 *
 * The view-projection comes from Dart (`SceneGlFramePacker` header) with the
 * stage→clip convention x right, y **down**, z forward and clip `w = +depth`
 * (see `scene_gl_bridge.dart`). The reference matrices below are the Dart
 * formulas copied field for field, so a Kotlin-side axis flip, a transpose or a
 * `model × VP` swap breaks these tests instead of silently skewing the GPU
 * preview while the CPU preview stays correct.
 */
class SceneGlRendererMvpTest {
    companion object {
        private const val EPS = 1e-4f
        private const val EPS_CLIP = 1e-2f

        /** Dart `SceneMat4.perspective` (look +Z ⇒ clip w = +view depth). */
        private fun perspective(
            fovDeg: Double,
            aspect: Double,
            near: Double,
            far: Double
        ): FloatArray {
            val f = (1.0 / Math.tan(fovDeg * Math.PI / 360.0)).toFloat()
            val a = ((far + near) / (far - near)).toFloat()
            val b = (-2.0 * far * near / (far - near)).toFloat()
            return floatArrayOf(
                f / aspect.toFloat(), 0f, 0f, 0f,
                0f, f, 0f, 0f,
                0f, 0f, a, 1f,
                0f, 0f, b, 0f
            )
        }

        /** Column-major `SceneMat4.rotationX`. */
        private fun rotX(deg: Double): FloatArray {
            val a = deg * Math.PI / 180.0
            val c = Math.cos(a).toFloat()
            val s = Math.sin(a).toFloat()
            return floatArrayOf(
                1f, 0f, 0f, 0f,
                0f, c, s, 0f,
                0f, -s, c, 0f,
                0f, 0f, 0f, 1f
            )
        }

        /** Column-major `SceneMat4.rotationY`. */
        private fun rotY(deg: Double): FloatArray {
            val a = deg * Math.PI / 180.0
            val c = Math.cos(a).toFloat()
            val s = Math.sin(a).toFloat()
            return floatArrayOf(
                c, 0f, -s, 0f,
                0f, 1f, 0f, 0f,
                s, 0f, c, 0f,
                0f, 0f, 0f, 1f
            )
        }

        /** Column-major `SceneMat4.rotationZ`. */
        private fun rotZ(deg: Double): FloatArray {
            val a = deg * Math.PI / 180.0
            val c = Math.cos(a).toFloat()
            val s = Math.sin(a).toFloat()
            return floatArrayOf(
                c, s, 0f, 0f,
                -s, c, 0f, 0f,
                0f, 0f, 1f, 0f,
                0f, 0f, 0f, 1f
            )
        }

        /** `a × b`, column-major (the product [SceneGlRenderer.writeMvp] does). */
        private fun mul(a: FloatArray, b: FloatArray): FloatArray {
            val out = FloatArray(16)
            SceneGlRenderer.writeMvp(a, 0, b, 0, out)
            return out
        }

        /** Dart `SceneMat4.viewLookPlusZ`: eye translate, Y flip, inverse Euler. */
        private fun view(
            eyeX: Double,
            eyeY: Double,
            eyeZ: Double,
            rx: Double = 0.0,
            ry: Double = 0.0,
            rz: Double = 0.0
        ): FloatArray {
            val base = floatArrayOf(
                1f, 0f, 0f, 0f,
                0f, -1f, 0f, 0f,
                0f, 0f, 1f, 0f,
                -eyeX.toFloat(), eyeY.toFloat(), -eyeZ.toFloat(), 1f
            )
            if (rx == 0.0 && ry == 0.0 && rz == 0.0) return base
            // inv = Rz(-rz) · Rx(-rx) · Ry(-ry), then inv · base.
            val inv = mul(mul(rotZ(-rz), rotX(-rx)), rotY(-ry))
            return mul(inv, base)
        }

        /** `SceneMat4.transformPoint` (column-major, returns x, y, z, w). */
        private fun transform(m: FloatArray, x: Float, y: Float, z: Float): FloatArray =
            floatArrayOf(
                m[0] * x + m[4] * y + m[8] * z + m[12],
                m[1] * x + m[5] * y + m[9] * z + m[13],
                m[2] * x + m[6] * y + m[10] * z + m[14],
                m[3] * x + m[7] * y + m[11] * z + m[15]
            )

        /**
         * One packed node record: `model = T(centre) · R · diag(w, -h, -d)`,
         * exactly what `SceneGlFramePacker._writeModel` stores for a unit mesh.
         */
        private fun nodeModel(
            cx: Float,
            cy: Float,
            cz: Float,
            w: Float,
            h: Float,
            d: Float,
            rotation: FloatArray? = null
        ): FloatArray {
            val r = rotation ?: floatArrayOf(
                1f, 0f, 0f, 0f,
                0f, 1f, 0f, 0f,
                0f, 0f, 1f, 0f,
                0f, 0f, 0f, 1f
            )
            return floatArrayOf(
                r[0] * w, r[1] * w, r[2] * w, 0f,
                -r[4] * h, -r[5] * h, -r[6] * h, 0f,
                -r[8] * d, -r[9] * d, -r[10] * d, 0f,
                cx, cy, cz, 1f
            )
        }
    }

    @Test
    fun writeMvpIsColumnMajorVpTimesModel() {
        // VP with a translation column and a perspective row, × a translated model.
        val vp = floatArrayOf(
            2f, 0f, 0f, 0f,
            0f, 3f, 0f, 0f,
            0f, 0f, 4f, 1f,
            10f, 20f, 30f, 0f
        )
        val model = floatArrayOf(
            1f, 0f, 0f, 0f,
            0f, 1f, 0f, 0f,
            0f, 0f, 1f, 0f,
            5f, 6f, 7f, 1f
        )
        val out = FloatArray(16)
        SceneGlRenderer.writeMvp(vp, 0, model, 0, out)

        // Hand-computed VP · model (column-major). A transpose would move the
        // 10/20/30 into the w row, and model · VP would scale the translation.
        assertArrayEquals(
            floatArrayOf(
                2f, 0f, 0f, 0f,
                0f, 3f, 0f, 0f,
                0f, 0f, 4f, 1f,
                20f, 38f, 58f, 7f
            ),
            out,
            EPS
        )
    }

    @Test
    fun packedHeaderIsUsedVerbatimAndClipWIsPositiveDepth() {
        // Camera shaped like Dart `fitStageCam`: stage 720×1280, eye (360, 640, -1000).
        val vp = mul(
            perspective(60.0, 720.0 / 1280.0, 100.0, 6000.0),
            view(360.0, 640.0, -1000.0)
        )

        // Flat node at the stage centre, 40 px in front of the eye plane.
        val centreMvp = FloatArray(16)
        SceneGlRenderer.writeMvp(vp, 0, nodeModel(360f, 640f, 40f, 120f, 80f, 8f), 0, centreMvp)
        val centre = transform(centreMvp, 0f, 0f, 0f)
        assertEquals("clip w must be +depth", 1040f, centre[3], EPS_CLIP)
        assertEquals(0f, centre[0] / centre[3], EPS)
        assertEquals(0f, centre[1] / centre[3], EPS)

        // A node 100 px *below* the eye (stage y down) must land at negative NDC
        // y (NDC y up). A Kotlin-side Y flip would invert this.
        val belowMvp = FloatArray(16)
        SceneGlRenderer.writeMvp(vp, 0, nodeModel(360f, 740f, 40f, 120f, 80f, 8f), 0, belowMvp)
        val below = transform(belowMvp, 0f, 0f, 0f)
        assertTrue("stage y down must stay NDC y down", below[1] / below[3] < 0f)

        // The same on the x axis: 100 px right of the eye is NDC x > 0.
        val rightMvp = FloatArray(16)
        SceneGlRenderer.writeMvp(vp, 0, nodeModel(460f, 640f, 40f, 120f, 80f, 8f), 0, rightMvp)
        val right = transform(rightMvp, 0f, 0f, 0f)
        assertTrue("stage x right must stay NDC x right", right[0] / right[3] > 0f)
    }

    @Test
    fun orbitInThePackedHeaderIsAppliedExactlyOnce() {
        // Same camera with a Play-mode orbit (yaw +25°, pitch −10°) — the frame
        // `SceneGlFramePacker.cameraForPlay` now packs. Kotlin must not add or
        // undo any rotation of its own.
        val projection = perspective(60.0, 720.0 / 1280.0, 100.0, 6000.0)
        val centred = mul(projection, view(360.0, 640.0, -1000.0))
        val orbited = mul(projection, view(360.0, 640.0, -1000.0, rx = 10.0, ry = 25.0))

        val rotation = mul(mul(rotZ(30.0), rotY(20.0)), rotX(15.0))
        val model = nodeModel(400f, 320f, 60f, 100f, 60f, 20f, rotation)

        val mvpCentred = FloatArray(16)
        val mvpOrbited = FloatArray(16)
        SceneGlRenderer.writeMvp(centred, 0, model, 0, mvpCentred)
        SceneGlRenderer.writeMvp(orbited, 0, model, 0, mvpOrbited)

        val corners = listOf(
            floatArrayOf(0f, 0f, 0f),
            floatArrayOf(0.5f, 0.5f, 0.5f),
            floatArrayOf(-0.5f, -0.5f, -0.5f)
        )
        for (corner in corners) {
            val x = corner[0]
            val y = corner[1]
            val z = corner[2]
            // Reference: MVP · p == VP · (model · p) — the packed model goes
            // through the packed camera exactly once.
            val viaModel = transform(model, x, y, z)

            val gotCentred = transform(mvpCentred, x, y, z)
            assertArrayEquals(
                transform(centred, viaModel[0], viaModel[1], viaModel[2]),
                gotCentred,
                EPS_CLIP
            )

            val gotOrbited = transform(mvpOrbited, x, y, z)
            val referenceOrbited = transform(orbited, viaModel[0], viaModel[1], viaModel[2])
            assertArrayEquals(referenceOrbited, gotOrbited, EPS_CLIP)
            // A real orbit, not an axis flip: the corner stays in front.
            assertTrue("orbited clip w must stay positive", gotOrbited[3] > 0f)
        }

        // The orbit must actually change the frame (otherwise this proves nothing).
        val c = transform(mvpCentred, 0f, 0f, 0f)
        val o = transform(mvpOrbited, 0f, 0f, 0f)
        val delta = Math.abs((c[0] / c[3] - o[0] / o[3]).toDouble()) +
            Math.abs((c[1] / c[3] - o[1] / o[3]).toDouble())
        assertTrue("orbit must move the node on screen, delta=$delta", delta > 1e-3)
    }
}
