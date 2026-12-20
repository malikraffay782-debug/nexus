package com.nexus.runtime

import java.io.ByteArrayInputStream
import java.io.File
import java.security.MessageDigest
import java.util.zip.GZIPInputStream

/**
 * Trust failure while authenticating repository metadata. Unlike a network
 * error, this must abort the whole install — never fall through to the next
 * mirror, because "another mirror said something different" is exactly the
 * situation authentication exists to catch.
 */
internal class RepoTrustException(message: String) : Exception(message)

/**
 * Authenticates the Termux `Packages` index against the signed `InRelease`
 * using the pinned guest signer key — the Kotlin-side port of
 * `scripts/fetch-packages.sh` (reference spec), with verification executed
 * by the guest's `gpgv` (ships in the SHA-256-pinned bootstrap; the Android
 * host has no OpenPGP tool and adding a library would be a new dependency).
 *
 * Trust chain, fail-closed at every step:
 *   1. fetch `InRelease` over HTTPS (SecureHttp),
 *   2. verify it in the guest with `gpgv --keyring <pinned>` and require
 *      GOODSIG + VALIDSIG of exactly [TermuxSignerKey.FINGERPRINT],
 *   3. extract the SHA256/size entry for the index path from the
 *      *verified* text (absent/ambiguous entry = trust failure),
 *   4. fetch the index over HTTPS and require its size and SHA-256 to
 *      equal the signed values before a single stanza is parsed.
 *
 * Everything here is Android-free (the guest runner is a plain function
 * type) so the logic is unit-testable on the JVM without a device.
 */
internal object RepoIndexAuth {

    const val INRELEASE_REL = "dists/stable/InRelease"
    const val INDEX_PATH = "main/binary-aarch64/Packages.gz"

    /** Result of one guest command — mirrors ProotExecutor.CommandResult. */
    data class RunnerResult(
        val exitCode: Int,
        val stdout: String,
        val stderr: String,
        val timedOut: Boolean = false
    )

    data class SignedEntry(val sha256: String, val size: Long)

    /**
     * Extract the unique SHA256-section entry for [indexPath] from a
     * **verified** InRelease. Only 64-hex digests match, which excludes the
     * SHA1(40)/MD5(32)/SHA512(128) sections of the same document. Absent,
     * duplicated, or malformed entries return null — the caller treats that
     * as a trust failure, not as permission to fetch unauthenticated.
     */
    fun signedIndexEntry(inRelease: String, indexPath: String): SignedEntry? {
        val lineRegex =
            Regex("""^\s+([0-9a-f]{64})\s+(\d+)\s+${Regex.escape(indexPath)}\s*$""")
        val matches = inRelease.lineSequence()
            .mapNotNull { lineRegex.matchEntire(it) }
            .toList()
        if (matches.size != 1) return null
        val groups = matches[0].groupValues
        val size = groups[2].toLongOrNull() ?: return null
        return SignedEntry(groups[1], size)
    }

    /**
     * Map a guest gpgv run to a trust verdict: null = trusted, otherwise
     * the reason to abort. Requires exit 0, GOODSIG, and VALIDSIG of the
     * pinned fingerprint — with a single-key keyring, GOODSIG implies the
     * pinned key, and the explicit VALIDSIG check keeps it that way even
     * if the ring's provenance ever regresses.
     */
    fun gpgvVerdict(exitCode: Int, statusOutput: String): String? {
        if (exitCode != 0) return "gpgv rejected InRelease (exit $exitCode)"
        if (!statusOutput.contains("GOODSIG")) {
            return "gpgv reported no GOODSIG for InRelease"
        }
        if (!statusOutput.contains("VALIDSIG ${TermuxSignerKey.FINGERPRINT}")) {
            return "InRelease not signed by pinned key ${TermuxSignerKey.FINGERPRINT}"
        }
        return null
    }

    /** Canonical lowercase SHA-256 of raw bytes. */
    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }

    /** Decompress a gzip blob to UTF-8 text; malformed data throws. */
    fun decompressGzip(bytes: ByteArray): String =
        GZIPInputStream(ByteArrayInputStream(bytes)).bufferedReader().use { it.readText() }

    /**
     * Stage [inReleaseBytes] on the host at [stagingHostFile] (inside
     * runtimeRoot/tmp, which proot bind-mounts to guest /tmp), run guest
     * gpgv against the pinned keyring, and return null only when the
     * status lines prove the pinned key signed it. The staged file is
     * always removed afterwards.
     *
     * The guest command mirrors scripts/verify-repo-signature.sh: a
     * throwaway GNUPGHOME so no ambient key material can be consulted,
     * an explicit --keyring (gpgv only falls back to default keyrings
     * when --keyring is omitted), and --status-fd 1 so the status lines
     * come back on stdout for [gpgvVerdict].
     */
    fun verifyInReleaseWithGuest(
        run: (command: String, timeoutSec: Long) -> RunnerResult,
        stagingHostFile: File,
        inReleaseBytes: ByteArray,
        log: StringBuilder
    ): String? {
        if (inReleaseBytes.isEmpty()) return "empty InRelease — refusing unsigned metadata"
        val guestPath = "/tmp/${stagingHostFile.name}"
        val keyring = TermuxSignerKey.GUEST_KEYRING_PATH
        try {
            stagingHostFile.parentFile?.mkdirs()
            stagingHostFile.writeBytes(inReleaseBytes)
            // Shell variables that do not exist on the Kotlin side (hdir,
            // status, rc) must be written as ${'$'} so the raw string does
            // not try to interpolate them; keyring/guestPath/PREFIX are
            // Kotlin vals whose values are embedded directly.
            val command = """
                export PATH="${'$'}PREFIX/bin:/bin:/usr/bin:${'$'}PATH"
                if [ ! -s '$keyring' ]; then
                  echo "pinned keyring missing: $keyring" >&2
                  exit 90
                fi
                hdir="$(mktemp -d)" || exit 91
                set +e
                status="$(GNUPGHOME="${'$'}hdir" gpgv --keyring '$keyring' --status-fd 1 '$guestPath' 2>"${'$'}hdir/err")"
                rc=$?
                cat "${'$'}hdir/err" >&2 || true
                rm -rf -- "${'$'}hdir"
                printf '%s' "${'$'}status"
                exit ${'$'}rc
            """.trimIndent()
            val result = run(command, 60L)
            if (result.timedOut) return "gpgv verification timed out"
            val verdict = gpgvVerdict(result.exitCode, result.stdout)
            if (verdict != null) log.appendLine("InRelease verify: $verdict")
            return verdict
        } finally {
            stagingHostFile.delete()
        }
    }
}
