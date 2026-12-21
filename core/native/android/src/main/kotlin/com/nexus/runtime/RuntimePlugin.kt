package com.nexus.runtime

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import java.util.concurrent.Executors

/**
 * Flutter bridge for Nexus Embedded Runtime.
 *
 * MethodChannel : com.nexus/runtime
 * EventChannel  : com.nexus/runtime/progress
 */
class RuntimePlugin : FlutterPlugin, MethodCallHandler, EventChannel.StreamHandler {

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel
    private lateinit var outputChannel: EventChannel
    private lateinit var runtime: NexusRuntime

    // Pools are rebuilt in onAttachedToEngine if the plugin was detached (shutdown).
    private fun newShortExecutor() = java.util.concurrent.ThreadPoolExecutor(
        2, 4,
        30L, java.util.concurrent.TimeUnit.SECONDS,
        java.util.concurrent.ArrayBlockingQueue(32),
        { r -> Thread(r, "nexus-runtime-worker").apply { isDaemon = true } },
        java.util.concurrent.ThreadPoolExecutor.AbortPolicy()
    )

    private fun newLongExecutor() = java.util.concurrent.ThreadPoolExecutor(
        1, 2,
        30L, java.util.concurrent.TimeUnit.SECONDS,
        java.util.concurrent.ArrayBlockingQueue(8),
        { r -> Thread(r, "nexus-runtime-long").apply { isDaemon = true } },
        java.util.concurrent.ThreadPoolExecutor.AbortPolicy()
    )

    // Short probes (status) stay responsive while install/run occupy long pool.
    // AbortPolicy: never run heavy work on the Flutter platform thread (ANR risk)
    private var executor = newShortExecutor()
    private var longExecutor = newLongExecutor()

    private val mainHandler = Handler(Looper.getMainLooper())

