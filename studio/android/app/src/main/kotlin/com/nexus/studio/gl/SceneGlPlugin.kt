package com.nexus.studio.gl

import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

class SceneGlPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    companion object {
        private const val CHANNEL = "com.nexus/gl_scene"
    }

    private var channel: MethodChannel? = null
    private var textureRegistry: TextureRegistry? = null
    private var entry: TextureRegistry.SurfaceTextureEntry? = null
    private var surface: Surface? = null
    private var renderer: SceneGlRenderer? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        textureRegistry = binding.textureRegistry
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        disposeCurrent()
        channel?.setMethodCallHandler(null)
        channel = null
        textureRegistry = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "create" -> {
                val registry = textureRegistry
                    ?: return result.error("NO_REG", "TextureRegistry unavailable", null)
                disposeCurrent()
                val rawSize = (call.argument<Any>("size") as? Number)?.toInt() ?: 512
                val size = rawSize.coerceIn(128, 1024)
                val texEntry = registry.createSurfaceTexture()
                texEntry.surfaceTexture().setDefaultBufferSize(size, size)
                val newSurface = Surface(texEntry.surfaceTexture())
                val glRenderer = SceneGlRenderer(newSurface, size, size).apply { start() }
                entry = texEntry
                surface = newSurface
                renderer = glRenderer
                result.success(texEntry.id())
            }
            "syncScene" -> {
                val camMap = call.argument<Any>("camera") as? Map<*, *>
                val rawNodes = call.argument<Any>("nodes") as? List<*> ?: emptyList<Any>()

                val cam = GlCameraState(
                    x = camMap.floatVal("x", 0f),
                    y = camMap.floatVal("y", 0f),
                    z = camMap.floatVal("z", -6f),
                    fovDeg = camMap.floatVal("fov", 55f),
                    near = camMap.floatVal("near", 0.1f),
                    far = camMap.floatVal("far", 100f)
                )

                val nodes = rawNodes.take(SceneGlRenderer.MAX_NODES_PER_FRAME).mapNotNull { item ->
                    val n = item as? Map<*, *> ?: return@mapNotNull null
                    GlNodeInstance(
                        id = n["id"] as? String ?: "",
                        meshId = n["meshId"] as? String ?: "crate",
                        x = n.floatVal("x", 0f),
                        y = n.floatVal("y", 0f),
                        z = n.floatVal("z", 0f),
                        sx = n.floatVal("sx", 1f),
                        sy = n.floatVal("sy", 1f),
                        sz = n.floatVal("sz", 1f),
                        rx = n.floatVal("rx", 0f),
                        ry = n.floatVal("ry", 0f),
                        rz = n.floatVal("rz", 0f),
                        r = n.floatVal("r", 0.25f),
                        g = n.floatVal("g", 0.85f),
                        b = n.floatVal("b", 0.65f),
                        a = n.floatVal("a", 1f)
                    )
                }

                renderer?.updateScene(GlSceneSnapshot(cam, nodes))
                result.success(null)
            }
            "uploadMesh" -> {
                val meshId = call.argument<String>("meshId")
                    ?: return result.error("ARG", "Missing meshId", null)
                val rawVerts = call.argument<Any>("vertices")
                val rawIdx = call.argument<Any>("indices")

                val verts = toFloatArrayStrict(rawVerts)
                    ?: return result.error("ARG", "vertices must be finite numbers (x,y,z triples)", null)
                val idx = toShortArrayStrict(rawIdx)
                    ?: return result.error("ARG", "indices must be integers in 0..65535", null)

                renderer?.queueMeshUpload(meshId, verts, idx)
                result.success(null)
            }
            "unloadMeshes" -> {
                val rawActive = call.argument<Any>("activeMeshIds") as? List<*> ?: emptyList<Any>()
                val active = rawActive.mapNotNull { it as? String }.toSet()
                renderer?.queueUnloadUnused(active)
                result.success(null)
            }
            "dispose" -> {
                disposeCurrent()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Strict: any non-number / NaN / Inf / bad size rejects the whole mesh (no silent dropping). */
    private fun toFloatArrayStrict(raw: Any?): FloatArray? {
        val list: List<*> = when (raw) {
            is FloatArray -> raw.toList()
            is DoubleArray -> raw.toList()
            is List<*> -> raw
            else -> return null
        }
        if (list.size > SceneGlRenderer.MAX_VERTICES_PER_MESH * 3 || list.size % 3 != 0) return null
        val out = FloatArray(list.size)
        for (i in list.indices) {
            val f = (list[i] as? Number)?.toFloat() ?: return null
            if (!f.isFinite()) return null
            out[i] = f
        }
        return out
    }

    /** Strict: values must fit unsigned 16-bit; oversize lists are rejected before copying. */
    private fun toShortArrayStrict(raw: Any?): ShortArray? {
        val list: List<*> = when (raw) {
            is IntArray -> raw.toList()
            is List<*> -> raw
            else -> return null
        }
        if (list.size > SceneGlRenderer.MAX_INDICES_PER_MESH) return null
        val out = ShortArray(list.size)
        for (i in list.indices) {
            val v = (list[i] as? Number)?.toInt() ?: return null
            if (v < 0 || v > 0xFFFF) return null
            out[i] = v.toShort()
        }
        return out
    }

    private fun Map<*, *>?.floatVal(key: String, default: Float): Float {
        return (this?.get(key) as? Number)?.toFloat() ?: default
    }

    private fun disposeCurrent() {
        renderer?.dispose()
        renderer = null
        // The plugin created this Surface, so the plugin releases it (after the
        // render thread has stopped) to avoid leaking the native producer.
        surface?.release()
        surface = null
        entry?.release()
        entry = null
    }
}
