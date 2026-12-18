package com.nexus.runtime

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Fail-closed SHA-256 handling for downloaded Termux debs: the digest is parsed
 * from the `Packages` index, compared in constant shape (64 hex chars) and any
 * missing/malformed/mismatching value must reject the package.
 */
class PackageIntegrityTest {

    private companion object {
        /** sha256("nexus") */
        const val NEXUS_SHA = "f5cfcb570b7edac2ed16e1a025d50155d6148de7397f4068790cdfc142300070"
        /** sha256("tampered") */
        const val TAMPERED_SHA = "d121be3103007b41edf96f8262925f8c7d61894afe9a041843b631f69445bc57"
    }

    private fun tempDeb(content: String = "nexus", suffix: String = ".deb"): File =
        File.createTempFile("nexus-integrity", suffix).apply {
            writeText(content)
            deleteOnExit()
        }

    private fun rejection(file: File, declaredSha256: String?): String =
        PackageIntegrity.verify(file, declaredSha256)
            ?: throw AssertionError("expected rejection, got acceptance for ${file.name}")

    // --- digest parsing -----------------------------------------------------

    @Test
    fun normalizeAcceptsLowercaseHex() {
        assertEquals(NEXUS_SHA, PackageIntegrity.normalizeSha256(NEXUS_SHA))
    }

    @Test
    fun normalizeLowercasesUppercaseHex() {
        assertEquals(NEXUS_SHA, PackageIntegrity.normalizeSha256(NEXUS_SHA.uppercase()))
    }

    @Test
    fun normalizeTrimsSurroundingWhitespace() {
        assertEquals(NEXUS_SHA, PackageIntegrity.normalizeSha256("  $NEXUS_SHA\t"))
    }

    @Test
    fun normalizeRejectsMissingOrMalformed() {
        assertNull(PackageIntegrity.normalizeSha256(null))
        assertNull(PackageIntegrity.normalizeSha256(""))
        assertNull(PackageIntegrity.normalizeSha256("   "))
        assertNull(PackageIntegrity.normalizeSha256(NEXUS_SHA.dropLast(1)))
        assertNull(PackageIntegrity.normalizeSha256(NEXUS_SHA + "0"))
        assertNull(PackageIntegrity.normalizeSha256(NEXUS_SHA.dropLast(1) + "z"))
        assertNull(PackageIntegrity.normalizeSha256("sha256:$NEXUS_SHA"))
    }

    // --- digest matching ----------------------------------------------------

    @Test
    fun sha256HexMatchesKnownVector() {
        assertEquals(NEXUS_SHA, PackageIntegrity.sha256Hex(tempDeb()))
    }

    @Test
    fun verifyAcceptsMatchingHash() {
        val deb = tempDeb()
        assertNull(PackageIntegrity.verify(deb, NEXUS_SHA))
        assertNull(PackageIntegrity.verify(deb, NEXUS_SHA.uppercase()))
    }

    @Test
    fun verifyRejectsMismatch() {
        val problem = rejection(tempDeb(), TAMPERED_SHA)
        assertTrue(problem, problem.contains("SHA-256 mismatch"))
        assertTrue(problem, problem.contains("expected $TAMPERED_SHA"))
        assertTrue(problem, problem.contains("got $NEXUS_SHA"))
    }

    @Test
    fun verifyRejectsSameLengthTamperedFile() {
        // Same byte count as "nexus", different content: size checks are not enough.
        rejection(tempDeb("nexux"), NEXUS_SHA)
    }

    @Test
    fun verifyRejectsMissingDeclaredHash() {
        val deb = tempDeb()
        assertTrue(rejection(deb, null).contains("no valid SHA-256"))
        assertTrue(rejection(deb, "").contains("no valid SHA-256"))
        assertTrue(rejection(deb, "deadbeef").contains("no valid SHA-256"))
    }

    @Test
    fun verifyRejectsMissingFile() {
        val missing = File(tempDeb().parentFile, "nexus-integrity-missing.deb")
        assertFalse(missing.exists())
        assertTrue(rejection(missing, NEXUS_SHA).contains("file is missing"))
    }

    // --- Packages index parsing --------------------------------------------

    private fun sampleIndex(vararg stanzas: String): String = stanzas.joinToString("\n\n") + "\n"

    private val pythonStanza = listOf(
        "Package: python",
        "Version: 3.12.7",
        "Pre-Depends: libcrypt",
        "Depends: libandroid-support, libffi (>= 3.0), zlib | zlib1g",
        "Filename: pool/main/p/python/python_3.12.7_aarch64.deb",
        "Size: 1234",
        "SHA256: $NEXUS_SHA"
    ).joinToString("\n")

    @Test
    fun parsesFilenameAndSha256() {
        val pkg = DebianPackagesIndex.parse(sampleIndex(pythonStanza))["python"]
        assertNotNull(pkg)
        assertEquals("pool/main/p/python/python_3.12.7_aarch64.deb", pkg!!.filename)
        assertEquals(NEXUS_SHA, pkg.sha256)
    }

    @Test
    fun parsesUppercaseSha256IntoLowercase() {
        val stanza = pythonStanza.replace(NEXUS_SHA, NEXUS_SHA.uppercase())
        assertEquals(NEXUS_SHA, DebianPackagesIndex.parse(sampleIndex(stanza))["python"]?.sha256)
    }

    @Test
    fun parsesDependencyLists() {
        val pkg = DebianPackagesIndex.parse(sampleIndex(pythonStanza))["python"]!!
        assertEquals(listOf("libcrypt"), pkg.preDepends)
        assertEquals(listOf("libandroid-support", "libffi", "zlib"), pkg.depends)
    }