    private var progressSink: EventChannel.EventSink? = null
    private var outputSink: EventChannel.EventSink? = null
    @Volatile private var destroyed = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        destroyed = false
        // onDetachedFromEngine shuts the pools down; a re-attach needs fresh ones
        // or every worker call would fail with NATIVE_BUSY.
        if (executor.isShutdown) executor = newShortExecutor()
        if (longExecutor.isShutdown) longExecutor = newLongExecutor()
        methodChannel = MethodChannel(binding.binaryMessenger, "com.nexus/runtime")
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, "com.nexus/runtime/progress")
        eventChannel.setStreamHandler(this)

        outputChannel = EventChannel(binding.binaryMessenger, "com.nexus/runtime/output")
        outputChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                outputSink = events
                ProotExecutor.globalOutputListener = { streamName, chunk ->
                    sendOutput(streamName, chunk)
                }
            }

            override fun onCancel(arguments: Any?) {
                ProotExecutor.globalOutputListener = null
                outputSink = null
                clearOutputQueue()
            }
        })

        runtime = NexusRuntime.getInstance(binding.applicationContext)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        destroyed = true
        ProotExecutor.globalOutputListener = null
        outputSink = null
        clearOutputQueue()
        if (::outputChannel.isInitialized) {
            outputChannel.setStreamHandler(null)
        }
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        progressSink = null
        executor.shutdownNow()
        longExecutor.shutdownNow()
        try {
            executor.awaitTermination(2, java.util.concurrent.TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        progressSink = events
    }

    override fun onCancel(arguments: Any?) {
        progressSink = null
    }

    private val outputLock = Any()
    private val pendingStdout = BoundedOutputBuffer()
    private val pendingStderr = BoundedOutputBuffer()
    @Volatile private var outputFlushScheduled = false

    private val flushOutputRunnable = Runnable {
        val outText: String
        val errText: String
        synchronized(outputLock) {
            outText = pendingStdout.drain()
            errText = pendingStderr.drain()
            outputFlushScheduled = false
        }
        if (destroyed) return@Runnable
        val sink = outputSink ?: return@Runnable
        try {
            if (outText.isNotEmpty()) {
                sink.success(mapOf("stream" to "stdout", "chunk" to outText))
            }
            if (errText.isNotEmpty()) {
                sink.success(mapOf("stream" to "stderr", "chunk" to errText))
            }
        } catch (_: Exception) {
        }
    }

    private fun sendOutput(streamName: String, chunk: String) {
        if (destroyed || chunk.isEmpty()) return
        val flushNow: Boolean
        val schedule: Boolean
        synchronized(outputLock) {
            val target = if (streamName == "stderr") pendingStderr else pendingStdout
            target.append(chunk)
            flushNow = target.length >= 4_096
            schedule = !outputFlushScheduled
            if (schedule) outputFlushScheduled = true
            if (flushNow) {
                mainHandler.removeCallbacks(flushOutputRunnable)
                mainHandler.post(flushOutputRunnable)
            } else if (schedule) {
                mainHandler.postDelayed(flushOutputRunnable, 33L)
            }
        }
    }

    private fun clearOutputQueue() {
        synchronized(outputLock) {
            mainHandler.removeCallbacks(flushOutputRunnable)
            pendingStdout.clear()
            pendingStderr.clear()
            outputFlushScheduled = false
        }
    }

    private fun sendProgress(percent: Int, message: String) {
        if (destroyed) return
        mainHandler.post {
            if (!destroyed) {
                try {
                    progressSink?.success(mapOf("percent" to percent, "message" to message))
                } catch (_: Exception) {
                }
            }
        }
    }

    /**
     * Run work on background thread and always complete the Flutter Result
     * (success or error). Prevents Dart Futures from hanging forever.
     */
    private fun <T> onWorker(result: Result, tag: String, longJob: Boolean = false, block: () -> T) {
        if (destroyed) {
            try { result.error("NATIVE_DETACHED", "$tag: plugin is detached", null) } catch (_: Throwable) {}
            return
        }
        val pool = if (longJob) longExecutor else executor
        try {
            pool.execute {
                if (destroyed) {
                    mainHandler.post {
                        try { result.error("NATIVE_DETACHED", "$tag: plugin is detached", null) } catch (_: Throwable) {}
                    }
                    return@execute
                }
                try {
                    val value = block()
                    mainHandler.post {
                        try {
                            if (destroyed) {
                                result.error("NATIVE_DETACHED", "$tag: plugin is detached", null)
                            } else {
                                result.success(value)
                            }
                        } catch (t: Throwable) {
                            RuntimeLogger.e("Failed to send result for $tag", t)
                        }
                    }
                } catch (t: Throwable) {
                    RuntimeLogger.e("Worker error in $tag", t)
                    mainHandler.post {
                        try {
                            if (destroyed) {
                                result.error("NATIVE_DETACHED", "$tag: plugin is detached", null)
                            } else {
                                result.error(
                                    "NATIVE_ERROR",
                                    "$tag: ${t.javaClass.simpleName}: ${t.message}",
                                    t.stackTraceToString()
                                )
                            }
                        } catch (_: Throwable) {}
                    }
                }
            }
        } catch (e: java.util.concurrent.RejectedExecutionException) {
            RuntimeLogger.e("Worker rejected for $tag", e)
            try {
                result.error("NATIVE_BUSY", "$tag: runtime busy or shutting down", null)
            } catch (_: Throwable) {}
        }
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "initialize" -> {
                onWorker(result, "initialize", longJob = true) {
                    val initResult = runtime.initialize { percent, message ->
                        sendProgress(percent, message)
                    }
                    if (initResult.isSuccess) {
                        mapOf("success" to true)
                    } else {
                        mapOf(
                            "success" to false,
                            "error" to (initResult.exceptionOrNull()?.message ?: "Unknown error")
                        )
                    }
                }
            }

            "isReady" -> {
                onWorker(result, "isReady") {
                    val ready = try {
                        runtime.isReady
                    } catch (t: Throwable) {
                        RuntimeLogger.e("isReady check failed", t)
                        false
                    }
                    mapOf("ready" to ready)
                }
            }

            // Cheap status for UI (no proot spawn). Use this on every tab open.
            "probeStatus" -> {
                onWorker(result, "probeStatus") {
                    try {
                        runtime.probeStatus()
                    } catch (t: Throwable) {
                        RuntimeLogger.e("probeStatus failed", t)
                        mapOf("ready" to false, "hasPython" to false, "hasCpp" to false)
                    }
                }
            }

            "runCommand" -> {
                val command = call.argument<String>("command")
                if (command.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "command is required", null)
                    return
                }
                val workingDir = call.argument<String>("workingDir")
                // Default 60s; user may raise up to 15 min (heavy toolchain installs). Hard ceiling 900s.
                val timeoutSec = (call.argument<Number>("timeoutSec")?.toLong() ?: 60L)
                    .coerceIn(1L, 900L)

                // Commands may run up to 900 s; keep them off the short pool so they
                // cannot starve probeStatus / other quick calls (NATIVE_BUSY).
                onWorker(result, "runCommand", longJob = timeoutSec > 60L) {
                    val cmdResult = runtime.runCommand(command, workingDir, timeoutSec)
                    mapOf(
                        "exitCode" to cmdResult.exitCode,
                        "stdout" to cmdResult.stdout,
                        "stderr" to cmdResult.stderr,
                        "timedOut" to cmdResult.timedOut,
                        "stoppedByUser" to cmdResult.stoppedByUser
                    )
                }
            }

            "getPrefixPath" -> onWorker(result, "getPrefixPath") { runtime.getPrefixPath() }
            "getRuntimeRoot" -> onWorker(result, "getRuntimeRoot") { runtime.getRuntimeRoot() }

            "runProject" -> {
                val projectId = call.argument<String>("projectId")
                if (projectId.isNullOrBlank()) {
                    result.error("bad_args", "projectId required", null)
                    return
                }
                // Prefer timeoutSec. Legacy timeoutMs is always milliseconds.
                val timeoutSec = run {
                    val secArg = call.argument<Number>("timeoutSec")?.toLong()
                    if (secArg != null) return@run secArg.coerceIn(1L, 900L)
                    val msArg = call.argument<Number>("timeoutMs")?.toLong()
                    if (msArg != null) {
                        return@run (msArg / 1000L).coerceIn(1L, 900L)
                    }
                    30L
                }
                onWorker(result, "runProject", longJob = true) {
                    val language = call.argument<String>("language")?.trim()?.lowercase()?.ifEmpty { "python" } ?: "python"
                    val entryPoint = call.argument<String>("entryPoint")?.trim()?.ifEmpty { null }
                    val cmdResult = runtime.runProject(projectId, timeoutSec, language, entryPoint)
                    mapOf(
                        "exitCode" to cmdResult.exitCode,
                        "stdout" to cmdResult.stdout,
                        "stderr" to cmdResult.stderr,
                        "timedOut" to cmdResult.timedOut,
                        "stoppedByUser" to cmdResult.stoppedByUser
                    )
                }
            }

            "pythonVersion" -> {
                onWorker(result, "pythonVersion") {
                    runtime.pythonVersion()
                }
            }

            "hasBinary" -> {
                val name = call.argument<String>("name")
                if (name.isNullOrBlank()) {
                    result.error("INVALID_ARGS", "name is required", null)
                    return
                }
                onWorker(result, "hasBinary") {
                    runtime.hasBinary(name)
                }
            }

            "installPackage" -> {
                val raw = call.argument<List<*>>("packages")
                val packages = raw?.filterIsInstance<String>() ?: emptyList()
                if (packages.isEmpty()) {
                    result.error("INVALID_ARGS", "packages list required", null)
                    return
                }
                onWorker(result, "installPackage", longJob = true) {
                    val installResult = runtime.packages.install(packages)
                    mapOf(
                        "success" to installResult.success,
                        "output" to installResult.output,
                        "error" to installResult.error
                    )
                }
            }

            "updatePackages" -> {
                onWorker(result, "updatePackages", longJob = true) {
                    val updateResult = runtime.packages.update()
                    mapOf(
                        "success" to updateResult.success,
                        "output" to updateResult.output,
                        "error" to updateResult.error
                    )
                }
            }

            "installCpp" -> {
                onWorker(result, "installCpp", longJob = true) {
                    val installResult = runtime.installCpp()
                    mapOf(
                        "success" to installResult.success,
                        "output" to installResult.output,
                        "error" to installResult.error
                    )
                }
            }

            "cppVersion" -> {
                onWorker(result, "cppVersion") {
                    runtime.cppVersion()
                }
            }

            "getProjectsRoot" -> {
                try {
                    result.success(runtime.projectsRootPath())
                } catch (e: Exception) {
                    result.error("projects_root", e.message, null)
                }
            }

            "stopRun" -> {
                // Off platform thread: killProcessTree still does short waits;
                // never risk ANR on low-end phones. Dedicated thread so the
                // shared 2-worker pool (which may be busy with the run) is free.
                if (destroyed) {
                    try { result.error("NATIVE_DETACHED", "stopRun: plugin is detached", null) } catch (_: Throwable) {}
                    return
                }
                Thread({
                    // Completion contract mirrors onWorker: exactly one reply,
                    // always — including Error-class failures (a plain `catch
                    // (e: Exception)` would let the thread die silently and hang
                    // the Dart future) and detach races (skipping the reply when
                    // destroyed would hang futures still live during plugin
                    // removal; reply NATIVE_DETACHED instead, like onWorker).
                    try {
                        val map = runtime.stopRun()
                        mainHandler.post {
                            try {
                                if (destroyed) {
                                    result.error("NATIVE_DETACHED", "stopRun: plugin is detached", null)
                                } else {
                                    result.success(map)
                                }
                            } catch (_: Throwable) {}
                        }
                    } catch (t: Throwable) {
                        mainHandler.post {
                            try {
                                if (destroyed) {
                                    result.error("NATIVE_DETACHED", "stopRun: plugin is detached", null)
                                } else {
                                    result.error("stop_failed", t.message, null)
                                }
                            } catch (_: Throwable) {}
                        }
                    }
                }, "nexus-stop").apply { isDaemon = true; start() }
            }


            "wipeRuntime" -> {
                onWorker(result, "wipeRuntime", longJob = true) {
                    val wipe = runtime.wipeRuntime()
                    mapOf(
                        "success" to wipe.success,
                        "error" to (wipe.error ?: "")
                    )
                }
            }

            else -> result.notImplemented()
        }
    }
}
