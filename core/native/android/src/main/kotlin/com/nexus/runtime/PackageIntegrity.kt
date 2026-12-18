package com.nexus.runtime

import java.io.File
import java.security.MessageDigest

/**
 * Integrity helpers for Termux `.deb` downloads.
 *
 * Every package installed with `dpkg -i` must match the `SHA256:` field of the
 * `Packages` index that was fetched over HTTPS. Verification is **fail closed**:
 * a missing, malformed or mismatching digest is treated exactly like a bad
 * signature — the file is never handed to dpkg.
 */
internal object PackageIntegrity {

    private val SHA256_HEX = Regex("^[0-9a-fA-F]{64}$")
    private const val BUFFER_SIZE = 64 * 1024

    /**
     * Canonical lowercase form of a SHA-256 digest, or `null` when the value is
     * absent, truncated or not pure hex.
     */
    fun normalizeSha256(raw: String?): String? {
        val value = raw?.trim().orEmpty()
        return if (SHA256_HEX.matches(value)) value.lowercase() else null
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
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    /**
     * Verifies [file] against the digest declared by the trusted index.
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
    /** Normalized digest from `SHA256:` — `null` when the index omitted it. */
    val sha256: String?,
    val preDepends: List<String> = emptyList(),
    val depends: List<String> = emptyList()
)

/**
 * Parser for the (gzip-decompressed) Termux `Packages` index.
 * First stanza wins, matching apt's own behaviour for duplicate names.
 */
internal object DebianPackagesIndex {

    fun parse(index: String): Map<String, DebianPackage> {
        val packages = LinkedHashMap<String, DebianPackage>()
        var name: String? = null
        var filename: String? = null
        var sha256: String? = null
        var preDepends: List<String> = emptyList()
        var depends: List<String> = emptyList()

        fun flush() {
            val pkg = name
            val file = filename
            if (!pkg.isNullOrEmpty() && !file.isNullOrEmpty() && !packages.containsKey(pkg)) {
                packages[pkg] = DebianPackage(pkg, file, sha256, preDepends, depends)
            }
            name = null
            filename = null
            sha256 = null
            preDepends = emptyList()
            depends = emptyList()
        }

        for (line in index.lineSequence()) {
            when {
                line.isBlank() -> flush()
                line.startsWith("Package: ") -> name = line.substringAfter("Package: ").trim()
                line.startsWith("Filename: ") -> filename = line.substringAfter("Filename: ").trim()
                line.startsWith("SHA256: ") ->
                    sha256 = PackageIntegrity.normalizeSha256(line.substringAfter("SHA256: "))
                line.startsWith("Pre-Depends: ") ->
                    preDepends = parseDepList(line.substringAfter("Pre-Depends: "))
                line.startsWith("Depends: ") ->
                    depends = parseDepList(line.substringAfter("Depends: "))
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
