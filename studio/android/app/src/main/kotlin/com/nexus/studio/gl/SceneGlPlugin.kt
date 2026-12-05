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
                val surface = Surface(texEntry.surfaceTexture())
                val glRenderer = SceneGlRenderer(surface, size, size).apply { start() }
                entry = texEntry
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

                val nodes = rawNodes.mapNotNull { item ->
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

                val verts = when (rawVerts) {
                    is DoubleArray -> FloatArray(rawVerts.size) { rawVerts[it].toFloat() }
                    is FloatArray -> rawVerts
                    is List<*> -> rawVerts.mapNotNull { (it as? Number)?.toFloat() }.toFloatArray()
                    else -> FloatArray(0)
                }
                val idx = when (rawIdx) {
                    is IntArray -> ShortArray(rawIdx.size) { rawIdx[it].toShort() }
                    is List<*> -> rawIdx.mapNotNull { (it as? Number)?.toShort() }.toShortArray()
                    else -> ShortArray(0)
                }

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

    private fun Map<*, *>?.floatVal(key: String, default: Float): Float {
        return (this?.get(key) as? Number)?.toFloat() ?: default
    }

    private fun disposeCurrent() {
        renderer?.dispose()
        renderer = null
        entry?.release()
        entry = null
    }
}
