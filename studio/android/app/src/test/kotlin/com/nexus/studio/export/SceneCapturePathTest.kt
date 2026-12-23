package com.nexus.studio.export

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class SceneCapturePathTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private fun capturesDir(): File =
        tmp.newFolder("cache", "scene_captures")

    @Test
    fun acceptsExistingFileInsideCapturesDir() {
        val dir = capturesDir()
        val file = File(dir, "scene_1_1.png").apply { writeBytes(byteArrayOf(1)) }

        assertTrue(isSceneCaptureFile(file.path, dir))
    }

    @Test
    fun rejectsMissingFileEvenInsideCapturesDir() {
        val dir = capturesDir()

        assertFalse(isSceneCaptureFile(File(dir, "gone.png").path, dir))
    }

    @Test
    fun rejectsDotDotTraversalOutOfCapturesDir() {
        val dir = capturesDir()
        val outside = File(tmp.root, "exports/secret.zip").apply {
            parentFile.mkdirs()
            writeBytes(byteArrayOf(2))
        }
        val sneaky = File(dir, "../exports/secret.zip").path

        assertFalse(isSceneCaptureFile(sneaky, dir))
        // The same file, reached legitimately from its own dir, still works
        // for callers that own that directory — only captures dir is ours.
        assertTrue(isSceneCaptureFile(outside.path, File(tmp.root, "exports")))
    }

    @Test
    fun rejectsSiblingDirectoryLookalike() {
        val dir = capturesDir()
        val sibling = File(tmp.root, "scene_captures_backup").apply { mkdirs() }
        val file = File(sibling, "scene_1_1.png").apply { writeBytes(byteArrayOf(3)) }

        assertFalse(isSceneCaptureFile(file.path, dir))
    }

    @Test
    fun rejectsNullEmptyAndGarbagePaths() {
        val dir = capturesDir()

        assertFalse(isSceneCaptureFile(null, dir))
        assertFalse(isSceneCaptureFile("", dir))
        assertFalse(isSceneCaptureFile("\u0000not-a-path", dir))
    }
}
