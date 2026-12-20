package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Unit tests for the authenticated-index chain shared by the host
 * installers: signed-entry extraction from a verified InRelease, gpgv
 * status verdicts, byte helpers, and the guest-verification glue
 * (staged with a fake guest runner — no device, no network).
 */
class RepoIndexAuthTest {

    // Realistic InRelease excerpt: the four checksum sections all list the
    // same path with different digest lengths, exactly as aptly emits them.
    private val inRelease = """
        Suite: stable
        Components: main
        MD5Sum:
         4f76384d0d63a63dd91f9e0a29e04ad4       138 main/binary-aarch64/Packages
        SHA1:
         65753783d2b2705692482cb4babbfb51003948f4       138 main/binary-aarch64/Packages
        SHA256:
         d64591f1eecd3705a465ad50dc89de6a245aaa12e5604342d9854a2de1a51c77       138 main/binary-aarch64/Release
         abb9e0c34821dfb633efd65b07c33339672b41d98fd8bc4fe6182468838b5450    742762 main/binary-aarch64/Packages.gz
         0b25b985a31fbd4940cf362c3f49151560d8a7d466487ed8b3e0ad7d8db10379  1907879 main/binary-aarch64/Packages
        SHA512:
         65753783d2b2705692482cb4babbfb51003948f43d1f1a281e412279d6478d37c7523169299ae2c6d417697f04036439f283efbf0bcb260d3d2a18a1acbb72b4       138 main/binary-aarch64/Packages
        """.trimIndent()

    private val indexPath = "main/binary-aarch64/Packages.gz"

    @Test
    fun contractConstantsArePinned() {
        assertEquals("dists/stable/InRelease", RepoIndexAuth.INRELEASE_REL)
        assertEquals("main/binary-aarch64/Packages.gz", RepoIndexAuth.INDEX_PATH)
    }

    @Test
    fun extractsSignedEntryFromVerifiedInRelease() {
        val entry = RepoIndexAuth.signedIndexEntry(inRelease, indexPath)
        assertNotNull("expected a signed entry", entry)
        assertEquals("abb9e0c34821dfb633efd65b07c33339672b41d98fd8bc4fe6182468838b5450", entry!!.sha256)
        assertEquals(742762L, entry.size)
    }

    @Test
    fun shorterDigestSectionsNeverMatch() {
        // The same path appears in MD5/SHA1/SHA512 sections — none of those
        // may be mistaken for the SHA256 entry.
        val barePath = "main/binary-aarch64/Packages"
        val entry = RepoIndexAuth.signedIndexEntry(inRelease, barePath)
        // Only the SHA256 line for this path (0b25…, 1907879) may win.
        assertNotNull(entry)
        assertEquals("0b25b985a31fbd4940cf362c3f49151560d8a7d466487ed8b3e0ad7d8db10379", entry!!.sha256)
        assertEquals(1907879L, entry.size)
    }

    @Test
    fun absentOrAmbiguousEntryIsNull() {
        assertNull(RepoIndexAuth.signedIndexEntry(inRelease, "main/binary-riscv64/Packages.gz"))
        assertNull(RepoIndexAuth.signedIndexEntry(inRelease, "main/binary-aarch64/Release.gpg"))
        // Duplicate SHA256 entries for the same path are ambiguous.
        val dupes = inRelease.replace(
            " 742762 main/binary-aarch64/Packages.gz",
            " 742762 main/binary-aarch64/Packages.gz\n         abb9e0c34821dfb633efd65b07c33339672b41d98fd8bc4fe6182468838b5450    742762 main/binary-aarch64/Packages.gz"
        )
        assertNull(RepoIndexAuth.signedIndexEntry(dupes, indexPath))
        // Malformed size field.
        val badSize = "         abb9e0c34821dfb633efd65b07c33339672b41d98fd8bc4fe6182468838b5450  notanumber main/binary-aarch64/Packages.gz"
        assertNull(RepoIndexAuth.signedIndexEntry(badSize, indexPath))
    }

