package com.nexus.runtime

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Locks the first-launch extraction safety rules (pure JVM, no Android):
 * zip-slip containment, SYMLINKS.txt destination/target validation, and
 * fail-closed behavior on malformed manifests — the invariants BootstrapManager
 * relies on before any Os.symlink ever runs.
 */
class BootstrapExtractionTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Before
    fun disableAndroidLogging() {
        // RuntimeLogger only touches android.util.Log when enabled; plain JUnit
        // has no Log implementation (stubs throw), so tests switch it off.
        RuntimeLogger.enabled = false
    }

    @After
    fun reenableLogging() {
        RuntimeLogger.enabled = true
    }

    private fun zipOf(vararg entries: Pair<String, ByteArray?>): ByteArray {
        val baos = ByteArrayOutputStream()
        ZipOutputStream(baos).use { zos ->
            for ((name, data) in entries) {
                zos.putNextEntry(ZipEntry(name))
                if (data != null) zos.write(data)
                zos.closeEntry()
            }
        }
        return baos.toByteArray()
    }

    private fun extract(
        bytes: ByteArray,
        targetDir: File,
        onProgress: ((Int, String) -> Unit)? = null
    ) = BootstrapExtraction.extract(ByteArrayInputStream(bytes), targetDir, onProgress)

    @Test
    fun zipSlipEntryIsBlockedAndNothingIsWrittenOutside() {
        val target = tmp.newFolder("prefix")
        val bytes = zipOf("../evil.txt" to "pwned".toByteArray())
        try {
            extract(bytes, target)
            fail("SecurityException expected for zip-slip entry")
        } catch (e: SecurityException) {
            assertTrue(e.message!!.contains("Zip Slip"))
        }
        assertFalse(File(tmp.root, "evil.txt").exists())
        assertFalse(File(target, "evil.txt").exists())
    }

    @Test
    fun zipSlipDirectoryEntryIsBlockedToo() {
        val target = tmp.newFolder("prefix")
        try {
            extract(zipOf("../sneaky/" to null), target)
            fail("SecurityException expected for zip-slip directory entry")
        } catch (e: SecurityException) {
            assertTrue(e.message!!.contains("Zip Slip"))
        }
        assertFalse(File(tmp.root, "sneaky").exists())
    }

    @Test
    fun validEntriesExtractWithContentAndProgressIsReported() {
        val target = tmp.newFolder("prefix")
        val entries = mutableListOf<Pair<String, ByteArray?>>(
            "bin/" to null,
            "bin/sh" to "#!/bin/sh\n".toByteArray(),
            "etc/passwd" to "root:x\n".toByteArray(),
        )
        for (i in 1..23) entries.add("share/f$i.txt" to "x".toByteArray())

        val progress = mutableListOf<String>()
        val specs = extract(zipOf(*entries.toTypedArray()), target) { _, msg -> progress.add(msg) }

        assertTrue(specs.isEmpty())
        assertEquals("#!/bin/sh\n", File(target, "bin/sh").readText())
        assertEquals("root:x\n", File(target, "etc/passwd").readText())
        assertTrue(File(target, "bin").isDirectory)
        assertTrue("expected Extracting progress at 25 files", progress.any { it.contains("Extracting") })
    }

    @Test
    fun symlinkDestinationEscapeIsSkipped() {
        val target = tmp.newFolder("prefix")
        val bytes = zipOf("SYMLINKS.txt" to "bin/sh←../../outside\n".toByteArray())
        val specs = extract(bytes, target)
        assertTrue("escaping destination must not produce a spec", specs.isEmpty())
    }

    @Test
    fun symlinkRelativeTargetEscapeIsSkipped() {
        val target = tmp.newFolder("prefix")
        // Resolves against prefix/bin -> four levels up -> outside the prefix.
        val bytes = zipOf("SYMLINKS.txt" to "../../../../system/bin/sh←bin/escape\n".toByteArray())
        assertTrue(extract(bytes, target).isEmpty())
    }

    @Test
    fun symlinkAbsoluteTargetIsRejected() {
        val target = tmp.newFolder("prefix")
        val bytes = zipOf("SYMLINKS.txt" to "/system/bin/sh←bin/abs\n".toByteArray())
        assertTrue(extract(bytes, target).isEmpty())
    }

    @Test
    fun validSymlinkSpecIsReturnedAndManifestIsNotExtractedAsAFile() {
        val target = tmp.newFolder("prefix")
        val bytes = zipOf(
            "bin/real" to "x".toByteArray(),
            "SYMLINKS.txt" to "bin/busybox←bin/busybox\n".toByteArray(),
        )
        val specs = extract(bytes, target)
        assertEquals(1, specs.size)
        val (rawTarget, linkAbs, parent) = specs[0]
        assertEquals("bin/busybox", rawTarget)
        assertEquals(File(target, "bin/busybox").canonicalFile.absolutePath, linkAbs)
        assertEquals(File(target, "bin").canonicalFile, parent)
        assertFalse("SYMLINKS.txt must not be extracted", File(target, "SYMLINKS.txt").exists())
        assertTrue(File(target, "bin/real").isFile)
    }

    @Test
    fun nestedSymlinksTxtIsParsedNotExtracted() {
        val target = tmp.newFolder("prefix")
        val bytes = zipOf("sub/SYMLINKS.txt" to "bin/sh←bin/sh2\n".toByteArray())
        val specs = extract(bytes, target)
        assertEquals(1, specs.size)
        assertFalse(File(target, "sub/SYMLINKS.txt").exists())
    }

    @Test
    fun blankAndMalformedManifestLinesProduceNoSpecs() {
        val target = tmp.newFolder("prefix")
        val bytes = zipOf(
            "SYMLINKS.txt" to "\nnot-a-pair\n  ←  \nbin/sh←\n".toByteArray()
        )
        // Empty line / no separator -> malformed (skipped); blank target or
        // blank destination -> rejected by validation. Nothing may escape.
        assertTrue(extract(bytes, target).isEmpty())
    }

    @Test
    fun isResolvedTargetSafeBlocksEscapesAndAcceptsInteriorTargets() {
        val prefix = tmp.newFolder("prefix")
        val bin = File(prefix, "bin").apply { mkdirs() }

        // Relative interior target resolves inside the prefix.
        assertTrue(BootstrapExtraction.isResolvedTargetSafe("busybox", bin, prefix))
        // Relative escape climbs out of the prefix.
        assertFalse(BootstrapExtraction.isResolvedTargetSafe("../../../../system/bin/sh", bin, prefix))
        // Absolute host path is never inside the prefix.
        assertFalse(BootstrapExtraction.isResolvedTargetSafe("/system/bin/sh", bin, prefix))
        // Blank target is invalid.
        assertFalse(BootstrapExtraction.isResolvedTargetSafe("   ", bin, prefix))
        // Interior absolute path (inside this temp prefix) is allowed by the rule.
        assertTrue(BootstrapExtraction.isResolvedTargetSafe(File(prefix, "bin/sh").absolutePath, bin, prefix))
    }
}
