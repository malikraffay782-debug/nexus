package com.nexus.runtime

import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Thin wrapper around the embedded package manager.
 * Executes via [runLocked] so install/update cannot race with bootstrap re-init.
 * Package mutations are mutually exclusive (separate from the runtime read lock).
 */
class PackageManager(
    private val runLocked: (command: String, timeoutSec: Long) -> ProotExecutor.CommandResult,
    private val pythonInstaller: PythonInstaller? = null,
    private val cppInstaller: CppInstaller? = null
) {

    data class InstallResult(
        val success: Boolean,
        val output: String,
        val error: String = ""
    )

    companion object {
        private val SAFE_NAME = Regex("^[a-zA-Z0-9][a-zA-Z0-9+._-]*$")
        /** Meta-packages satisfied by the host-side C++17 (clang) installer. */
        private val CPP_META = setOf("clang", "clang++", "cpp17", "c++", "g++")
    }

    private val packageMutex = ReentrantLock()

    private fun validateName(name: String): String? {
        if (!SAFE_NAME.matches(name)) {
            return "Invalid package name: '$name'"
        }
        return null
    }

    private fun shellQuote(s: String): String {
        return "'" + s.replace("'", "'\\''") + "'"
    }

    fun update(): InstallResult = packageMutex.withLock {
        val result = runLocked(secureUpdateCommand(), 300)
        return InstallResult(
            success = result.exitCode == 0,
            output = result.stdout,
            error = result.stderr
        )
    }

    fun install(packages: List<String>): InstallResult = packageMutex.withLock {
        if (packages.isEmpty()) {
            return InstallResult(false, "", "No packages specified")
        }

        val seen = linkedSetOf<String>()
        val deduped = packages.filter { seen.add(it) }

        for (pkg in deduped) {
            validateName(pkg)?.let {
                return InstallResult(false, "", it)
            }
        }

        val outputs = StringBuilder()

        // Optional C++17 meta packages → host HTTP clang install (does not touch Python).
        val wantsCpp = deduped.any { it in CPP_META }
        // Packages that still have to go through the guest package manager.
        var toInstall = deduped
        if (wantsCpp && cppInstaller != null) {
            val host = cppInstaller.install()
            outputs.append("—— host C++17 (clang) install ——\n")
            outputs.append(host.output).append('\n')
            if (host.error.isNotBlank()) outputs.append(host.error).append('\n')
            if (host.success) {
                // Only the C++ meta-packages were satisfied on the host. Anything else
                // in the same request must still be installed (previously dropped silently).
                toInstall = deduped.filterNot { it in CPP_META }
                if (toInstall.isEmpty()) {
                    return InstallResult(true, outputs.toString(), "")
                }
            }
            // On host failure, fall through and let the apt path try the whole list.
        }

        fun appendResult(label: String, result: ProotExecutor.CommandResult) {
            outputs.append("—— ").append(label).append(" ——\n")
            if (result.stdout.isNotBlank()) outputs.append(result.stdout).append('\n')
            if (result.stderr.isNotBlank()) outputs.append(result.stderr).append('\n')
            if (result.timedOut) outputs.append("[timed out]\n")
        }

        // Prove proot+shell works before touching apt.
        // Termux /bin/sh is dash with INTERP=/system/bin/linker64 — needs /system bind.
        val probeTrue = runLocked("/bin/true", 20)
        val probe = if (probeTrue.exitCode == 0) {
            val echo = runLocked("echo NEXUS_OK", 20)
            if (echo.exitCode == 0 && echo.stdout.contains("NEXUS_OK")) echo else probeTrue.copy(
                stdout = (probeTrue.stdout + "\n" + echo.stdout).trim(),
                stderr = (probeTrue.stderr + "\n" + echo.stderr).trim()
            )
        } else {
            runLocked("echo NEXUS_OK", 30)
        }
        appendResult("runtime probe", probe)
        val probeOk = probe.exitCode == 0 && (
            probe.stdout.contains("NEXUS_OK") || probeTrue.exitCode == 0
        )
        if (!probeOk) {
            val detail = listOf(probe.stdout, probe.stderr, probeTrue.stderr)
                .filter { it.isNotBlank() }
                .joinToString("\n")
                .ifBlank { "runtime probe failed (exit ${probe.exitCode})" }
            return InstallResult(
                success = false,
                output = outputs.toString(),
                error = detail +
                    "\n\nHint: Permission denied (error=13) = W^X (binary not in nativeLibraryDir). " +
                    "SIGSEGV (139) = proot crash on this device/kernel. " +
                    "Uninstall old APK, install latest build, then Initialize again."
            )
        }

        // Fast-path Python via host HTTP installer (avoids broken/hanging apt+curl under proot).
        val wantsPythonOnly = toInstall.all { it == "python" || it == "python3" }
        if (wantsPythonOnly && pythonInstaller != null) {
            val host = pythonInstaller.install()
            appendResult("host python install", ProotExecutor.CommandResult(
                if (host.success) 0 else 1,
                host.output,
                host.error,
                false
            ))
            if (host.success) {
                return InstallResult(true, outputs.toString(), "")
            }
            outputs.appendLine("Host Python install failed; trying apt/offline fallback...")
        }

        val update = runLocked(secureUpdateCommand(), 300)
        appendResult("pkg update", update)
        if (update.exitCode != 0) {
            val wantsPython = toInstall.any { it == "python" || it == "python3" }
            val nonPython = toInstall.filterNot { it == "python" || it == "python3" }
            // Python can be provided by the host fallback, but apt-only packages cannot.
            fun pythonOnlyResult(): InstallResult =
                if (nonPython.isEmpty()) {
                    InstallResult(true, outputs.toString(), "")
                } else {
                    InstallResult(
                        success = false,
                        output = outputs.toString(),
                        error = "Python installed, but could not install " +
                            "${nonPython.joinToString()} because the package index update failed."
                    )
                }
            if (wantsPython) {
                // Prefer Android HTTP download + dpkg (apt https dies under proot).
                val host = pythonInstaller?.install()
                if (host != null) {
                    appendResult("host python install", ProotExecutor.CommandResult(
                        if (host.success) 0 else 1,
                        host.output,
                        host.error,
                        false
                    ))
                    if (host.success) {
                        return pythonOnlyResult()
                    }
                    outputs.append(host.output).append('\n')
                    if (host.error.isNotBlank()) outputs.append(host.error).append('\n')
                }
                // Last resort: guest curl (often fails for same SSL reason)
                val offline = runLocked(offlinePythonScript(), 600)
                appendResult("offline python install", offline)
                if (offline.exitCode == 0 &&
                    (offline.stdout.contains("PYTHON_OK") || offline.stdout.contains("Python"))
                ) {
                    return pythonOnlyResult()
                }
                if (offline.stdout.isNotBlank()) outputs.append(offline.stdout).append('\n')
                if (offline.stderr.isNotBlank()) outputs.append(offline.stderr).append('\n')
            }
            val detail = listOf(update.stdout, update.stderr)
                .filter { it.isNotBlank() }
                .joinToString("\n")
                .ifBlank { "pkg update failed (exit ${update.exitCode})" }
            val hint = "\n\nHint: apt https broken under proot. Host-side deb download was tried for python."
            return InstallResult(
                success = false,
                output = outputs.toString(),
                error = detail + hint
            )
        }

        val batchSize = 8
        for (batch in toInstall.chunked(batchSize)) {
            val quoted = batch.joinToString(" ") { shellQuote(it) }
            val cmd = """
                export DEBIAN_FRONTEND=noninteractive
                export APT_CONFIG=/dev/null
                export PATH="${'$'}PREFIX/bin:/bin:/usr/bin:${'$'}PATH"
                export LD_LIBRARY_PATH="${'$'}PREFIX/lib${'$'}{LD_LIBRARY_PATH:+:${'$'}LD_LIBRARY_PATH}"
                export SSL_CERT_FILE="${'$'}PREFIX/etc/tls/cert.pem"
                export CURL_CA_BUNDLE="${'$'}PREFIX/etc/tls/cert.pem"
                if command -v apt-get >/dev/null 2>&1; then
                  apt-get \
                    -o APT::Get::AllowUnauthenticated=false \
                    -o Acquire::AllowInsecureRepositories=false \
                    -o Acquire::https::Verify-Peer=true \
                    -o Acquire::https::Verify-Host=true \
                    -o Acquire::http::AllowRedirect=false \
                    -o Acquire::https::AllowRedirect=false \
                    -o Acquire::Retries=0 \
                    -o "Dir::Etc::sourcelist=${'$'}PREFIX/etc/apt/sources.list" \
                    -o "Dir::Etc::sourceparts=-" \
                    install -y $quoted
                elif command -v pkg >/dev/null 2>&1; then
                  pkg \
                    -o APT::Get::AllowUnauthenticated=false \
                    -o Acquire::AllowInsecureRepositories=false \
                    -o Acquire::https::Verify-Peer=true \
                    -o Acquire::https::Verify-Host=true \
                    -o Acquire::http::AllowRedirect=false \
                    -o Acquire::https::AllowRedirect=false \
                    -o Acquire::Retries=0 \
                    -o "Dir::Etc::sourcelist=${'$'}PREFIX/etc/apt/sources.list" \
                    -o "Dir::Etc::sourceparts=-" \
                    install -y $quoted
                else
                  echo "Neither apt-get nor pkg found" >&2
                  exit 127
                fi
            """.trimIndent()
            val result = runLocked(cmd, 600)
            appendResult("pkg install ${batch.joinToString()}", result)
            if (result.exitCode != 0) {
                val detail = listOf(result.stdout, result.stderr)
                    .filter { it.isNotBlank() }
                    .joinToString("\n")
                    .ifBlank { "Install failed for: ${batch.joinToString()}" }
                return InstallResult(
                    success = false,
                    output = outputs.toString(),
                    error = detail
                )
            }
        }
        return InstallResult(true, outputs.toString(), "")
    }

    fun install(packageName: String): InstallResult = install(listOf(packageName))


    private fun secureUpdateCommand(): String {
        val sourceAttempts = AptSources.sources.joinToString("\n") { source ->
            "if try_update ${shellQuote(source)}; then exit 0; fi"
        }
        return """
            export DEBIAN_FRONTEND=noninteractive
            export APT_CONFIG=/dev/null
            export PATH="${'$'}PREFIX/bin:/bin:/usr/bin:${'$'}PATH"
            export LD_LIBRARY_PATH="${'$'}PREFIX/lib:/lib${'$'}{LD_LIBRARY_PATH:+:${'$'}LD_LIBRARY_PATH}"
            export SSL_CERT_FILE="${'$'}PREFIX/etc/tls/cert.pem"
            export CURL_CA_BUNDLE="${'$'}PREFIX/etc/tls/cert.pem"
            mkdir -p "${'$'}PREFIX/etc/apt/apt.conf.d" "${'$'}PREFIX/etc/apt/sources.list.d" "${'$'}PREFIX/var/lib/apt/lists/partial"
            rm -f "${'$'}PREFIX/etc/apt/sources.list.d/"*.list "${'$'}PREFIX/etc/apt/sources.list.d/"*.sources 2>/dev/null || true

            try_update() {
              local src="${'$'}1"
              echo "Using sources: ${'$'}src"
              printf '%s\n' "${'$'}src" > "${'$'}PREFIX/etc/apt/sources.list"
              if command -v apt-get >/dev/null 2>&1; then
                apt-get \
                  -o APT::Get::AllowUnauthenticated=false \
                  -o Acquire::AllowInsecureRepositories=false \
                  -o Acquire::https::Verify-Peer=true \
                  -o Acquire::https::Verify-Host=true \
                  -o Acquire::http::AllowRedirect=false \
                  -o Acquire::https::AllowRedirect=false \
                  -o Acquire::Retries=0 \
                  -o "Dir::Etc::sourcelist=${'$'}PREFIX/etc/apt/sources.list" \
                  -o "Dir::Etc::sourceparts=-" \
                  update -y
              elif command -v pkg >/dev/null 2>&1; then
                pkg \
                  -o APT::Get::AllowUnauthenticated=false \
                  -o Acquire::AllowInsecureRepositories=false \
                  -o Acquire::https::Verify-Peer=true \
                  -o Acquire::https::Verify-Host=true \
                  -o Acquire::http::AllowRedirect=false \
                  -o Acquire::https::AllowRedirect=false \
                  -o Acquire::Retries=0 \
                  -o "Dir::Etc::sourcelist=${'$'}PREFIX/etc/apt/sources.list" \
                  -o "Dir::Etc::sourceparts=-" \
                  update -y
              else
                echo "Neither apt-get nor pkg found" >&2
                exit 127
              fi
            }

            # Only the validated HTTPS sources above are ever written.
            $sourceAttempts
            echo "All apt-get update attempts failed" >&2
            exit 1
        """.trimIndent()
    }

    private fun offlinePythonScript(): String = OfflinePythonScript.script

    fun isInstalled(packageName: String): Boolean {
        if (validateName(packageName) != null) return false
        // Read-only queries need not hold the mutation mutex long-term,
        // but avoid racing mid-install by taking it briefly.
        return packageMutex.withLock {
            val quoted = shellQuote(packageName)
            val result = runLocked(
                """
                if command -v dpkg-query >/dev/null 2>&1; then
                    dpkg-query -W -f='${'$'}{Status}\n' $quoted 2>/dev/null | grep -Fx 'install ok installed'
                elif command -v dpkg >/dev/null 2>&1; then
                    dpkg -s $quoted 2>/dev/null | grep -q '^Status:.*installed'
                else
                    pkg list-installed 2>/dev/null | awk '{print ${'$'}1}' | grep -Fx $quoted
                fi
                """.trimIndent(),
                60
            )
            result.exitCode == 0
        }
    }

    fun remove(packageName: String): InstallResult = packageMutex.withLock {
        validateName(packageName)?.let {
            return InstallResult(false, "", it)
        }

        val quoted = shellQuote(packageName)
        val cmd = """
            if command -v pkg >/dev/null 2>&1; then
                pkg uninstall -y $quoted
            else
                apt-get remove -y $quoted
            fi
        """.trimIndent()

        val result = runLocked(cmd, 120)
        return InstallResult(
            success = result.exitCode == 0,
            output = result.stdout,
            error = result.stderr
        )
    }
}