    @Test
    fun gpgvVerdictRequiresSuccessGoodSigAndPinnedFingerprint() {
        val good = "GOODSIG 1234ABCD Termux autobuilds <automated@termux.dev>\n" +
            "VALIDSIG ${TermuxSignerKey.FINGERPRINT} 2026-12-19 0 4 0 1 10 01 ${TermuxSignerKey.FINGERPRINT}"
        assertNull(RepoIndexAuth.gpgvVerdict(0, good))

        assertNotNull(RepoIndexAuth.gpgvVerdict(1, good))
        assertNotNull(RepoIndexAuth.gpgvVerdict(0, ""))                       // no status at all
        assertNotNull(RepoIndexAuth.gpgvVerdict(0, "VALIDSIG ${TermuxSignerKey.FINGERPRINT} x")) // no GOODSIG
        assertNotNull(
            RepoIndexAuth.gpgvVerdict(
                0,
                "GOODSIG 1234ABCD other\nVALIDSIG 0000000000000000000000000000000000000000 x"
            )
        )                                                                     // foreign fingerprint
    }

    @Test
    fun sha256HexMatchesKnownVectors() {
        assertEquals(
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            RepoIndexAuth.sha256Hex(ByteArray(0))
        )
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            RepoIndexAuth.sha256Hex("abc".toByteArray())
        )
    }

    @Test
    fun decompressGzipRoundTripsAndRejectsGarbage() {
        val text = "Package: python\nSHA256: abc\n\n"
        val gz = java.io.ByteArrayOutputStream().also { out ->
            java.util.zip.GZIPOutputStream(out).use { it.write(text.toByteArray()) }
        }.toByteArray()
        assertEquals(text, RepoIndexAuth.decompressGzip(gz))
        try {
            RepoIndexAuth.decompressGzip("not gzip data".toByteArray())
            throw AssertionError("garbage must not decompress")
        } catch (expected: Exception) {
            // expected — malformed data fails closed
        }
    }

    @Test
    fun verifyGlueStagesRunsAndCleansUp() {
        val work = File(System.getProperty("java.io.tmpdir"), "repo-auth-test-${System.nanoTime()}")
        work.mkdirs()
        val staging = File(work, "repo-InRelease")
        val bytes = inRelease.toByteArray(Charsets.UTF_8)

        var seenCommand: String? = null
        val verdict = RepoIndexAuth.verifyInReleaseWithGuest(
            { cmd, timeout ->
                seenCommand = cmd
                assertEquals(60L, timeout)
                RepoIndexAuth.RunnerResult(
                    0,
                    "GOODSIG 1234ABCD Termux\nVALIDSIG ${TermuxSignerKey.FINGERPRINT} 2026-12-19 0 4 0 1 10 01 ${TermuxSignerKey.FINGERPRINT}",
                    ""
                )
            },
            staging,
            bytes,
            StringBuilder()
        )
        assertNull(verdict)
        assertNotNull(seenCommand)
        // The command must reference the pinned keyring and the staged guest
        // path, and the staged file must be gone afterwards.
        assertTrue(seenCommand!!.contains("gpgv --keyring '${TermuxSignerKey.GUEST_KEYRING_PATH}'"))
        assertTrue(seenCommand!!.contains("--status-fd 1 '/tmp/repo-InRelease'"))
        assertTrue(seenCommand!!.contains("GNUPGHOME="))
        assertFalse("staged file must be removed", staging.exists())
        work.delete()
    }

    @Test
    fun verifyGluePropagatesRejectionAndStillCleansUp() {
        val work = File(System.getProperty("java.io.tmpdir"), "repo-auth-test-${System.nanoTime()}")
        work.mkdirs()
        val staging = File(work, "repo-InRelease2")

        val verdict = RepoIndexAuth.verifyInReleaseWithGuest(
            { _, _ -> RepoIndexAuth.RunnerResult(1, "", "gpgv: Signature failed") },
            staging,
            "anything".toByteArray(),
            StringBuilder()
        )
        assertNotNull(verdict)
        assertTrue("reason must mention gpgv: $verdict", verdict!!.contains("gpgv"))
        assertFalse(staging.exists())
        work.delete()
    }

    @Test
    fun verifyGlueRefusesEmptyMetadataWithoutRunningGuest() {
        val work = File(System.getProperty("java.io.tmpdir"), "repo-auth-test-${System.nanoTime()}")
        work.mkdirs()
        val staging = File(work, "repo-InRelease3")
        var ran = false
        val verdict = RepoIndexAuth.verifyInReleaseWithGuest(
            { _, _ -> ran = true; RepoIndexAuth.RunnerResult(0, "", "") },
            staging,
            ByteArray(0),
            StringBuilder()
        )
        assertNotNull(verdict)
        assertFalse("guest must not run for empty metadata", ran)
        work.delete()
    }
}
