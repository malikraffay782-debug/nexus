package com.nexus.studio.gl

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.atomic.AtomicLong

class SceneGlPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    companion object {
        private const val CHANNEL = "com.nexus/gl_scene"

        // Hard cap for 2 GB phones: ~640x640 px of colour + 16-bit depth.
        private const val MIN_TEXTURE_SIDE = 64
        private const val MAX_TEXTURE_SIDE = 1024
        private const val MAX_TEXTURE_PIXELS = 409_600L
    }

    private var channel: MethodChannel? = null
    private var textureRegistry: TextureRegistry? = null
    private var entry: TextureRegistry.SurfaceTextureEntry? = null
    private var surface: Surface? = null
    private var renderer: SceneGlRenderer? = null
    private var appContext: Context? = null
    private var mainHandler: Handler? = null
    private val captureSeq = AtomicLong()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        textureRegistry = binding.textureRegistry
        appContext = binding.applicationContext
        mainHandler = Handler(Looper.getMainLooper())
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        disposeCurrent()
        channel?.setMethodCallHandler(null)
        channel = null
        textureRegistry = null
        appContext = null
        mainHandler = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "create" -> {
                val registry = textureRegistry
                    ?: return result.error("NO_REG", "TextureRegistry unavailable", null)
                if (!disposeCurrent()) {
                    return result.error("DISPOSING", "Previous GL renderer is still exiting", null)
                }
                val (width, height) = clampTextureSize(
                    (call.argument<Any>("width") as? Number)?.toInt() ?: 360,
                    (call.argument<Any>("height") as? Number)?.toInt() ?: 640
                )
                val texEntry = registry.createSurfaceTexture()
                texEntry.surfaceTexture().setDefaultBufferSize(width, height)
                val newSurface = Surface(texEntry.surfaceTexture())
                val glRenderer = SceneGlRenderer(newSurface, width, height).apply { start() }
                entry = texEntry
                surface = newSurface
                renderer = glRenderer
                result.success(texEntry.id())
            }
            "syncFrame" -> {
                val data = call.argument<Any>("data") as? FloatArray
                    ?: return result.error("ARG", "data must be a Float32List", null)
                val count = (call.argument<Any>("count") as? Number)?.toInt()
                    ?: return result.error("ARG", "Missing count", null)
                val meshes = (call.argument<Any>("meshes") as? List<*>)
                    ?: return result.error("ARG", "meshes must be a list of strings", null)
                // Every Dart caller (SceneGlFramePacker -> syncScene) passes a
                // typed List<String>; a non-string element means a corrupt or
                // foreign channel message, so reject it instead of drawing a
                // silently substituted crate for that mesh-table slot.
                val meshNames = meshes.map {
                    it as? String
                        ?: return result.error("ARG", "meshes elements must be strings", null)
                }

                // No renderer yet (before "create") is not an error: nothing to draw into.
                val accepted = renderer?.updateFrame(data, count, meshNames) ?: true
                if (!accepted) {
                    return result.error("FRAME", "Packed frame breaks the layout contract", null)
                }
                result.success(null)
            }
            "uploadMesh" -> {
                val meshId = call.argument<String>("meshId")
                    ?: return result.error("ARG", "Missing meshId", null)
                val rawVerts = call.argument<Any>("vertices")
                val rawIdx = call.argument<Any>("indices")

                val verts = toFloatArrayStrict(rawVerts)
                    ?: return result.error(
                        "ARG",
                        "vertices must be finite xyz triples within ${SceneGlRenderer.MAX_VERTICES_PER_MESH} vertices",
                        null
                    )
                val idx = toShortArrayStrict(rawIdx)
                    ?: return result.error(
                        "ARG",
                        "indices must be integers in 0..65535 within ${SceneGlRenderer.MAX_INDICES_PER_MESH} indices",
                        null
                    )

                val currentRenderer = renderer
                    ?: return result.error("NO_GL", "Scene renderer is not available", null)
                val uploadError = currentRenderer.queueMeshUpload(meshId, verts, idx)
                if (uploadError != null) {
                    return result.error("MESH", uploadError, null)
                }
                result.success(null)
            }
            "uploadTexture" -> {
                val texId = call.argument<String>("textureId")
                    ?: return result.error("ARG", "Missing textureId", null)
                val w = (call.argument<Any>("width") as? Number)?.toInt() ?: 0
                val h = (call.argument<Any>("height") as? Number)?.toInt() ?: 0
                val rgba = call.argument<Any>("rgba") as? ByteArray
                    ?: return result.error("ARG", "rgba must be a Uint8List", null)
                if (w !in 1..512 || h !in 1..512 || rgba.size != w * h * 4) {
                    return result.error("ARG", "Invalid texture dimensions or RGBA byte count", null)
                }
                renderer?.queueTextureUpload(texId, w, h, rgba)
                result.success(null)
            }
            "unloadTextures" -> {
                val rawActive = call.argument<Any>("activeTextureIds") as? List<*> ?: emptyList<Any>()
                val active = rawActive.mapNotNull { it as? String }.toSet()
                renderer?.queueUnloadUnusedTextures(active)
                result.success(null)
            }
            "setLight" -> {
                val lx = (call.argument<Any>("lx") as? Number)?.toFloat() ?: 0.45f
                val ly = (call.argument<Any>("ly") as? Number)?.toFloat() ?: 0.75f
                val lz = (call.argument<Any>("lz") as? Number)?.toFloat() ?: 0.50f
                val amb = (call.argument<Any>("ambient") as? Number)?.toFloat() ?: 0.32f
                renderer?.setLight(lx, ly, lz, amb)
                result.success(null)
            }
            "setNodeTextures" -> {
                val raw = call.argument<Any>("textureIds") as? List<*> ?: emptyList<Any>()
                val list = raw.map { it as? String ?: "" }
                renderer?.setNodeTextures(list)
                result.success(null)
            }
            "unloadMeshes" -> {
                val rawActive = call.argument<Any>("activeMeshIds") as? List<*> ?: emptyList<Any>()
                val active = rawActive.mapNotNull { it as? String }.toSet()
                renderer?.queueUnloadUnused(active)
                result.success(null)
            }
            "captureFrame" -> {
                // Replies only when the capture completes: the render thread
                // draws one frame, reads it back, and encodes a PNG into the
                // app cache; this handler posts that outcome back as exactly
                // one success/error (never both, never a bare ack).
                val current = renderer
                    ?: return result.error("NO_GL", "Scene renderer is not available", null)
                val context = appContext
                    ?: return result.error("NO_CONTEXT", "Plugin not attached", null)
                val handler = mainHandler
                    ?: return result.error("NO_CONTEXT", "Plugin not attached", null)
                val dir = File(context.cacheDir, "scene_captures")
                val file = File(
                    dir,
                    "scene_${System.currentTimeMillis()}_${captureSeq.incrementAndGet()}.png"
                )
                val transparent = call.argument<Boolean>("transparent") ?: false
                val scale = call.argument<Int>("scale") ?: 1
                val request = CaptureRequest(
                    file = file,
                    onFinished = { path, error ->
                        handler.post {
                            if (path != null) {
                                result.success(path)
                            } else {
                                result.error("CAPTURE", error ?: "Screenshot capture failed", null)
                            }
                        }
                    },
                    transparent = transparent,
                    scale = scale,
                )
                val rejection = current.queueCapture(request)
                if (rejection != null) {
                    return result.error("NO_GL", rejection, null)
                }
            }
            "dispose" -> {
                if (disposeCurrent()) {
                    result.success(null)
                } else {
                    result.error("DISPOSING", "GL renderer has not exited", null)
                }
            }
            "status" -> {
                // EGL/shader setup runs on the render thread after "create"
                // returns, so Dart polls this to learn whether it succeeded.
                // Existing Dart polling reads only ready/error; everything
                // below those two keys is additive observability (culling and
                // draw stats) and changes no existing reply shape.
                val r = renderer
                val stats = r?.frameStats() ?: SceneGlFrameStats()
                result.success(
                    mapOf<String, Any?>(
                        "ready" to (r?.ready ?: false),
                        "error" to r?.lastError,
                        "drawnOpaque" to stats.drawnOpaque,
                        "drawnTransparent" to stats.drawnTransparent,
                        "culled" to stats.culled,
                        "drawVertices" to stats.drawVertices,
                        "drawIndices" to stats.drawIndices,
                        "frameNodes" to stats.frameNodes,
                        "meshCache" to stats.meshCache,
                        "textureCache" to stats.textureCache
                    )
                )
            }
            "pause" -> {
                renderer?.pause()
                result.success(null)
            }
            "resume" -> {
                renderer?.resume()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** Keeps the aspect ratio while capping each side and the total pixel count. */
    private fun clampTextureSize(w: Int, h: Int): Pair<Int, Int> {
        var cw = w.coerceIn(MIN_TEXTURE_SIDE, MAX_TEXTURE_SIDE)
        var ch = h.coerceIn(MIN_TEXTURE_SIDE, MAX_TEXTURE_SIDE)
        val pixels = cw.toLong() * ch
        if (pixels > MAX_TEXTURE_PIXELS) {
            val s = Math.sqrt(MAX_TEXTURE_PIXELS.toDouble() / pixels)
            cw = (cw * s).toInt().coerceAtLeast(MIN_TEXTURE_SIDE)
            ch = (ch * s).toInt().coerceAtLeast(MIN_TEXTURE_SIDE)
        }
        return cw to ch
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
            val value = (list[i] as? Number)?.toDouble() ?: return null
            if (!value.isFinite() || value < 0 || value > 0xFFFF) return null
            // Do not let Double.toInt() silently truncate a fractional index.
            if (value != value.toLong().toDouble()) return null
            out[i] = value.toInt().toShort()
        }
        return out
    }

    /** Returns false rather than releasing native owners while GL is still alive. */
    private fun disposeCurrent(): Boolean {
        val currentRenderer = renderer
        currentRenderer?.dispose()
        if (currentRenderer != null && !currentRenderer.isTerminated) return false

        renderer = null
        // The plugin created this Surface, so release it only after the render
        // thread's completion latch and EGL cleanup have both finished.
        surface?.release()
        surface = null
        entry?.release()
        entry = null
        return true
    }
}
