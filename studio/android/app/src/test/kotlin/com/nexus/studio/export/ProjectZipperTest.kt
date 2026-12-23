package com.nexus.studio.export

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.util.Collections
import java.util.zip.ZipFile

class ProjectZipperTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private fun project(): File {
        val dir = tmp.newFolder("proj")
        File(dir, "project.json").writeText("{}")
        File(dir, "scripts").mkdirs()
        File(dir, "scripts/main.py").writeText("print('hi')")
        return dir
    }

    private fun names(zip: File): List<String> =
        ZipFile(zip).use { zf -> Collections.list(zf.entries()).map { it.name }.sorted() }

    private fun sha256(file: File): String =
        MessageDigest.getInstance("SHA-256")
            .digest(file.readBytes())
            .joinToString("") { "%02x".format(it) }

    @Test
    fun sameProjectZipsByteIdentically() {
        val src = project()
        val first = File(tmp.root, "out/first.zip")
        val second = File(tmp.root, "out/second.zip")
        ProjectZipper.zip(src, first)
        // Fresh mtimes between the two exports must not leak into the bytes.
        File(src, "project.json").writeText("{}")
        File(src, "scripts/main.py").writeText("print('hi')")
        ProjectZipper.zip(src, second)
        assertEquals(sha256(first), sha256(second))
    }

    @Test
    fun zipsNestedFilesWithRelativeNames() {
        val src = project()
        val dest = File(tmp.root, "out/game.zip")

        val count = ProjectZipper.zip(src, dest)

        assertEquals(2, count)
        assertEquals(listOf("project.json", "scripts/main.py"), names(dest))
        assertFalse("temp file must be renamed away", File(dest.parentFile, "game.zip.part").exists())
    }

    @Test
    fun symlinksAreNotFollowedOrStored() {
        val src = project()
        val outside = tmp.newFile("secret.txt")
        outside.writeText("do not export")
        Files.createSymbolicLink(File(src, "leak.txt").toPath(), outside.toPath())
        val dest = File(tmp.root, "out/game.zip")

        ProjectZipper.zip(src, dest)

        assertEquals(listOf("project.json", "scripts/main.py"), names(dest))
    }

    @Test
    fun overwritesAnExistingExport() {
        val src = project()
        val dest = File(tmp.root, "out/game.zip")
        ProjectZipper.zip(src, dest)
        File(src, "extra.txt").writeText("x")

        ProjectZipper.zip(src, dest)

        assertTrue(names(dest).contains("extra.txt"))
    }

    @Test
    fun streamedBytesOverLimitFailsAndDeletesPartFile() {
        val src = tmp.newFolder("streaming")
        File(src, "growing.bin").writeBytes(byteArrayOf(1))
        val dest = File(tmp.root, "out/streamed.zip")

        try {
            ProjectZipper.zipWithInput(src, dest, maxBytes = 4) {
                ByteArrayInputStream(ByteArray(5))
            }
            fail("expected ExportLimitException")
        } catch (e: ExportLimitException) {
            assertFalse(dest.exists())
            assertFalse(File(dest.parentFile, "streamed.zip.part").exists())
        }
    }

    @Test
    fun streamedBytesWithinLimitSucceed() {
        val src = tmp.newFolder("within-limit")
        File(src, "small.bin").writeBytes(byteArrayOf(1))
        val dest = File(tmp.root, "out/within.zip")

        val count = ProjectZipper.zipWithInput(src, dest, maxBytes = 4) {
            ByteArrayInputStream(byteArrayOf(1, 2, 3, 4))
        }

        assertEquals(1, count)
        assertTrue(dest.exists())
        assertEquals(listOf("small.bin"), names(dest))
        assertFalse(File(dest.parentFile, "within.zip.part").exists())
    }

    @Test
    fun fileLimitFailsAndLeavesNoPartialZip() {
        val src = project()
        val dest = File(tmp.root, "out/game.zip")
        try {
            ProjectZipper.zip(src, dest, maxFiles = 1)
            fail("expected ExportLimitException")
        } catch (e: ExportLimitException) {
            assertFalse(dest.exists())
            assertFalse(File(dest.parentFile, "game.zip.part").exists())
        }
    }
}
