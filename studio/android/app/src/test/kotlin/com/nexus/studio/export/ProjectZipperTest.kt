package com.nexus.studio.export

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files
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