    @Test
    fun malformedSha256FieldIsTreatedAsMissing() {
        val stanza = pythonStanza.replace("SHA256: $NEXUS_SHA", "SHA256: not-a-real-hash")
        assertNull(DebianPackagesIndex.parse(sampleIndex(stanza))["python"]?.sha256)
    }

    @Test
    fun stanzaWithoutSha256HasNullDigest() {
        val stanza = pythonStanza.lines().filterNot { it.startsWith("SHA256:") }.joinToString("\n")
        assertNull(DebianPackagesIndex.parse(sampleIndex(stanza))["python"]?.sha256)
    }

    @Test
    fun firstStanzaWinsForDuplicateNames() {
        val duplicate = pythonStanza.replace(
            "pool/main/p/python/python_3.12.7_aarch64.deb",
            "pool/main/p/python/python_3.99_aarch64.deb"
        )
        val index = DebianPackagesIndex.parse(sampleIndex(pythonStanza, duplicate))
        assertTrue("duplicate stanza should collapse", index.size == 1)
        assertEquals("pool/main/p/python/python_3.12.7_aarch64.deb", index["python"]?.filename)
    }

    @Test
    fun emptyIndexYieldsNoPackages() {
        assertTrue(DebianPackagesIndex.parse("").isEmpty())
        assertTrue(DebianPackagesIndex.parse("\n\n").isEmpty())
    }

    @Test
    fun indexWithoutDigestFailsClosedAtVerifyTime() {
        // A package whose index entry has no SHA256 can never be installed.
        val stanza = pythonStanza.lines().filterNot { it.startsWith("SHA256:") }.joinToString("\n")
        val pkg = DebianPackagesIndex.parse(sampleIndex(stanza))["python"]!!
        val problem = rejection(tempDeb(), pkg.sha256)
        assertTrue(problem, problem.contains("no valid SHA-256"))
    }

    private fun expectParseRejection(index: String) {
        try {
            DebianPackagesIndex.parse(index)
        } catch (_: IllegalArgumentException) {
            return
        }
        throw AssertionError("Expected unsafe Packages index to be rejected")
    }

    private fun withFilename(filename: String): String =
        pythonStanza.replace(
            "Filename: pool/main/p/python/python_3.12.7_aarch64.deb",
            "Filename: $filename"
        )

    @Test
    fun rejectsParentTraversalFilenames() {
        listOf(
            "../outside.deb",
            "pool/main/../../outside.deb",
            "pool/main/python..deb"
        ).forEach { filename ->
            expectParseRejection(sampleIndex(withFilename(filename)))
        }
    }

    @Test
    fun rejectsAbsoluteAndUriFilenames() {
        listOf(
            "/tmp/outside.deb",
            "C:/outside.deb",
            "file:///tmp/outside.deb"
        ).forEach { filename ->
            expectParseRejection(sampleIndex(withFilename(filename)))
        }
    }

    @Test
    fun rejectsBackslashAndControlCharacterFilenames() {
        listOf(
            "pool\\main\\python.deb",
            "pool/main/\u0000python.deb",
            "pool/main/\tpython.deb"
        ).forEach { filename ->
            expectParseRejection(sampleIndex(withFilename(filename)))
        }
    }

    @Test
    fun rejectsShellMetacharacterFilenames() {
        expectParseRejection(sampleIndex(withFilename("pool/main/python;touch_pwned.deb")))
        expectParseRejection(sampleIndex(withFilename("pool/main/python*.deb")))
    }

    @Test
    fun parsesUppercaseAndLowercaseShaWithExtraWhitespace() {
        val upper = pythonStanza.replace(
            "SHA256: $NEXUS_SHA",
            "SHA256: \t${NEXUS_SHA.uppercase()} \t"
        )
        val lower = pythonStanza.replace(
            "SHA256: $NEXUS_SHA",
            "SHA256:   $NEXUS_SHA\t "
        )
        assertEquals(
            NEXUS_SHA,
            DebianPackagesIndex.parse(sampleIndex(upper))["python"]?.sha256
        )
        assertEquals(
            NEXUS_SHA,
            DebianPackagesIndex.parse(sampleIndex(lower))["python"]?.sha256
        )
    }

    @Test
    fun parsesMultipleIndependentStanzas() {
        val zlibStanza = listOf(
            "Package: zlib",
            "Filename: pool/main/z/zlib/zlib_1.3_aarch64.deb",
            "SHA256: $NEXUS_SHA"
        ).joinToString("\n")
        val parsed = DebianPackagesIndex.parse(sampleIndex(pythonStanza, zlibStanza))
        assertEquals(2, parsed.size)
        assertEquals("python", parsed["python"]?.name)
        assertEquals("zlib", parsed["zlib"]?.name)
    }

    @Test
    fun duplicateSha256FieldIsRejected() {
        val duplicate = pythonStanza + "\nSHA256: ${NEXUS_SHA.uppercase()}"
        expectParseRejection(sampleIndex(duplicate))
    }

    @Test
    fun malformedSha256AlsoFailsClosedAtVerifyTime() {
        val malformed = pythonStanza.replace(
            "SHA256: $NEXUS_SHA",
            "SHA256: not-a-real-hash"
        )
        val pkg = DebianPackagesIndex.parse(sampleIndex(malformed))["python"]!!
        assertTrue(rejection(tempDeb(), pkg.sha256).contains("no valid SHA-256"))
    }
}
