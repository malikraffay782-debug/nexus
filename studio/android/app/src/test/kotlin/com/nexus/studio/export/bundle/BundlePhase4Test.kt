package com.nexus.studio.export.bundle

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Pure-JVM tests for Bundle Phase 4: onConflict policies (fail/skip/
 * overwrite/rename), dry-run inspection, and the additive BundleResult
 * fields (conflict, manifest) that the plugin surfaces in its result maps.
 * Phase 3 (BundlePhase3Test) locks the validation pipeline itself.
 */
class BundlePhase4Test {
    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("nexus_bundle_p4_").toFile()
    }

    @After
    fun tearDown() {
        tempDir.deleteRecursively()
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).toHexLower()

    private fun writeZip(target: File, entries: List<Pair<String, ByteArray?>>) {
        ZipOutputStream(FileOutputStream(target)).use { zos ->
            for ((name, bytes) in entries) {
                val entry = ZipEntry(name).apply { time = 0L }
                zos.putNextEntry(entry)
                if (bytes != null && !name.endsWith('/')) {
                    zos.write(bytes)
                }
                zos.closeEntry()
            }
        }
    }

    private fun canonicalManifest(
        projectId: String = "demo_app",
        entryPoint: String = "src/main.py",
        files: List<BundleFile>,
    ): ByteArray {
        val m = BundleManifest(
            formatVersion = 1,
            projectId = projectId,
            entryPoint = entryPoint,
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
            files = files,
        )
        return BundleManifestCodec.writeCanonicalBytes(m)
    }

    private fun leftoverStaging(root: File): List<String> =
        root.listFiles()?.map { it.name }?.filter { it.startsWith(".import-staging-") } ?: emptyList()

    /** Valid bundle.zip with [content] as src/main.py for [projectId]. */
    private fun validZip(name: String, projectId: String = "demo_app", content: ByteArray): File {
        val bytes = content
        val manifest = canonicalManifest(
            projectId = projectId,
            files = listOf(BundleFile("src/main.py", bytes.size.toLong(), sha256(bytes))),
        )
        val zipFile = File(tempDir, name)
        writeZip(zipFile, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "src/main.py" to bytes))
        return zipFile
    }

    private fun existingProject(root: File, id: String = "demo_app"): File {
        val dir = File(root, id).apply { mkdirs() }
        File(dir, "keep.txt").writeText("stay")
        return dir
    }

    // ---------- onConflict: fail (default) ----------

    @Test
    fun failIsDefaultAndExplicitPolicyIdentical() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        existingProject(projectsRoot)
        val zipFile = validZip("fail.zip", content = "new".toByteArray())

        val implicit = BundleImporter.importZip(zipFile, projectsRoot)
        val explicit = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.FAIL)
        assertEquals(listOf(BundleIssueCode.destinationExists), implicit.issues.map { it.code })
        assertEquals(listOf(BundleIssueCode.destinationExists), explicit.issues.map { it.code })
        assertNull(implicit.conflict)
        assertNull(explicit.conflict)
        assertEquals("stay", File(projectsRoot, "demo_app/keep.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    // ---------- onConflict: skip ----------

    @Test
    fun skipKeepsExistingAndReportsSkipped() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        existingProject(projectsRoot)
        val zipFile = validZip("skip.zip", content = "new".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.SKIP)

        assertTrue(res.ok)
        assertEquals("skipped", res.conflict)
        assertNull(res.outputPath)
        assertEquals("demo_app", res.manifest?.projectId)
        // Existing project untouched, nothing else created, no staging.
        assertEquals("stay", File(projectsRoot, "demo_app/keep.txt").readText())
        assertEquals(listOf("demo_app"), projectsRoot.listFiles()!!.map { it.name })
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    // ---------- onConflict: overwrite ----------

    @Test
    fun overwriteReplacesExistingOnlyAfterFullValidation() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val old = existingProject(projectsRoot)
        File(old, "src").mkdirs()
        File(old, "src/main.py").writeText("old content")
        val zipFile = validZip("overwrite.zip", content = "new content".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.OVERWRITE)

        assertTrue(res.ok)
        assertEquals("overwritten", res.conflict)
        assertEquals(File(projectsRoot, "demo_app").absolutePath, res.outputPath)
        // Whole old dir replaced: new content in, old files gone.
        assertEquals("new content", File(projectsRoot, "demo_app/src/main.py").readText())
        assertFalse(File(projectsRoot, "demo_app/keep.txt").exists())
        assertEquals("demo_app", res.manifest?.projectId)
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun overwriteInvalidZipLeavesExistingIntact() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        existingProject(projectsRoot)
        // Valid structure, wrong SHA: fails validation before publish.
        val badManifest = canonicalManifest(files = listOf(BundleFile("src/main.py", 3L, sha256("nope".toByteArray()))))
        val badZip = File(tempDir, "bad.zip")
        writeZip(badZip, listOf(BundleLimits.MANIFEST_FILE_NAME to badManifest, "src/main.py" to "yes".toByteArray()))

        val res = BundleImporter.importZip(badZip, projectsRoot, onConflict = BundleConflictPolicy.OVERWRITE)

        assertEquals(listOf(BundleIssueCode.sha256Mismatch), res.issues.map { it.code })
        assertNull(res.conflict)
        assertEquals("stay", File(projectsRoot, "demo_app/keep.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun overwriteInjectedIoFailureLeavesExistingIntact() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        existingProject(projectsRoot)
        val zipFile = validZip("io_fail.zip", content = "new".toByteArray())

        val res = BundleImporter.importZip(
            zipFile,
            projectsRoot,
            onConflict = BundleConflictPolicy.OVERWRITE,
            onWriteChunk = { _, _ -> throw java.io.IOException("Injected disk failure") },
        )

        assertEquals(listOf(BundleIssueCode.ioError), res.issues.map { it.code })
        assertNull(res.conflict)
        assertEquals("stay", File(projectsRoot, "demo_app/keep.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun overwriteRefusesSymlinkDestination() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }

        // Link pointing INSIDE the root: passes the pre-existing destination
        // escape guard, so the overwrite policy's own symlink guard is what
        // refuses — link and target both untouched.
        val target = File(projectsRoot, "real_project").apply { mkdirs() }
        File(target, "keep.txt").writeText("stay")
        Files.createSymbolicLink(File(projectsRoot, "demo_app").toPath(), target.toPath())
        val zipFile = validZip("sym.zip", content = "new".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.OVERWRITE)

        assertEquals(listOf(BundleIssueCode.destinationExists), res.issues.map { it.code })
        assertTrue(Files.isSymbolicLink(File(projectsRoot, "demo_app").toPath()))
        assertEquals("stay", File(target, "keep.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())

        // Link pointing OUTSIDE the root is refused even earlier by the
        // pre-existing destination-escape guard (canonicalFile resolves it).
        val outside = File(tempDir, "outside_target").apply { mkdirs() }
        File(outside, "secret.txt").writeText("secret")
        Files.createSymbolicLink(File(projectsRoot, "evil_app").toPath(), outside.toPath())
        val outsideZip = validZip("sym_out.zip", projectId = "evil_app", content = "new".toByteArray())

        val outsideRes = BundleImporter.importZip(outsideZip, projectsRoot, onConflict = BundleConflictPolicy.OVERWRITE)

        assertEquals(listOf(BundleIssueCode.invalidEntryPath), outsideRes.issues.map { it.code })
        assertTrue(Files.isSymbolicLink(File(projectsRoot, "evil_app").toPath()))
        assertEquals("secret", File(outside, "secret.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    // ---------- onConflict: rename ----------

    @Test
    fun renameImportsUnderFreshIdAndRewritesStagedManifest() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        existingProject(projectsRoot)
        val zipFile = validZip("rename.zip", content = "fresh".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.RENAME)

        assertTrue(res.ok)
        assertEquals("renamed", res.conflict)
        assertEquals(File(projectsRoot, "demo_app-1").absolutePath, res.outputPath)
        assertEquals("demo_app-1", res.manifest?.projectId)

        // Published manifest carries the new id (dir-name == manifest invariant).
        val publishedManifest = File(projectsRoot, "demo_app-1/bundle.manifest.json")
        assertTrue(publishedManifest.exists())
        val parsed = BundleManifestCodec.parseAndValidate(publishedManifest.readBytes())
        assertTrue(parsed.ok)
        assertEquals("demo_app-1", parsed.manifest?.projectId)

        // Content imported; original untouched.
        assertEquals("fresh", File(projectsRoot, "demo_app-1/src/main.py").readText())
        assertEquals("stay", File(projectsRoot, "demo_app/keep.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())

        // Chain: a second rename import lands on demo_app-2.
        val res2 = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.RENAME)
        assertTrue(res2.ok)
        assertEquals("renamed", res2.conflict)
        assertEquals(File(projectsRoot, "demo_app-2").absolutePath, res2.outputPath)
    }

    @Test
    fun renameTruncatesOverlongIdWithinProjectIdRules() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val longId = "a" + "b".repeat(63) // exactly 64 chars, valid
        assertTrue(BundlePathRules.isValidProjectId(longId))
        existingProject(projectsRoot, longId)
        val zipFile = validZip("long.zip", projectId = longId, content = "x".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.RENAME)

        assertTrue(res.ok)
        assertEquals("renamed", res.conflict)
        val newId = res.manifest?.projectId!!
        assertTrue("new id must stay valid: $newId", BundlePathRules.isValidProjectId(newId))
        assertTrue("new id must stay <= 64: $newId", newId.length <= 64)
        assertTrue(newId != longId)
        assertTrue(File(projectsRoot, newId).isDirectory)
        val parsed = BundleManifestCodec.parseAndValidate(File(projectsRoot, "$newId/bundle.manifest.json").readBytes())
        assertEquals(newId, parsed.manifest?.projectId)
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    // ---------- dryRun / inspect ----------

    @Test
    fun dryRunValidatesWithoutPublishing() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val zipFile = validZip("inspect.zip", content = "peek".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, dryRun = true)

        assertTrue(res.ok)
        assertNull(res.outputPath)
        assertNull(res.conflict)
        assertEquals("demo_app", res.manifest?.projectId)
        assertEquals(1, res.manifest?.files?.size)
        // Nothing published, nothing left behind.
        assertTrue(projectsRoot.listFiles()!!.isEmpty())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun dryRunReportsInvalidBundleLikeImport() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val badManifest = canonicalManifest(files = listOf(BundleFile("src/main.py", 3L, sha256("nope".toByteArray()))))
        val badZip = File(tempDir, "bad_inspect.zip")
        writeZip(badZip, listOf(BundleLimits.MANIFEST_FILE_NAME to badManifest, "src/main.py" to "yes".toByteArray()))

        val res = BundleImporter.importZip(badZip, projectsRoot, dryRun = true)

        assertEquals(listOf(BundleIssueCode.sha256Mismatch), res.issues.map { it.code })
        assertFalse(res.ok)
        assertTrue(projectsRoot.listFiles()!!.isEmpty())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun dryRunIgnoresDestinationConflict() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        existingProject(projectsRoot)
        val zipFile = validZip("inspect_conflict.zip", content = "peek".toByteArray())

        // Same bundle as an existing project: preview must still succeed.
        val res = BundleImporter.importZip(zipFile, projectsRoot, dryRun = true)

        assertTrue(res.ok)
        assertNull(res.conflict)
        assertEquals("demo_app", res.manifest?.projectId)
        assertEquals("stay", File(projectsRoot, "demo_app/keep.txt").readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    // ---------- additive result fields ----------

    @Test
    fun plainImportKeepsConflictNullAndAttachesManifest() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val zipFile = validZip("plain.zip", content = "plain".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot)

        assertTrue(res.ok)
        assertNull(res.conflict) // additive field stays null unless a policy acted
        assertEquals("demo_app", res.manifest?.projectId)
        assertEquals("src/main.py", res.manifest?.entryPoint)
        assertEquals(File(projectsRoot, "demo_app").absolutePath, res.outputPath)
    }

    @Test
    fun missingDestinationOnSkipPathStillReportsSkippedOnlyWhenPresent() {
        // SKIP with a free destination behaves like a normal import (no
        // conflict field): the policy only acts when something exists.
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val zipFile = validZip("free_skip.zip", content = "free".toByteArray())

        val res = BundleImporter.importZip(zipFile, projectsRoot, onConflict = BundleConflictPolicy.SKIP)

        assertTrue(res.ok)
        assertNull(res.conflict)
        assertEquals(File(projectsRoot, "demo_app").absolutePath, res.outputPath)
        assertEquals("free", File(projectsRoot, "demo_app/src/main.py").readText())
    }
}
