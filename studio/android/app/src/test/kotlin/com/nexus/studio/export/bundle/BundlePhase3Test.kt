package com.nexus.studio.export.bundle

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class BundlePhase3Test {
    private lateinit var tempDir: File

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("nexus_bundle_p3_").toFile()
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

    @Test
    fun canonicalManifestGoldenMatchesLiteral() {
        val manifest = BundleManifest(
            formatVersion = 1,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(language = "python", packages = listOf("numpy")),
            files = listOf(
                BundleFile("src/z.py", 1, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
                BundleFile("src/main.py", 0, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ),
        )
        val expected = "{\"formatVersion\":1,\"projectId\":\"demo_app\",\"entryPoint\":\"src/main.py\",\"runtimeRequirements\":{\"language\":\"python\",\"packages\":[\"numpy\"]},\"files\":[{\"path\":\"src/main.py\",\"size\":0,\"sha256\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"},{\"path\":\"src/z.py\",\"size\":1,\"sha256\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"}]}"
        assertEquals(expected, BundleManifestCodec.writeCanonical(manifest))
    }

    @Test
    fun strictJsonRejectsDuplicateKeysFloatAndTrailingGarbage() {
        val dup = """{"formatVersion":1,"formatVersion":1}""".toByteArray(StandardCharsets.UTF_8)
        assertFalse(BundleManifestCodec.parseAndValidate(dup).ok)

        val flt = """{"formatVersion":1.0,"projectId":"a","entryPoint":"src/main.py","runtimeRequirements":{"language":"python"},"files":[]}""".toByteArray(StandardCharsets.UTF_8)
        assertFalse(BundleManifestCodec.parseAndValidate(flt).ok)

        val trailing = """{"formatVersion":1,"projectId":"a","entryPoint":"src/main.py","runtimeRequirements":{"language":"python"},"files":[]} x""".toByteArray(StandardCharsets.UTF_8)
        assertFalse(BundleManifestCodec.parseAndValidate(trailing).ok)
    }

    @Test
    fun roundTripExportAndImport() {
        val projectDir = File(tempDir, "proj").apply { mkdirs() }
        val srcDir = File(projectDir, "src").apply { mkdirs() }
        val content = "print('hello')\n".toByteArray(StandardCharsets.UTF_8)
        File(srcDir, "main.py").writeBytes(content)

        val zipFile = File(tempDir, "bundle.zip")
        val exportRes = BundleExporter.exportBundle(
            projectDir = projectDir,
            outputZip = zipFile,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
        )
        assertTrue(exportRes.ok)
        assertTrue(zipFile.exists())
        assertFalse(File(tempDir, "bundle.zip.part").exists())

        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val importRes = BundleImporter.importZip(zipFile, projectsRoot)
        assertTrue(importRes.ok)
        val importedFile = File(projectsRoot, "demo_app/src/main.py")
        assertTrue(importedFile.exists())
        assertEquals(sha256(content), sha256(importedFile.readBytes()))
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun rejectsManifestMissingNotFirstAndOversized() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val content = "x".toByteArray(StandardCharsets.UTF_8)
        val manifest = canonicalManifest(files = listOf(BundleFile("src/main.py", 1, sha256(content))))

        val emptyZip = File(tempDir, "empty.zip")
        writeZip(emptyZip, emptyList())
        assertEquals(listOf(BundleIssueCode.manifestMissing), BundleImporter.importZip(emptyZip, projectsRoot).issues.map { it.code })

        val wrongOrderZip = File(tempDir, "wrong_order.zip")
        writeZip(wrongOrderZip, listOf("src/main.py" to content, BundleLimits.MANIFEST_FILE_NAME to manifest))
        assertEquals(listOf(BundleIssueCode.manifestMissing), BundleImporter.importZip(wrongOrderZip, projectsRoot).issues.map { it.code })

        val bigZip = File(tempDir, "big_manifest.zip")
        writeZip(bigZip, listOf(BundleLimits.MANIFEST_FILE_NAME to ByteArray(2048)))
        val bigRes = BundleImporter.importZip(bigZip, projectsRoot, limits = BundleLimits(maxManifestBytes = 1024))
        assertEquals(listOf(BundleIssueCode.manifestInvalid), bigRes.issues.map { it.code })
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun rejectsMissingExtraDuplicateCaseVariantTraversalAndConflict() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val content = "x".toByteArray(StandardCharsets.UTF_8)
        val hash = sha256(content)
        val manifest = canonicalManifest(files = listOf(BundleFile("src/main.py", 1, hash)))

        val missingZip = File(tempDir, "missing.zip")
        writeZip(missingZip, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest))
        assertEquals(listOf(BundleIssueCode.missingFile), BundleImporter.importZip(missingZip, projectsRoot).issues.map { it.code })

        val extraZip = File(tempDir, "extra.zip")
        writeZip(extraZip, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "src/main.py" to content, "src/extra.py" to content))
        assertEquals(listOf(BundleIssueCode.extraFile), BundleImporter.importZip(extraZip, projectsRoot).issues.map { it.code })

        val dupZip = File(tempDir, "dup.zip")
        writeZip(dupZip, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "src/main.py" to content, "src/MAIN.py" to content))
        assertEquals(listOf(BundleIssueCode.duplicateEntry), BundleImporter.importZip(dupZip, projectsRoot).issues.map { it.code })

        val travZip = File(tempDir, "trav.zip")
        writeZip(travZip, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "../evil.py" to content))
        assertEquals(listOf(BundleIssueCode.invalidEntryPath), BundleImporter.importZip(travZip, projectsRoot).issues.map { it.code })

        val absZip = File(tempDir, "abs.zip")
        writeZip(absZip, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "/etc/passwd" to content))
        assertEquals(listOf(BundleIssueCode.invalidEntryPath), BundleImporter.importZip(absZip, projectsRoot).issues.map { it.code })

        val conflictZip = File(tempDir, "conflict.zip")
        writeZip(conflictZip, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "src/main.py" to content, "src/main.py/sub" to content))
        assertEquals(listOf(BundleIssueCode.invalidEntryPath), BundleImporter.importZip(conflictZip, projectsRoot).issues.map { it.code })
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun rejectsSha256MismatchSizeMismatchAndByteCap() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val actual = "0123456789".toByteArray(StandardCharsets.UTF_8)

        val badHashManifest = canonicalManifest(files = listOf(BundleFile("src/main.py", actual.size.toLong(), sha256("wrong".toByteArray()))))
        val badHashZip = File(tempDir, "bad_hash.zip")
        writeZip(badHashZip, listOf(BundleLimits.MANIFEST_FILE_NAME to badHashManifest, "src/main.py" to actual))
        assertEquals(listOf(BundleIssueCode.sha256Mismatch), BundleImporter.importZip(badHashZip, projectsRoot).issues.map { it.code })

        val badSizeManifest = canonicalManifest(files = listOf(BundleFile("src/main.py", 5L, sha256("01234".toByteArray()))))
        val badSizeZip = File(tempDir, "bad_size.zip")
        writeZip(badSizeZip, listOf(BundleLimits.MANIFEST_FILE_NAME to badSizeManifest, "src/main.py" to actual))
        assertEquals(listOf(BundleIssueCode.sizeMismatch), BundleImporter.importZip(badSizeZip, projectsRoot).issues.map { it.code })

        val okManifest = canonicalManifest(files = listOf(BundleFile("src/main.py", 10L, sha256(actual))))
        val capZip = File(tempDir, "cap.zip")
        writeZip(capZip, listOf(BundleLimits.MANIFEST_FILE_NAME to okManifest, "src/main.py" to actual))
        assertTrue(BundleImporter.importZip(capZip, projectsRoot, limits = BundleLimits(maxBytes = 10L)).ok)
        assertFalse(BundleImporter.importZip(capZip, projectsRoot, limits = BundleLimits(maxBytes = 9L)).ok)
        assertTrue(leftoverStaging(projectsRoot).isEmpty())
    }

    @Test
    fun destinationExistsAndInjectedIoFailureLeaveNoStaging() {
        val projectsRoot = File(tempDir, "projects").apply { mkdirs() }
        val existing = File(projectsRoot, "demo_app").apply { mkdirs() }
        val sentinel = File(existing, "keep.txt").apply { writeText("stay") }

        val content = "hello".toByteArray(StandardCharsets.UTF_8)
        val manifest = canonicalManifest(files = listOf(BundleFile("src/main.py", content.size.toLong(), sha256(content))))
        val zipFile = File(tempDir, "valid.zip")
        writeZip(zipFile, listOf(BundleLimits.MANIFEST_FILE_NAME to manifest, "src/main.py" to content))

        val existsRes = BundleImporter.importZip(zipFile, projectsRoot)
        assertEquals(listOf(BundleIssueCode.destinationExists), existsRes.issues.map { it.code })
        assertEquals("stay", sentinel.readText())
        assertTrue(leftoverStaging(projectsRoot).isEmpty())

        val freshRoot = File(tempDir, "fresh").apply { mkdirs() }
        val failRes = BundleImporter.importZip(
            zipFile,
            freshRoot,
            onWriteChunk = { _, _ -> throw IOException("Injected disk failure") },
        )
        assertEquals(listOf(BundleIssueCode.ioError), failRes.issues.map { it.code })
        assertFalse(File(freshRoot, "demo_app").exists())
        assertTrue(leftoverStaging(freshRoot).isEmpty())
    }

    @Test
    fun exportRejectsFileChangedDuringPass2() {
        val projectDir = File(tempDir, "proj_race").apply { mkdirs() }
        val srcDir = File(projectDir, "src").apply { mkdirs() }
        val mainFile = File(srcDir, "main.py").apply { writeText("abc") }
        val outZip = File(tempDir, "race.zip")

        val res = BundleExporter.exportBundle(
            projectDir = projectDir,
            outputZip = outZip,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
            onFilePass2Start = { mainFile.writeText("xyz") },
        )
        assertEquals(listOf(BundleIssueCode.sha256Mismatch), res.issues.map { it.code })
        assertFalse(outZip.exists())
        assertFalse(File(tempDir, "race.zip.part").exists())
    }

    @Test
    fun exportSkipsSymlinkAndRejectsSymlinkEntryPoint() {
        val projectDir = File(tempDir, "proj_sym").apply { mkdirs() }
        val srcDir = File(projectDir, "src").apply { mkdirs() }
        val outside = File(tempDir, "secret.txt").apply { writeText("secret") }
        File(srcDir, "main.py").writeText("ok")
        Files.createSymbolicLink(File(srcDir, "leak.txt").toPath(), outside.toPath())

        val outZip = File(tempDir, "sym.zip")
        val res = BundleExporter.exportBundle(
            projectDir = projectDir,
            outputZip = outZip,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
        )
        assertTrue(res.ok)
        assertEquals(listOf("src/leak.txt"), res.skippedSymlinks)

        val badEntryRes = BundleExporter.exportBundle(
            projectDir = projectDir,
            outputZip = File(tempDir, "bad_entry.zip"),
            projectId = "demo_app",
            entryPoint = "src/leak.txt",
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
        )
        assertEquals(listOf(BundleIssueCode.symlinkEntry), badEntryRes.issues.map { it.code })
    }
}
