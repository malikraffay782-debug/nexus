package com.nexus.runtime

import android.content.Context
import java.io.File
import java.util.concurrent.locks.ReentrantLock
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/**
 * Main entry point for the Embedded Linux Runtime.
 *
 * initialize() takes a write lock (may delete/recreate prefix).
 * runCommand() / package ops take a read lock so they cannot race with re-bootstrap.
 */
class NexusRuntime private constructor(context: Context) {

    private val appContext = context.applicationContext
    private val bootstrapManager = BootstrapManager(appContext)
    private val executor = ProotExecutor(appContext, bootstrapManager)
    private val runtimeLock = ReentrantReadWriteLock()
    /** Serializes concurrent proot runs (UI double-tap / parallel channel calls). */
    private val runMutex = ReentrantLock()

    private val runLockedCmd: (String, Long) -> ProotExecutor.CommandResult = { command, timeoutSec ->
        runtimeLock.read {
            runMutex.lock()
            try {
                executor.run(command, null, timeoutSec)
            } finally {
                runMutex.unlock()
            }
        }
    }

    val packages = PackageManager(
        runLocked = runLockedCmd,
        pythonInstaller = PythonInstaller(appContext, runLockedCmd),
        cppInstaller = CppInstaller(appContext, runLockedCmd)
    )

    companion object {
        /** Must match Flutter embedding / path_provider documents dir name on Android. */
        private const val FLUTTER_APP_DIR = "flutter"
        private const val PROJECTS_SUBDIR = "projects"

        @Volatile
        private var instance: NexusRuntime? = null

        fun getInstance(context: Context): NexusRuntime {
            return instance ?: synchronized(this) {
                instance ?: NexusRuntime(context).also { instance = it }
            }
        }

        /**
         * Pre-filter for Dart-supplied entry points: rejects null/blank input,
         * absolute paths and any ".."; only a conservative charset passes.
         * Pure (no instance state) — held on the companion so ProjectMountTest
         * can lock it; output still goes through [ProjectMount.resolve]'s
         * strict validation downstream.
         */
        internal fun safeRelativeEntry(entryPoint: String?): String? {
            if (entryPoint == null) return null
            val e = entryPoint.trim()
            if (e.isEmpty() || e.startsWith("/") || e.contains("..")) return null
            val ok = e.all { it.isLetterOrDigit() || it == '_' || it == '-' || it == '.' || it == '/' }
            return if (ok) e else null
        }
    }

    fun initialize(onProgress: ((Int, String) -> Unit)? = null): Result<Unit> {
        RuntimeLogger.i("Initializing Nexus Embedded Runtime...")
        return runtimeLock.write {
            bootstrapManager.ensureBootstrap(onProgress)
        }
    }

    /**
     * Readiness is checked under [runtimeLock].read: [BootstrapManager.isReady]
     * is not a pure read — it promotes the ready cache and may repair the Termux
     * PREFIX layout. Called unlocked from worker pools (RuntimePlugin "isReady" /
     * "probeStatus" run on the short pool while initialize/wipeRuntime hold the
     * write lock on the long pool), that promotion could race a wipe/re-extract
     * and leave a stale readyCached=true after the prefix was deleted. Read
     * lock excludes write transitions; re-entrant from onProgress (write→read
     * downgrade is legal) and uncontended during normal UI polling.
     */
    val isReady: Boolean
        get() = try {
            runtimeLock.read {
                bootstrapManager.isReady
            }
        } catch (_: Throwable) {
            false
        }

    fun getPrefixPath(): String = bootstrapManager.getPrefixPath()
    fun getRuntimeRoot(): String = bootstrapManager.getRuntimeRootPath()

    fun runCommand(
        command: String,
        workingDir: String? = null,
        timeoutSec: Long = 60
    ): ProotExecutor.CommandResult {
        if (command.isBlank()) {
            return ProotExecutor.CommandResult(-1, "", "empty command", false)
        }
        return runtimeLock.read {
            runMutex.lock()
            try {
                executor.run(command, workingDir, timeoutSec)
            } finally {
                runMutex.unlock()
            }
        }
    }

    fun exec(command: String): ProotExecutor.CommandResult = runCommand(command)

    fun execToString(command: String): String {
        val result = runCommand(command)
        return when {
            result.exitCode == 0 -> result.stdout.ifBlank { result.stderr }
            result.stdout.isNotBlank() && result.stderr.isNotBlank() ->
                "ERROR(${result.exitCode}): ${result.stderr}\n${result.stdout}"
            result.stdout.isNotBlank() -> "ERROR(${result.exitCode}): ${result.stdout}"
            else -> "ERROR(${result.exitCode}): ${result.stderr.ifBlank { "no output" }}"
        }
    }


