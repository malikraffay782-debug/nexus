package com.nexus.runtime

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.GZIPInputStream

/**
 * Installs Termux Python by downloading .deb packages with the Android HTTP
 * stack (outside proot), resolving Pre-Depends/Depends from Packages.gz,
 * and running dpkg inside the guest in dependency order.
 */
class PythonInstaller(
    private val context: Context,
    private val runLocked: (command: String, timeoutSec: Long) -> ProotExecutor.CommandResult
) {
    data class Result(val success: Boolean, val output: String, val error: String = "")

    private data class PkgMeta(
        val name: String,
        val filename: String,
        val preDepends: List<String>,
        val depends: List<String>
    )

    companion object {
        private val MIRRORS = listOf(
            "https://packages.termux.dev/apt/termux-main",
            "https://mirrors.tuna.tsinghua.edu.cn/termux/apt/termux-main",
            "https://mirror.fcix.net/termux/termux-main",
            "https://grimler.se/termux/termux-main",
            "https://packages-cf.termux.dev/apt/termux-main"
        )
        private const val PACKAGES_REL = "dists/stable/main/binary-aarch64/Packages.gz"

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

    fun install(): Result {
        val log = StringBuilder()
        try {
            log.appendLine("Downloading Termux package index (Android HTTP)...")
            val (activeBase, indexText) = downloadPackagesIndex(log)
            log.appendLine("Index size=${indexText.length}")

            val indexMap = parsePackagesIndex(indexText)
            val orderedPkgs = resolveDependencyOrder(NEED, indexMap)

            val filenames = mutableListOf<String>()
            val preDepTargets = linkedSetOf<String>()
            for (pkg in orderedPkgs) {
                val meta = indexMap[pkg]
                if (meta == null) {
                    log.appendLine("skip $pkg (not in index)")
                    continue
                }
                filenames.add(meta.filename)
                preDepTargets.addAll(meta.preDepends)
            }

            if (filenames.none { it.contains("/python_") }) {
                return Result(false, log.toString(), "python package not found in Termux index")
            }

            val preDepFilenames = orderedPkgs
                .filter { it in preDepTargets }
                .mapNotNull { indexMap[it]?.filename?.substringAfterLast('/') }

            for (fn in filenames) {
                val name = fn.substringAfterLast('/')
                val out = File(debsDir, name)
                if (out.isFile && out.length() > 1000) {
                    log.appendLine("cached $name (${out.length()} bytes)")
                    continue
                }
                log.appendLine("GET $fn")
                downloadDebWithFallback(activeBase, fn, out)
                log.appendLine("saved $name (${out.length()} bytes)")
            }

            val guestDebs = File(context.filesDir, "nexus-runtime/tmp/host-debs")
            guestDebs.mkdirs()
            guestDebs.listFiles()?.forEach { if (it.name.endsWith(".deb")) it.delete() }

            val activeNames = filenames.map { it.substringAfterLast('/') }.toSet()
            for (name in activeNames) {
                val src = File(debsDir, name)
                if (src.isFile) {
                    src.copyTo(File(guestDebs, name), overwrite = true)
                }
            }

            val preDepListStr = preDepFilenames.joinToString(" ") { "/tmp/host-debs/$it" }

            log.appendLine("Running dpkg -i inside proot (pre-deps first)...")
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
                for pdeb in $preDepListStr; do
                  if [ -f "${'$'}pdeb" ]; then
                    dpkg -i "${'$'}pdeb" 2>>/tmp/dpkg.err
                    dpkg --configure -a 2>>/tmp/dpkg.err
                  fi
                done
                dpkg -i /tmp/host-debs/*.deb 2>>/tmp/dpkg.err
                dpkg --configure -a 2>>/tmp/dpkg.err
                if command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1; then
                  echo PYTHON_OK
                  python3 --version 2>/dev/null || python --version
                  exit 0
                fi
                echo "python missing after dpkg" >&2
                tail -40 /tmp/dpkg.err >&2
                exit 1
                """.trimIndent(),
                600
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

    private fun downloadPackagesIndex(log: StringBuilder): Pair<String, String> {
        var lastError: Exception? = null
        for (base in MIRRORS) {
            val url = "$base/$PACKAGES_REL"
            log.appendLine("Trying mirror: $base")
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                connectTimeout = 10_000
                readTimeout = 45_000
                instanceFollowRedirects = true
                requestMethod = "GET"
                setRequestProperty("User-Agent", "NexusStudio/1.0")
            }
            try {
                if (conn.responseCode !in 200..299) {
                    throw IllegalStateException("Packages.gz HTTP ${conn.responseCode}")
                }
                val text = GZIPInputStream(conn.inputStream).bufferedReader().use { it.readText() }
                return base to text
            } catch (e: Exception) {
                lastError = e
                log.appendLine("Mirror failed ($base): ${e.message}")
            } finally {
                conn.disconnect()
            }
        }
        throw IllegalStateException("All Termux mirrors failed: ${lastError?.message}", lastError)
    }

    private fun downloadDebWithFallback(preferredBase: String, relPath: String, dest: File) {
        val ordered = listOf(preferredBase) + MIRRORS.filter { it != preferredBase }
        var lastError: Exception? = null
        for (base in ordered) {
            try {
                downloadToFile("$base/$relPath", dest)
                return
            } catch (e: Exception) {
                lastError = e
            }
        }
        throw IllegalStateException("Failed to download $relPath: ${lastError?.message}", lastError)
    }

    private fun parseDepList(raw: String): List<String> {
        return raw.split(',')
            .mapNotNull { entry ->
                val clean = entry.substringBefore('|')
                    .substringBefore('(')
                    .substringBefore(':')
                    .trim()
                clean.ifEmpty { null }
            }
    }

    private fun parsePackagesIndex(index: String): Map<String, PkgMeta> {
        val map = LinkedHashMap<String, PkgMeta>()
        var name: String? = null
        var filename: String? = null
        var preDepends: List<String> = emptyList()
        var depends: List<String> = emptyList()

        fun flush() {
            val n = name
            val fn = filename
            if (!n.isNullOrEmpty() && !fn.isNullOrEmpty() && !map.containsKey(n)) {
                map[n] = PkgMeta(n, fn, preDepends, depends)
            }
            name = null
            filename = null
            preDepends = emptyList()
            depends = emptyList()
        }

        for (line in index.lineSequence()) {
            when {
                line.isBlank() -> flush()
                line.startsWith("Package: ") -> name = line.substringAfter("Package: ").trim()
                line.startsWith("Filename: ") -> filename = line.substringAfter("Filename: ").trim()
                line.startsWith("Pre-Depends: ") -> preDepends = parseDepList(line.substringAfter("Pre-Depends: "))
                line.startsWith("Depends: ") -> depends = parseDepList(line.substringAfter("Depends: "))
            }
        }
        flush()
        return map
    }

    private fun resolveDependencyOrder(seeds: List<String>, indexMap: Map<String, PkgMeta>): List<String> {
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

    private fun downloadToFile(url: String, dest: File) {
        val tmp = File(dest.absolutePath + ".partial")
        val conn = (URL(url).openConnection() as HttpURLConnection).apply {
            connectTimeout = 10_000
            readTimeout = 120_000
            instanceFollowRedirects = true
            requestMethod = "GET"
            setRequestProperty("User-Agent", "NexusStudio/1.0")
        }
        try {
            if (conn.responseCode !in 200..299) {
                throw IllegalStateException("HTTP ${conn.responseCode} for $url")
            }
            conn.inputStream.use { input ->
                FileOutputStream(tmp).use { output ->
                    input.copyTo(output)
                }
            }
            if (!tmp.renameTo(dest)) {
                tmp.copyTo(dest, overwrite = true)
                tmp.delete()
            }
        } finally {
            conn.disconnect()
            if (tmp.exists() && !dest.exists()) tmp.delete()
        }
    }
}
