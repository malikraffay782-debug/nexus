package com.nexus.runtime

import android.content.Context
import java.io.File

/**
 * Installs Termux Python by downloading .deb packages with the Android HTTP
 * stack (outside proot), resolving Pre-Depends/Depends from Packages.gz,
 * and running dpkg inside the guest in dependency order.
 *
 * Uses a strict wall-clock deadline and tracks dead mirrors so a blocked
 * network fails fast instead of hanging for hours.
 */
class PythonInstaller(
    private val context: Context,
    private val runLocked: (command: String, timeoutSec: Long) -> ProotExecutor.CommandResult
) {
    data class Result(val success: Boolean, val output: String, val error: String = "")

    companion object {
        private val MIRRORS = listOf(
            "https://packages.termux.dev/apt/termux-main",
            "https://mirrors.tuna.tsinghua.edu.cn/termux/apt/termux-main",
            "https://mirror.fcix.net/termux/termux-main",
            "https://grimler.se/termux/termux-main",
            "https://packages-cf.termux.dev/apt/termux-main"
        )
        private const val PACKAGES_REL = "dists/stable/main/binary-aarch64/Packages.gz"
        private const val CONNECT_TIMEOUT_MS = 8_000
        private const val INDEX_READ_TIMEOUT_MS = 20_000
        private const val DEB_READ_TIMEOUT_MS = 25_000
        private const val OVERALL_DEADLINE_MS = 180_000L

        private val NEED = listOf(
            "libandroid-support",
            "libandroid-posix-semaphore",
            "libbz2",
            "libcrypt",
            "libexpat",
            "libffi",
            "liblzma",
            "libsqlite",
            "ncurses",
            "ncurses-ui-libs",
            "openssl3",
            "openssl",
            "readline",
            "gdbm",
            "zlib",
            "zstd",
            "python"
        )
    }

    private val debsDir: File
        get() = File(context.filesDir, "nexus-runtime/host-debs").also { it.mkdirs() }

    private fun checkDeadline(deadlineMs: Long, phase: String) {
        if (System.currentTimeMillis() > deadlineMs) {
            throw IllegalStateException("Timed out during $phase (90s overall limit). Check internet/VPN and retry.")
        }
    }

    fun install(): Result {
        val log = StringBuilder()
        val deadlineMs = System.currentTimeMillis() + OVERALL_DEADLINE_MS
        val deadMirrors = mutableSetOf<String>()
        try {
            log.appendLine("Downloading Termux package index (Android HTTP)...")
            val (activeBase, indexText) = downloadPackagesIndex(log, deadMirrors, deadlineMs)
            log.appendLine("Using mirror: $activeBase (index size=${indexText.length})")

            val indexMap = DebianPackagesIndex.parse(indexText)
            val orderedPkgs = resolveDependencyOrder(NEED, indexMap)

            val wanted = mutableListOf<DebianPackage>()
            for (pkg in orderedPkgs) {
                val meta = indexMap[pkg]
                if (meta == null) {
                    log.appendLine("skip $pkg (not in index)")
                    continue
                }
                wanted.add(meta)
            }

            if (wanted.none { it.filename.contains("/python_") }) {
                return Result(false, log.toString(), "python package not found in Termux index")
            }

            // Fail closed: a deb is installed only when it matches the SHA256 from the index.
            for (meta in wanted) {
                checkDeadline(deadlineMs, "downloading ${meta.filename}")
                val name = meta.filename.substringAfterLast('/')
                val expected = meta.sha256
                    ?: return Result(
                        false,
                        log.toString(),
                        "refusing $name: Packages index has no SHA-256"
                    )
                val out = File(debsDir, name)
                val validDebHeader = out.isFile && out.length() > 1000 && runCatching {
                    val magic = ByteArray(8)
                    val read = out.inputStream().use { it.read(magic) }
                    read == 8 && String(magic, Charsets.US_ASCII) == "!<arch>\n"
                }.getOrDefault(false)
                if (validDebHeader) {
                    val problem = PackageIntegrity.verify(out, expected)
                    if (problem == null) {
                        log.appendLine("cached $name (${out.length()} bytes, sha256 ok)")
                        continue
                    }
                    log.appendLine("discarding unverified cache: $problem")
                } else if (out.exists()) {
                    log.appendLine("removing corrupt cache $name (${out.length()} bytes)")
                }
                if (out.exists()) out.delete()
                log.appendLine("GET ${meta.filename}")
                downloadDebWithFallback(
                    activeBase,
                    meta.filename,
                    out,
                    expected,
                    deadMirrors,
                    deadlineMs
                )
                log.appendLine("saved $name (${out.length()} bytes, sha256 ok)")
            }

            val guestDebs = File(context.filesDir, "nexus-runtime/tmp/host-debs")
            guestDebs.mkdirs()
            guestDebs.listFiles()?.forEach { if (it.name.endsWith(".deb")) it.delete() }

            // Copy verified debs only — nothing else can reach dpkg -i.
            for (meta in wanted) {
                val name = meta.filename.substringAfterLast('/')
                val src = File(debsDir, name)
                if (src.isFile) {
                    src.copyTo(File(guestDebs, name), overwrite = true)
                }
            }

            val installFilenames = wanted.map { it.filename.substringAfterLast('/') }.distinct()
            val installListStr = installFilenames.joinToString(" ") { "/tmp/host-debs/$it" }

            log.appendLine("Installing ${installFilenames.size} deb packages inside proot...")
            val dpkg = runLocked(
                """
                export PATH="${'$'}PREFIX/bin:/bin:/usr/bin:${'$'}PATH"
                export LD_LIBRARY_PATH="${'$'}PREFIX/lib:/lib"
                export DEBIAN_FRONTEND=noninteractive
                set +e
                : > /tmp/dpkg.err
                if ! ls /tmp/host-debs/*.deb >/dev/null 2>&1; then
                  echo "no deb files visible in guest" >&2
                  ls -la /tmp >&2
                  exit 1
                fi
                for deb in $installListStr; do
                  [ -f "${'$'}deb" ] || continue
                  name=$(basename "${'$'}deb")
                  echo "-> ${'$'}name"
                  if command -v timeout >/dev/null 2>&1; then
                    timeout 60 dpkg -i "${'$'}deb" </dev/null >>/tmp/dpkg.err 2>&1
                    rc=${'$'}?
                  else
                    dpkg -i "${'$'}deb" </dev/null >>/tmp/dpkg.err 2>&1
                    rc=${'$'}?
                  fi
                  if [ "${'$'}rc" -ne 0 ]; then
                    echo "dpkg failed for ${'$'}name (rc=${'$'}rc)" >&2
                    tail -40 /tmp/dpkg.err >&2
                    exit 1
                  fi
                done
                dpkg --configure -a </dev/null >>/tmp/dpkg.err 2>&1
                rc=${'$'}?
                if [ "${'$'}rc" -ne 0 ]; then
                  echo "dpkg --configure -a failed (rc=${'$'}rc)" >&2
                  tail -40 /tmp/dpkg.err >&2
                  exit 1
                fi
                if command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1; then
                  echo PYTHON_OK
                  python3 --version 2>/dev/null || python --version
                  if command -v python3 >/dev/null 2>&1; then
                    python3 -c "import sys
for m in ('ssl','sqlite3','ctypes','zlib','bz2','lzma'):
    try: __import__(m)
    except Exception as e: print('WARN missing stdlib:', m, e, file=sys.stderr)" 2>&1 || true
                  fi
                  exit 0
                fi
                echo "python missing after install" >&2
                tail -40 /tmp/dpkg.err >&2
                exit 1
                """.trimIndent(),
                240
            )
            log.appendLine(dpkg.stdout)
            if (dpkg.stderr.isNotBlank()) log.appendLine(dpkg.stderr)

            val ok = dpkg.exitCode == 0 &&
                (dpkg.stdout.contains("PYTHON_OK") || dpkg.stdout.contains("Python"))
            return if (ok) {
                Result(true, log.toString(), "")
            } else {
                Result(false, log.toString(), "dpkg python install failed (exit ${dpkg.exitCode})")
            }
        } catch (e: Exception) {
            RuntimeLogger.e("PythonInstaller failed", e)
            return Result(false, log.toString(), e.message ?: "download/install error")
        }
    }

    private fun guestVerify(command: String, timeout: Long): RepoIndexAuth.RunnerResult {
        val r = runLocked(command, timeout)
        return RepoIndexAuth.RunnerResult(r.exitCode, r.stdout, r.stderr, r.timedOut)
    }

    private fun downloadPackagesIndex(
        log: StringBuilder,
        deadMirrors: MutableSet<String>,
        deadlineMs: Long
    ): Pair<String, String> {
        var lastError: Exception? = null
        for (base in MIRRORS) {
            checkDeadline(deadlineMs, "fetching package index")
            log.appendLine("Trying mirror: $base")
            try {
                // 1. Fetch the repository metadata over HTTPS.
                val inReleaseBytes = SecureHttp.request(
                    "$base/${RepoIndexAuth.INRELEASE_REL}",
                    CONNECT_TIMEOUT_MS,
                    INDEX_READ_TIMEOUT_MS
                ) { conn -> conn.inputStream.readBytes() }
                checkDeadline(deadlineMs, "verifying InRelease")

                // 2. Verify the signature in the guest against the pinned
                // keyring. A trust failure aborts the whole install — it is
                // never treated as a dead mirror.
                val staging = File(context.filesDir, "nexus-runtime/tmp/repo-InRelease")
                val trust = RepoIndexAuth.verifyInReleaseWithGuest(
                    ::guestVerify,
                    staging,
                    inReleaseBytes,
                    log
                )
                if (trust != null) throw RepoTrustException(trust)

                // 3. The index path must be covered by the verified signature.
                val inRelease = String(inReleaseBytes, Charsets.UTF_8)
                val entry = RepoIndexAuth.signedIndexEntry(inRelease, PACKAGES_REL)
                    ?: throw RepoTrustException(
                        "$PACKAGES_REL not uniquely listed in the verified InRelease"
                    )

                // 4. Download the index and require size + SHA256 equality
                // with the signed values before a single stanza is parsed.
                val gz = SecureHttp.request(
                    "$base/$PACKAGES_REL",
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
                log.appendLine("Index authenticated against pinned InRelease ($base)")
                return base to RepoIndexAuth.decompressGzip(gz)
            } catch (e: RepoTrustException) {
                // Authentication failed: no mirror fallback, ever.
                throw e
            } catch (e: Exception) {
                deadMirrors.add(base)
                lastError = e
                log.appendLine("Mirror failed ($base): ${e.message}")
            }
        }
        throw IllegalStateException("All Termux mirrors unreachable: ${lastError?.message}", lastError)
    }

    private fun downloadDebWithFallback(
        preferredBase: String,
        relPath: String,
        dest: File,
        expectedSha256: String,
        deadMirrors: MutableSet<String>,
        deadlineMs: Long
    ) {
        val candidates = (listOf(preferredBase) + MIRRORS.filter { it != preferredBase })
            .filter { it !in deadMirrors }
        if (candidates.isEmpty()) {
            throw IllegalStateException("No reachable Termux mirrors left for $relPath")
        }
        var lastError: Exception? = null
        for (base in candidates) {
            checkDeadline(deadlineMs, "downloading $relPath")
            try {
                downloadToFile("$base/$relPath", dest, expectedSha256)
                // A fallback mirror is not trusted either: verify before returning.
                // SecureHttp has already verified the .part file and moved it
                // atomically; this is a second check at the installation boundary.
                val problem = PackageIntegrity.verify(dest, expectedSha256)
                if (problem == null) return
                dest.delete()
                lastError = IllegalStateException("$problem (from $base)")
            } catch (e: Exception) {
                if (e is java.net.UnknownHostException || e is java.net.ConnectException) {
                    deadMirrors.add(base)
                }
                lastError = e
            }
        }
        throw IllegalStateException("Failed to download $relPath: ${lastError?.message}", lastError)
    }

    private fun resolveDependencyOrder(seeds: List<String>, indexMap: Map<String, DebianPackage>): List<String> {
        val ordered = mutableListOf<String>()
        val visited = mutableSetOf<String>()
        val visiting = mutableSetOf<String>()

        fun dfs(pkg: String) {
            if (pkg in visited || pkg in visiting) return
            visiting.add(pkg)
            val meta = indexMap[pkg]
            if (meta != null) {
                for (d in meta.preDepends) dfs(d)
                for (d in meta.depends) dfs(d)
            }
            visiting.remove(pkg)
            visited.add(pkg)
            ordered.add(pkg)
        }

        for (seed in seeds) dfs(seed)
        return ordered
    }

    private fun downloadToFile(url: String, dest: File, expectedSha256: String) {
        SecureHttp.downloadToFile(
            url,
            dest,
            expectedSha256,
            CONNECT_TIMEOUT_MS,
            DEB_READ_TIMEOUT_MS
        )
    }
}