    /**
     * Run project src/main.py under proot with host project dir bound at /home/project.
     * [projectId] only — host path is resolved and validated in Kotlin.
     */
    fun runProject(
        projectId: String,
        timeoutSec: Long = 30,
        language: String = "python",
        entryPoint: String? = null
    ): ProotExecutor.CommandResult {
        return runtimeLock.read {
            if (!bootstrapManager.isReady) {
                return@read ProotExecutor.CommandResult(
                    -1, "", "Runtime not ready. Call initialize() first.", false
                )
            }
            runMutex.lock()
            try {
                val safeEntry = if (entryPoint != null) {
                    safeRelativeEntry(entryPoint)
                        ?: return@read ProotExecutor.CommandResult(-1, "", "Invalid entryPoint: $entryPoint", false)
                } else null
                val lang = language.trim().lowercase().ifEmpty { "python" }
                val entryRel = safeEntry ?: when (lang) {
                    "cpp" -> "src/main.cpp"
                    else -> ProjectMount.ENTRY_REL
                }
                val mount = ProjectMount.resolve(projectsRootDir(), projectId, entryRel)
                ProjectMount.ensureGuestMountPoint(bootstrapManager.prefixDir)
                val guestArgv = when (lang) {
                    "python" -> mount.guestCommand(entryRel)
                    "cpp" -> {
                        if (!bootstrapManager.hasClangBinary()) {
                            return@read ProotExecutor.CommandResult(
                                127, "", "C++17 (clang++) is not installed. Open Settings -> Languages to install it.", false
                            )
                        }
                        listOf("/bin/sh", "-c", "clang++ -std=c++17 -O2 \"$entryRel\" -o /tmp/nexus_cpp_bin && /tmp/nexus_cpp_bin")
                    }
                    else -> return@read ProotExecutor.CommandResult(-1, "", "Unsupported language: $lang", false)
                }
                executor.runGuest(
                    guestArgv = guestArgv,
                    extraProotArgs = mount.prootArgs(),
                    timeoutSec = timeoutSec.coerceIn(1, 900)
                )
            } catch (e: ProjectMountException) {
                ProotExecutor.CommandResult(-1, "", e.message ?: "Invalid project", false)
            } finally {
                runMutex.unlock()
            }
        }
    }

    /** Filesystem-only; no proot. For UI status on every screen open. */
    fun hasPythonBinary(): Boolean = bootstrapManager.hasPythonBinary()

    fun hasClangBinary(): Boolean = bootstrapManager.hasClangBinary()

    /**
     * Single cheap probe for UI: ready + optional language tools, no process spawn.
     * One [runtimeLock].read section so the three fields form a consistent
     * snapshot (no ready=true / hasPython=false tear across a concurrent wipe).
     */
    fun probeStatus(): Map<String, Any> {
        return try {
            runtimeLock.read {
                val ready = bootstrapManager.isReady
                mapOf(
                    "ready" to ready,
                    "hasPython" to if (ready) bootstrapManager.hasPythonBinary() else false,
                    "hasCpp" to if (ready) bootstrapManager.hasClangBinary() else false
                )
            }
        } catch (t: Throwable) {
            RuntimeLogger.e("probeStatus failed", t)
            mapOf("ready" to false, "hasPython" to false, "hasCpp" to false)
        }
    }

    fun installCpp(): CppInstaller.Result {
        return CppInstaller(appContext, runLockedCmd).install()
    }

    fun cppVersion(): String {
        val result = runCommand(
            "clang++ --version 2>&1 | head -3 || clang --version 2>&1 | head -3 || echo 'C++ toolchain not found'"
        )
        return if (result.exitCode == 0) result.stdout else result.stderr.ifBlank { "C++ toolchain not found" }
    }

    fun hasBinary(name: String): Boolean {
        if (!name.matches(Regex("^[a-zA-Z0-9][a-zA-Z0-9+._-]*$"))) {
            return false
        }
        val result = runCommand("command -v '$name' >/dev/null 2>&1 && echo yes || echo no")
        return result.stdout.trim() == "yes"
    }

    fun pythonVersion(): String {
        val result = runCommand("python3 --version 2>&1 || python --version 2>&1 || echo 'Python not found'")
        return if (result.exitCode == 0) result.stdout else result.stderr.ifBlank { "Python not found" }
    }

    fun uname(): String {
        val result = runCommand("uname -a")
        return if (result.exitCode == 0) result.stdout else "unknown"
    }

    /**
     * Stop the currently running proot project/command if any.
     * Does not take runMutex — only signals the process.
     */
    /**
     * Single source of truth for the host projects directory.
     *
     * CONTRACT (Android): path_provider getApplicationDocumentsDirectory() is
     * context.getDir(FLUTTER_APP_DIR, MODE_PRIVATE). Projects live under
     * PROJECTS_SUBDIR. Dart must prefer MethodChannel getProjectsRoot so Run
     * and file UI share one root.
     */
    private fun projectsRootDir(): File {
        val root = File(
            appContext.getDir(FLUTTER_APP_DIR, Context.MODE_PRIVATE),
            PROJECTS_SUBDIR,
        )
        if (!root.exists()) root.mkdirs()
        return root
    }

    /** Absolute path of [projectsRootDir] — exposed to Dart via getProjectsRoot. */
    fun projectsRootPath(): String = projectsRootDir().absolutePath

    /**
     * Recovery: stop active run, delete prefix + version marker, clear ready cache.
     * Next initialize() will re-extract bootstrap.
     */
    fun wipeRuntime(): WipeResult {
        return try {
            executor.stopActive(latchIfIdle = false)
            runtimeLock.write {
                bootstrapManager.wipeRuntimeData()
            }
            WipeResult(success = true, error = null)
        } catch (e: Exception) {
            RuntimeLogger.e("wipeRuntime failed", e)
            WipeResult(success = false, error = e.message ?: "wipe failed")
        }
    }

    data class WipeResult(val success: Boolean, val error: String?)

    fun stopRun(): Map<String, Any> {
        val stopped = executor.stopActive()
        return if (stopped) {
            mapOf("stopped" to true)
        } else {
            mapOf("stopped" to false, "reason" to "idle")
        }
    }
}
