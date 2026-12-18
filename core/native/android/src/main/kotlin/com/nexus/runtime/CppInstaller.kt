package com.nexus.runtime

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.GZIPInputStream

/**
 * Optional C++17 toolchain installer (clang++).
 *
 * Same pattern as [PythonInstaller]: download Termux .deb packages with the
 * Android HTTP stack (outside proot), then dpkg inside the guest.
 * Never forced — user installs on demand from Settings / Languages.
 */
class CppInstaller(
    private val context: Context,
    private val runLocked: (command: String, timeoutSec: Long) -> ProotExecutor.CommandResult
) {
    data class Result(val success: Boolean, val output: String, val error: String = "")

    companion object {
        private const val BASE = "https://packages-cf.termux.dev/apt/termux-main"
        private const val PACKAGES_GZ = "$BASE/dists/stable/main/binary-aarch64/Packages.gz"

        // clang++ / C++17 stack — dpkg resolves order; missing index entries are skipped.
        private val NEED = listOf(
            "libandroid-support",
            "libandroid-posix-semaphore",
            "libllvm",
            "compiler-rt",
            "libcompiler-rt-lite-android-21",
            "libcompiler-rt",
            "binutils",
            "binutils-bin",
            "libandroid-spawn",
            "libc++",
            "ndk-sysroot",
            "clang"
        )
    }

    private val debsDir: File
        get() = File(context.filesDir, "nexus-runtime/host-debs-cpp").also { it.mkdirs() }

    fun install(): Result {
        val log = StringBuilder()
        try {
            log.appendLine("Downloading Termux package index for C++17 (Android HTTP)...")
            val indexText = downloadPackagesIndex()
            log.appendLine("Index size=${indexText.length}")

            val index = DebianPackagesIndex.parse(indexText)
            val wanted = mutableListOf<DebianPackage>()
            for (pkg in NEED) {
                val meta = index[pkg]
                if (meta == null) {
                    log.appendLine("skip $pkg (not in index)")
                    continue
                }
                wanted.add(meta)
            }
            if (wanted.none { it.filename.contains("/clang_") }) {
                return Result(false, log.toString(), "clang package not found in Termux index")
            }

            // Every deb must match the SHA256 declared in the index — no exceptions.
            for (meta in wanted) {
                val name = meta.filename.substringAfterLast('/')
                val expected = meta.sha256
                    ?: return Result(
                        false,
                        log.toString(),
                        "refusing $name: Packages index has no SHA-256"
                    )
                val out = File(debsDir, name)
                if (out.isFile && out.length() > 1000) {
                    val problem = PackageIntegrity.verify(out, expected)
                    if (problem == null) {
                        log.appendLine("cached $name (${out.length()} bytes, sha256 ok)")
                        continue
                    }
                    log.appendLine("discarding unverified cache: $problem")
                    out.delete()
                }
                log.appendLine("GET ${meta.filename}")
                downloadToFile("$BASE/${meta.filename}", out)
                val problem = PackageIntegrity.verify(out, expected)
                if (problem != null) {
                    out.delete()
                    return Result(false, log.toString(), problem)
                }
                log.appendLine("saved $name (${out.length()} bytes, sha256 ok)")
            }

            // Guest dir is rebuilt from verified debs only, so a stale (or hand-placed)
            // file can never reach dpkg.
            val guestDebs = File(context.filesDir, "nexus-runtime/tmp/host-debs-cpp")
            guestDebs.mkdirs()
            guestDebs.listFiles()?.forEach { if (it.name.endsWith(".deb")) it.delete() }
            for (meta in wanted) {
                val name = meta.filename.substringAfterLast('/')
                val src = File(debsDir, name)
                if (src.isFile) src.copyTo(File(guestDebs, name), overwrite = true)
            }

            log.appendLine("Running dpkg -i for C++17 toolchain inside proot...")
            val dpkg = runLocked(
                """
                export PATH="${'$'}PREFIX/bin:/bin:/usr/bin:${'$'}PATH"
                export LD_LIBRARY_PATH="${'$'}PREFIX/lib:/lib"
                export DEBIAN_FRONTEND=noninteractive
                set +e
                DEBS=""
                if ls /tmp/host-debs-cpp/*.deb >/dev/null 2>&1; then
                  DEBS=/tmp/host-debs-cpp/*.deb
                fi
                if [ -z "${'$'}DEBS" ]; then
                  echo "no C++ deb files visible in guest" >&2
                  ls -la /tmp >&2
                  exit 1
                fi
                dpkg -i ${'$'}DEBS 2>/tmp/dpkg-cpp.err
                dpkg --configure -a 2>>/tmp/dpkg-cpp.err
                if command -v clang++ >/dev/null 2>&1; then
                  echo CPP_OK
                  clang++ --version | head -3
                  echo 'int main(){return 0;}' > /tmp/ga_cpp17_test.cpp
                  if clang++ -std=c++17 -O0 -o /tmp/ga_cpp17_test /tmp/ga_cpp17_test.cpp 2>/tmp/ga_cpp17_test.err; then
                    echo CPP17_COMPILE_OK
                  else
                    echo CPP17_COMPILE_FAIL >&2
                    cat /tmp/ga_cpp17_test.err >&2
                  fi
                  exit 0
                fi
                echo "clang++ missing after dpkg" >&2
                tail -40 /tmp/dpkg-cpp.err >&2
                exit 1
                """.trimIndent(),
                900
            )
            log.appendLine(dpkg.stdout)
            if (dpkg.stderr.isNotBlank()) log.appendLine(dpkg.stderr)

            val ok = dpkg.exitCode == 0 &&
                (dpkg.stdout.contains("CPP_OK") || dpkg.stdout.contains("clang"))
            return if (ok) {
                Result(true, log.toString(), "")
            } else {
                Result(false, log.toString(), "dpkg C++17 install failed (exit ${dpkg.exitCode})")
            }
        } catch (e: Exception) {
            RuntimeLogger.e("CppInstaller failed", e)
            return Result(false, log.toString(), e.message ?: "download/install error")
        }
    }

    private fun downloadPackagesIndex(): String {
        val conn = (URL(PACKAGES_GZ).openConnection() as HttpURLConnection).apply {
            connectTimeout = 30_000
            readTimeout = 60_000
            instanceFollowRedirects = true
            requestMethod = "GET"
            setRequestProperty("User-Agent", "NexusStudio/1.0")
        }
        try {
            if (conn.responseCode !in 200..299) {
                throw IllegalStateException("Packages.gz HTTP ${conn.responseCode}")
            }
            return GZIPInputStream(conn.inputStream).bufferedReader().use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }

    private fun downloadToFile(url: String, out: File) {
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 30_000
            readTimeout = 180_000
            instanceFollowRedirects = true
            requestMethod = "GET"
            setRequestProperty("User-Agent", "NexusStudio/1.0")
        }
        try {
            if (conn.responseCode !in 200..299) {
                throw IllegalStateException("HTTP ${conn.responseCode} for $url")
            }
            conn.inputStream.use { input ->
                FileOutputStream(out).use { output ->
                    input.copyTo(output)
                }
            }
        } finally {
            conn.disconnect()
        }
    }
}
