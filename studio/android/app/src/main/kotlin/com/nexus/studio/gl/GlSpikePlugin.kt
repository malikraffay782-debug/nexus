package com.nexus.studio.gl

import android.os.Debug
import android.util.Log
import android.view.Surface
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/**
 * Debug-only bridge for the GL spike. Channel: com.nexus/gl_spike
 *
 *   create {size:int}  -> textureId (Long)   starts the rotating-cube renderer
 *   stats              -> {frames,fps,pssKb,glRenderer,error,size}
 *   dispose            -> true               stops renderer, frees texture + EGL
 *
 * Rendering only. Nothing here touches the proot runtime.
 */
class GlSpikePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private var channel: MethodChannel? = null
    private var textures: TextureRegistry? = null
    private var entry: TextureRegistry.SurfaceTextureEntry? = null
    private var surface: Surface? = null
    private var renderer: GlSpikeRenderer? = null
    private var size = 0

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        textures = binding.textureRegistry
        channel = MethodChannel(binding.binaryMessenger, "com.nexus/gl_spike").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        disposeSpike()
        channel?.setMethodCallHandler(null)
        channel = null
        textures = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "create" -> {
                val reg = textures
                if (reg == null) {
                    result.error("no_registry", "Texture registry unavailable", null)
                    return
                }
                // Hard cap keeps GPU/RAM bounded on 2 GB phones.
                val px = (call.argument<Number>("size")?.toInt() ?: 512).coerceIn(64, 1024)
                if (!disposeSpike()) {
                    return result.error("DISPOSING", "Previous GL spike is still exiting", null)
                }
                try {
                    val e = reg.createSurfaceTexture()
                    e.surfaceTexture().setDefaultBufferSize(px, px)
                    val s = Surface(e.surfaceTexture())
                    val r = GlSpikeRenderer(s, px, px)
                    entry = e
                    surface = s
                    renderer = r
                    size = px
                    r.start()
                    result.success(e.id())
                } catch (t: Throwable) {
                    disposeSpike()
                    result.error("create_failed", t.message, null)
                }
            }
            "stats" -> {
                val r = renderer
                val mem = Debug.MemoryInfo()
                Debug.getMemoryInfo(mem)
                result.success(
                    mapOf(
                        "frames" to (r?.frames ?: 0L),
                        "fps" to (r?.fps ?: 0f).toDouble(),
                        "pssKb" to mem.totalPss,
                        "glRenderer" to (r?.glRenderer ?: ""),
                        "error" to r?.error,
                        "size" to size,
                    ),
                )
            }
            "dispose" -> {
                if (disposeSpike()) {
                    result.success(true)
                } else {
                    result.error("DISPOSING", "GL spike renderer has not exited", null)
                }
            }
            "pause" -> {
                renderer?.pauseLoop()
                result.success(true)
            }
            "resume" -> {
                renderer?.resumeLoop()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    /**
     * Returns false when the render thread outlived the bounded shutdown
     * wait: the Surface and texture entry are deliberately kept alive (the
     * same never-release-early discipline as SceneGlPlugin.disposeCurrent),
     * and a later dispose/create retries. On success every owned native
     * handle is released in order.
     */
    private fun disposeSpike(): Boolean {
        val current = renderer
        if (current != null && !current.shutdown()) {
            Log.e("NexusGlSpike", "render thread still alive after shutdown wait; keeping Surface alive")
            return false
        }
        renderer = null
        surface?.release()
        surface = null
        entry?.release()
        entry = null
        size = 0
        return true
    }
}
