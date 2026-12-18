package com.nexus.runtime

import java.io.File
import java.security.MessageDigest

/**
 * Integrity helpers for Termux `.deb` downloads.
 *
 * Every package installed with `dpkg -i` must match the `SHA256:` field of the
 * fetched `Packages` index. Verification is fail closed: a missing, malformed
 * or mismatching digest is never handed to dpkg.
 *
 * This helper authenticates bytes against the downloaded index only. It does
 * **not** verify Debian InRelease/Release.gpg signatures; that separate trust
 * boundary is intentionally not implied by this class.
 */
internal object PackageIntegrity {

    private val SHA256_HEX = Regex("^[0-9a-fA-F]{64}$")
    private val WINDOWS_OR_URI_ABSOLUTE = Regex("^[A-Za-z][A-Za-z0-9+.-]*:")
    private const val BUFFER_SIZE = 64 * 1024

    /** Canonical lowercase SHA-256, or null for missing/malformed input. */
    fun normalizeSha256(raw: String?): String? {
        // Only horizontal whitespace is ignored around a digest. Newlines,
        // NULs and other control characters are not silently trimmed away.
        val value = raw?.trim { it == ' ' || it == '\t' }.orEmpty()
        if (value.any { Character.isISOControl(it) }) return null
        return if (SHA256_HEX.matches(value)) value.lowercase() else null
    }

    /**
     * Return a reason when a Debian Filename is not a safe relative path.
     * The raw value is checked before trimming so embedded controls cannot be
     * hidden by normalization.
     */
    internal fun filenameProblem(raw: String?): String? {
        if (raw == null) return "missing"
        if (raw.any { Character.isISOControl(it) }) return "control character"
        val value = raw.trim()
        if (value.isEmpty()) return "empty"
        if (value.startsWith("/") || WINDOWS_OR_URI_ABSOLUTE.containsMatchIn(value)) {
            return "absolute path or URI"
        }
        if (value.contains('\\')) return "backslash"
        if (value.contains("..")) return "parent traversal"
        if (value.any { it.isWhitespace() }) return "whitespace"
        if (value.contains('?') || value.contains('#')) return "URL delimiter"
        if (value.endsWith('/')) return "directory path"
        if (value.split('/').any { it.isEmpty() || it == "." }) return "empty or dot path segment"
        // Debian pool names used by the installers are ASCII paths. In
        // particular, do not let quotes, semicolons, dollar signs, glob
        // characters or backticks reach the generated dpkg shell loop.
        if (value.any { c ->
                !(c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "._+/-")
            }
        ) return "unsupported character"
        return null
    }

    /** Validate and normalize a Filename, throwing on every unsafe form. */
    fun requireSafeFilename(raw: String?): String {
        val problem = filenameProblem(raw)
        if (problem != null) throw IllegalArgumentException("Unsafe Filename: $problem")
        return raw!!.trim()
    }

    /** Streaming SHA-256 of [file] as lowercase hex. */
    fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    /**
     * Verifies [file] against the digest declared by the downloaded index.
     *
     * @return `null` when the file is present and matches, otherwise a short
     *         human-readable reason (safe to surface in install logs).
     */
    fun verify(file: File, declaredSha256: String?): String? {
        val expected = normalizeSha256(declaredSha256)
            ?: return "refusing ${file.name}: Packages index has no valid SHA-256"
        if (!file.isFile) return "refusing ${file.name}: file is missing"
        val actual = sha256Hex(file)
        return if (actual == expected) {
            null
        } else {
            "refusing ${file.name}: SHA-256 mismatch (expected $expected, got $actual)"
        }
    }
}

/** One paragraph of a Debian `Packages` index, limited to the fields we use. */
internal data class DebianPackage(
    val name: String,
    val filename: String,
    /** Normalized digest from `SHA256:` — null when absent or malformed. */
    val sha256: String?,
    val preDepends: List<String> = emptyList(),
    val depends: List<String> = emptyList()
) {
    init {
        val problem = PackageIntegrity.filenameProblem(filename)
        require(problem == null) { "Unsafe Debian Filename '$filename': $problem" }
    }
}

/**
 * Parser for the (gzip-decompressed) Termux `Packages` index.
 * First stanza wins, matching apt's own behaviour for duplicate names.
 * Unsafe filenames and duplicate security-critical fields fail the parse;
 * missing/malformed SHA256 remains null so the install boundary rejects it.
 */
internal object DebianPackagesIndex {

    private class Stanza {
        var touched = false
        var name: String? = null
        var filename: String? = null
        var sha256: String? = null
        var preDepends: List<String> = emptyList()
        var depends: List<String> = emptyList()
        var nameSeen = false
        var filenameSeen = false
        var sha256Seen = false
    }

    fun parse(index: String): Map<String, DebianPackage> {
        val packages = LinkedHashMap<String, DebianPackage>()
        var stanza = Stanza()

        fun flush() {
            if (!stanza.touched) return
            val pkg = stanza.name
            val file = stanza.filename
            if (pkg.isNullOrBlank()) {
                throw IllegalArgumentException("Packages stanza has no valid Package field")
            }
            if (file == null) {
                throw IllegalArgumentException("Packages stanza $pkg has no Filename field")
            }
            val safeFile = PackageIntegrity.requireSafeFilename(file)
            val entry = DebianPackage(
                pkg,
                safeFile,
                stanza.sha256,
                stanza.preDepends,
                stanza.depends
            )
            if (!packages.containsKey(pkg)) packages[pkg] = entry
            stanza = Stanza()
        }

        for (line in index.lineSequence()) {
            when {
                line.isBlank() -> flush()
                line.startsWith("Package:") -> {
                    stanza.touched = true
                    if (stanza.nameSeen) {
                        throw IllegalArgumentException("Duplicate Package field in stanza")
                    }
                    stanza.nameSeen = true
                    stanza.name = line.substringAfter(':').trim()
                }
                line.startsWith("Filename:") -> {
                    stanza.touched = true
                    if (stanza.filenameSeen) {
                        throw IllegalArgumentException("Duplicate Filename field in stanza")
                    }
                    stanza.filenameSeen = true
                    // Validate the raw value, including any control characters.
                    stanza.filename = PackageIntegrity.requireSafeFilename(
                        line.substringAfter(':')
                    )
                }
                line.startsWith("SHA256:") -> {
                    stanza.touched = true
                    if (stanza.sha256Seen) {
                        throw IllegalArgumentException("Duplicate SHA256 field in stanza")
                    }
                    stanza.sha256Seen = true
                    stanza.sha256 = PackageIntegrity.normalizeSha256(
                        line.substringAfter(':')
                    )
                }
                line.startsWith("Pre-Depends:") -> {
                    stanza.touched = true
                    stanza.preDepends = parseDepList(line.substringAfter(':'))
                }
                line.startsWith("Depends:") -> {
                    stanza.touched = true
                    stanza.depends = parseDepList(line.substringAfter(':'))
                }
            }
        }
        flush()
        return packages
    }

    fun parseDepList(raw: String): List<String> {
        return raw.split(',')
            .mapNotNull { entry ->
                val clean = entry.substringBefore('|')
                    .substringBefore('(')
                    .substringBefore(':')
                    .trim()
                clean.ifEmpty { null }
            }
    }
}
