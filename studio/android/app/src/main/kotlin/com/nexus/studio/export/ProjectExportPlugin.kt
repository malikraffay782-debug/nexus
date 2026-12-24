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

        // P4 open-with: one-shot pending path pull + push event.
        const val METHOD_TAKE_PENDING_BUNDLE_OPEN = "takePendingBundle"
        const val EVENT_BUNDLE_OPEN = "onBundleOpen"
        private const val OPEN_CACHE_DIR = "bundle_open"
    }

    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())

    /// Absolute path of a .nexusbundle copied for open-with, awaiting Dart.
    /// Exactly-once delivery: both take and push clear it.
    private var pendingOpenPath: String? = null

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
        // P4: intake VIEW intents (cold start via activity.intent, warm via
        // onNewIntent). No MainActivity changes needed.
        binding.addOnNewIntentListener { intent ->
            handleOpenIntent(intent)
            true
        }
        handleOpenIntent(binding.activity.intent)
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
            METHOD_TAKE_PENDING_BUNDLE_OPEN -> handleTakePendingBundleOpen(result)
            else -> result.notImplemented()
        }
    }

    /** P4: one-shot consume of a pending open-with path (null = none). */
    private fun handleTakePendingBundleOpen(result: MethodChannel.Result) {
        val path = pendingOpenPath
        pendingOpenPath = null
        result.success(path?.let { mapOf("path" to it) })
    }

    /**
     * P4 open-with intake: ACTION_VIEW + content/file + `.nexusbundle`
     * only. Copies the stream into cache (bounded by BundleLimits) on a
     * worker thread, then stores it as pending and pushes [EVENT_BUNDLE_OPEN].
     * Nothing is ever imported or run from here — Dart routes the path into
     * the existing user-confirmed import sheet.
     */
    private fun handleOpenIntent(intent: android.content.Intent?) {
        if (intent == null || intent.action != android.content.Intent.ACTION_VIEW) return
        val uri = intent.data ?: return
        val scheme = uri.scheme
        if (scheme != "content" && scheme != "file") return
        val context = appContext ?: return
        Thread(Runnable {
            try {
                val name = displayNameFor(uri) ?: return@Runnable
                if (!com.nexus.studio.export.bundle.BundleOpenNames.accepts(name)) return@Runnable
                val safe =
                    com.nexus.studio.export.bundle.BundleOpenNames.sanitize(name)
                val dir = java.io.File(context.cacheDir, OPEN_CACHE_DIR)
                dir.mkdirs()
                val dest = java.io.File(dir, safe)
                val input = context.contentResolver.openInputStream(uri)
                    ?: return@Runnable
                var copied = 0L
                input.use { ins ->
                    java.io.FileOutputStream(dest).use { out ->
                        val buf =
                            ByteArray(com.nexus.studio.export.bundle.BundleLimits.BUFFER_SIZE)
                        while (true) {
                            val n = ins.read(buf)
                            if (n < 0) break
                            copied += n
                            if (copied > com.nexus.studio.export.bundle.BundleLimits.DEFAULT_MAX_BYTES) {
                                throw java.io.IOException("bundle exceeds size limit")
                            }
                            out.write(buf, 0, n)
                        }
                    }
                }
                main.post {
                    pendingOpenPath = dest.absolutePath
                    channel?.invokeMethod(
                        EVENT_BUNDLE_OPEN,
                        mapOf("path" to dest.absolutePath, "name" to safe)
                    )
                }
            } catch (e: Throwable) {
                main.post {
                    android.util.Log.w("BundleOpen", "open-with intake failed: $e")
                }
            }
        }, "bundle-open-intake").start()
    }

    private fun displayNameFor(uri: android.net.Uri): String? {
        if (uri.scheme == "file") return uri.lastPathSegment
        val resolver = appContext?.contentResolver ?: return null
        try {
            resolver.query(
                uri,
                arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                null, null, null
            )?.use { cursor ->
                if (cursor.moveToFirst() && !cursor.isNull(0)) {
                    return cursor.getString(0)
                }
            }
        } catch (_: Throwable) {
            // fall through to lastPathSegment
        }
        return uri.lastPathSegment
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
        // P4 follow-up: package NAMES round-trip to Dart so the success view
        // can offer them directly (additive; old readers ignore the key).
        "packageNames" to (res.manifest?.runtimeRequirements?.packages
            ?: emptyList<String>()),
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
