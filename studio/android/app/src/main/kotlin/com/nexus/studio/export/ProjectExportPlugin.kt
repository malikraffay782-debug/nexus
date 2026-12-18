package com.nexus.studio.export

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Zips a project and opens the Android share sheet with the result.
 * Zipping runs on a worker thread; the reply is always sent on the main thread.
 */
class ProjectExportPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {

    companion object {
        const val CHANNEL = "com.nexus/export"
        private const val AUTHORITY_SUFFIX = ".exportprovider"
        private val FILE_NAME = Regex("^[A-Za-z0-9._-]{1,80}\\.zip$")
    }

    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "exportAndShare") return result.notImplemented()
        val projectPath = call.argument<String>("projectPath")
        val fileName = call.argument<String>("fileName")
        if (projectPath.isNullOrEmpty() || fileName == null || !FILE_NAME.matches(fileName)) {
            return result.error("BAD_ARGS", "projectPath and a safe fileName are required", null)
        }
        val ctx = appContext ?: return result.error("NO_CONTEXT", "Plugin not attached", null)
        val act = activity ?: return result.error("NO_ACTIVITY", "Open the app to export", null)

        Thread(Runnable {
            try {
                val source = File(projectPath)
                if (!File(source, "project.json").isFile) {
                    throw IllegalArgumentException("Not a project folder")
                }
                val dest = File(File(ctx.cacheDir, "exports"), fileName)
                val count = ProjectZipper.zip(source, dest)
                val uri = FileProvider.getUriForFile(ctx, ctx.packageName + AUTHORITY_SUFFIX, dest)
                main.post {
                    try {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "application/zip"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        act.startActivity(Intent.createChooser(send, "Share project"))
                        result.success(count)
                    } catch (e: Exception) {
                        result.error("SHARE_FAILED", e.message ?: "Could not open share sheet", null)
                    }
                }
            } catch (e: ExportLimitException) {
                main.post { result.error("TOO_LARGE", e.message, null) }
            } catch (e: Exception) {
                main.post { result.error("EXPORT_FAILED", e.message ?: "Export failed", null) }
            }
        }, "project-export").start()
    }
}
