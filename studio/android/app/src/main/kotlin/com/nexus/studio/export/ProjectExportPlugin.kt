package com.nexus.studio.export

import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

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
        when (call.method) {
            "exportBundle" -> handleExportBundle(call, result)
            "importBundle" -> handleImportBundle(call, result)
            "inspectBundle" -> handleInspectBundle(call, result)
            "exportAndShare" -> handleExportAndShare(call, result)
            "shareCapture" -> handleShareCapture(call, result)
            "saveCaptureToGallery" -> handleSaveCaptureToGallery(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleExportBundle(call: MethodCall, result: MethodChannel.Result) {
        val projectPath = call.argument<String>("projectPath")
        val outputPath = call.argument<String>("outputPath")
        val projectId = call.argument<String>("projectId")
        val entryPoint = call.argument<String>("entryPoint")
        val language = call.argument<String>("language")
        val packages = call.argument<List<String>>("packages")
        if (projectPath.isNullOrEmpty() || outputPath.isNullOrEmpty() ||
            projectId.isNullOrEmpty() || entryPoint.isNullOrEmpty() || language.isNullOrEmpty()
        ) {
            return result.error("BAD_ARGS", "Missing required exportBundle arguments", null)
        }
        Thread(Runnable {
            try {
                val res = com.nexus.studio.export.bundle.BundleExporter.exportBundle(
                    projectDir = File(projectPath),
                    outputZip = File(outputPath),
                    projectId = projectId,
                    entryPoint = entryPoint,
                    runtimeRequirements = com.nexus.studio.export.bundle.BundleRuntimeRequirements(
                        language = language,
                        packages = packages,
                    ),
                )
                val reply = bundleResultMap(res)
                main.post { result.success(reply) }
            } catch (e: Throwable) {
                // A Throwable (including Error) escaping the exporter must still
                // complete the MethodChannel call; otherwise Dart hangs forever.
                main.post { result.error("EXPORT_FAILED", e.message ?: "Export failed", null) }
            }
        }, "bundle-export").start()
    }

    private fun handleImportBundle(call: MethodCall, result: MethodChannel.Result) {
        val zipPath = call.argument<String>("zipPath")
        val projectsRoot = call.argument<String>("projectsRoot")
        if (zipPath.isNullOrEmpty() || projectsRoot.isNullOrEmpty()) {
            return result.error("BAD_ARGS", "zipPath and projectsRoot are required", null)
        }
        // Optional Phase-4 conflict policy; absent means "fail", which is the
        // historical behaviour, so existing Dart callers are unaffected.
        val policyRaw = call.argument<String>("onConflict") ?: "fail"
        val policy = when (policyRaw) {
            "fail" -> com.nexus.studio.export.bundle.BundleConflictPolicy.FAIL
            "skip" -> com.nexus.studio.export.bundle.BundleConflictPolicy.SKIP
            "overwrite" -> com.nexus.studio.export.bundle.BundleConflictPolicy.OVERWRITE
            "rename" -> com.nexus.studio.export.bundle.BundleConflictPolicy.RENAME
            else -> return result.error(
                "BAD_ARGS",
                "onConflict must be one of: fail, skip, overwrite, rename",
                null
            )
        }
        Thread(Runnable {
            try {
                val res = com.nexus.studio.export.bundle.BundleImporter.importZip(
                    zipFile = File(zipPath),
                    projectsRoot = File(projectsRoot),
                    onConflict = policy,
                )
                val reply = bundleResultMap(res)
                main.post { result.success(reply) }
            } catch (e: Throwable) {
                // Same belt as export: never leave a MethodChannel call unanswered.
                main.post { result.error("IMPORT_FAILED", e.message ?: "Import failed", null) }
            }
        }, "bundle-import").start()
    }

    /**
     * Phase 4: validates a bundle (manifest, paths, sizes, SHA-256) without
     * publishing anything, so Dart can preview an import first. The reply uses
     * the same map shape as importBundle.
     */
    private fun handleInspectBundle(call: MethodCall, result: MethodChannel.Result) {
        val zipPath = call.argument<String>("zipPath")
        val projectsRoot = call.argument<String>("projectsRoot")
        if (zipPath.isNullOrEmpty() || projectsRoot.isNullOrEmpty()) {
            return result.error("BAD_ARGS", "zipPath and projectsRoot are required", null)
        }
        Thread(Runnable {
            try {
                val res = com.nexus.studio.export.bundle.BundleImporter.importZip(
                    zipFile = File(zipPath),
                    projectsRoot = File(projectsRoot),
                    dryRun = true,
                )
                val reply = bundleResultMap(res)
                main.post { result.success(reply) }
            } catch (e: Throwable) {
                main.post { result.error("INSPECT_FAILED", e.message ?: "Inspect failed", null) }
            }
        }, "bundle-inspect").start()
    }

    private fun bundleResultMap(res: com.nexus.studio.export.bundle.BundleResult): Map<String, Any?> = mapOf(
        "ok" to res.ok,
        "issues" to res.issues.map {
            mapOf(
                "code" to it.code.name,
                "path" to it.path,
                "message" to it.message,
            )
        },
        "outputPath" to res.outputPath,
        "skippedSymlinks" to res.skippedSymlinks,
        // Phase 4, additive: existing Dart readers of the keys above are
        // unaffected; these two are null unless a conflict policy acted or a
        // manifest was parsed. The manifest is a summary (the full per-file
        // list can reach 10k entries and stays internal).
        "conflict" to res.conflict,
        "manifest" to res.manifest?.let { m ->
            mapOf<String, Any?>(
                "formatVersion" to m.formatVersion,
                "projectId" to m.projectId,
                "entryPoint" to m.entryPoint,
                "language" to m.runtimeRequirements.language,
                "packages" to (m.runtimeRequirements.packages ?: emptyList<String>()),
                "fileCount" to m.files.size,
            )
        },
    )

    private fun handleExportAndShare(call: MethodCall, result: MethodChannel.Result) {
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

    /** The SceneGlPlugin writes screenshots here; only these may be shared. */
    private fun sceneCapturesDir(ctx: Context): File =
        File(ctx.cacheDir, "scene_captures")

    /**
     * Opens the Android share sheet for a scene screenshot (image/png).
     * The path must resolve inside the app's scene_captures cache dir —
     * [isSceneCaptureFile] rejects traversal and sibling lookalikes.
     */
    private fun handleShareCapture(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val ctx = appContext ?: return result.error("NO_CONTEXT", "Plugin not attached", null)
        val act = activity ?: return result.error("NO_ACTIVITY", "Open the app to share", null)
        if (!isSceneCaptureFile(path, sceneCapturesDir(ctx))) {
            return result.error("BAD_ARGS", "Not a scene capture", null)
        }
        val file = File(path!!)
        Thread(Runnable {
            try {
                val uri = FileProvider.getUriForFile(ctx, ctx.packageName + AUTHORITY_SUFFIX, file)
                main.post {
                    try {
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "image/png"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        act.startActivity(Intent.createChooser(send, "Share screenshot"))
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("SHARE_FAILED", e.message ?: "Could not open share sheet", null)
                    }
                }
            } catch (e: Exception) {
                main.post {
                    result.error("SHARE_FAILED", e.message ?: "Could not open share sheet", null)
                }
            }
        }, "scene-capture-share").start()
    }

    /**
     * Writes a scene screenshot into the system gallery via MediaStore.
     * Own-app inserts need no permission on Android 10+ (scoped storage);
     * older devices get a clear UNSUPPORTED error pointing at Share.
     */
    private fun handleSaveCaptureToGallery(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val ctx = appContext ?: return result.error("NO_CONTEXT", "Plugin not attached", null)
        if (!isSceneCaptureFile(path, sceneCapturesDir(ctx))) {
            return result.error("BAD_ARGS", "Not a scene capture", null)
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return result.error(
                "UNSUPPORTED",
                "Saving to the gallery needs Android 10 or newer — use Share instead",
                null
            )
        }
        val file = File(path!!)
        Thread(Runnable {
            try {
                val resolver = ctx.contentResolver
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, file.name)
                    put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                    put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES)
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                    ?: throw IOException("Could not create a gallery entry")
                val out = resolver.openOutputStream(uri)
                    ?: throw IOException("Could not open the gallery stream")
                out.use { stream ->
                    file.inputStream().use { input -> input.copyTo(stream) }
                }
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
                main.post { result.success(uri.toString()) }
            } catch (e: Exception) {
                main.post {
                    result.error("SAVE_FAILED", e.message ?: "Could not save to gallery", null)
                }
            }
        }, "scene-capture-save").start()
    }
}
