package com.nexus.runtime

import android.content.Context
import java.io.File

/** Optional C++17 toolchain installer (clang++), downloaded outside proot. */
class CppInstaller(
    private val context: Context,
    private val runLocked: (command: String, timeoutSec: Long) -> ProotExecutor.CommandResult
) {
    data class Result(val success: Boolean, val output: String, val error: String = "")

    companion object {
        private const val BASE = "https://packages-cf.termux.dev/apt/termux-main"
        private const val PACKAGES_GZ = "$BASE/dists/stable/main/binary-aarch64/Packages.gz"
        private const val CONNECT_TIMEOUT_MS = 30_000
        private const val INDEX_READ_TIMEOUT_MS = 60_000
        private const val DEB_READ_TIMEOUT_MS = 180_000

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
            val indexText = downloadPackagesIndex(log)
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
                downloadToFile("$BASE/${meta.filename}", out, expected)
                // SecureHttp verifies the .part file before the atomic move;
                // verify the destination once more at the dpkg boundary.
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
                if ! dpkg -i ${'$'}DEBS 2>/tmp/dpkg-cpp.err; then
                  echo "dpkg -i failed" >&2
                  tail -40 /tmp/dpkg-cpp.err >&2
                  exit 1
                fi
                if ! dpkg --configure -a 2>>/tmp/dpkg-cpp.err; then
                  echo "dpkg --configure -a failed" >&2
                  tail -40 /tmp/dpkg-cpp.err >&2
                  exit 1
                fi
                if command -v clang++ >/dev/null 2>&1; then
                  echo CPP_OK
                  clang++ --version | head -3
                  echo 'int main(){return 0;}' > /tmp/ga_cpp17_test.cpp
                  if clang++ -std=c++17 -O0 -o /tmp/ga_cpp17_test /tmp/ga_cpp17_test.cpp 2>/tmp/ga_cpp17_test.err; then
                    echo CPP17_COMPILE_OK
                  else
                    echo CPP17_COMPILE_FAIL >&2
                    cat /tmp/ga_cpp17_test.err >&2
                    exit 1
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

            val ok = cppInstallSucceeded(dpkg.exitCode, dpkg.stdout)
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

    private fun guestVerify(command: String, timeout: Long): RepoIndexAuth.RunnerResult {
        val r = runLocked(command, timeout)
        return RepoIndexAuth.RunnerResult(r.exitCode, r.stdout, r.stderr, r.timedOut)
    }

    private fun downloadPackagesIndex(log: StringBuilder): String {
        // Authenticated chain (port of scripts/fetch-packages.sh): verify
        // InRelease in the guest against the pinned keyring, then require
        // the index bytes to match the signed size + SHA256. Trust failures
        // throw RepoTrustException and abort — there is only one mirror
        // here, so nothing can silently fall back to unverified bytes.
        val inReleaseUrl = "$BASE/${RepoIndexAuth.INRELEASE_REL}"
        log.appendLine("Fetching verified InRelease: $inReleaseUrl")
        val inReleaseBytes = SecureHttp.request(
            inReleaseUrl,
            CONNECT_TIMEOUT_MS,
            INDEX_READ_TIMEOUT_MS
        ) { conn -> conn.inputStream.readBytes() }

        val staging = File(context.filesDir, "nexus-runtime/tmp/repo-InRelease-cpp")
        val trust = RepoIndexAuth.verifyInReleaseWithGuest(
            ::guestVerify,
            staging,
            inReleaseBytes,
            log
        )
        if (trust != null) throw RepoTrustException(trust)

        val inRelease = String(inReleaseBytes, Charsets.UTF_8)
        val entry = RepoIndexAuth.signedIndexEntry(inRelease, RepoIndexAuth.INDEX_PATH)
            ?: throw RepoTrustException(
                "${RepoIndexAuth.INDEX_PATH} not uniquely listed in the verified InRelease"
            )

        log.appendLine("Fetching authenticated index: $PACKAGES_GZ")
        val gz = SecureHttp.request(
            PACKAGES_GZ,
            CONNECT_TIMEOUT_MS,
            INDEX_READ_TIMEOUT_MS
        ) { conn -> conn.inputStream.readBytes() }
        if (gz.size.toLong() != entry.size) {
            throw RepoTrustException(
                "Packages.gz size ${gz.size} != signed ${entry.size} — index not covered by verified InRelease"
            )
        }
        val actual = RepoIndexAuth.sha256Hex(gz)
        if (actual != entry.sha256) {
            throw RepoTrustException(
                "Packages.gz SHA256 $actual != signed ${entry.sha256} — index not covered by verified InRelease"
            )
        }
        log.appendLine("Index authenticated against pinned InRelease")
        return RepoIndexAuth.decompressGzip(gz)
    }

    private fun downloadToFile(url: String, out: File, expectedSha256: String) {
        SecureHttp.downloadToFile(
            url,
            out,
            expectedSha256,
            CONNECT_TIMEOUT_MS,
            DEB_READ_TIMEOUT_MS
        )
    }
}

/** A toolchain is ready only after dpkg and an actual C++17 compile both succeed. */
internal fun cppInstallSucceeded(exitCode: Int, output: String): Boolean =
    exitCode == 0 && output.contains("CPP_OK") && output.contains("CPP17_COMPILE_OK")
