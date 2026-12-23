package com.nexus.studio.export.bundle

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.MessageDigest

/**
 * Exporting the same project must produce byte-identical bundle archives:
 * sorted entry order, pinned entry times, canonical manifest bytes. The
 * SHA-256 of a bundle can then be quoted out-of-band for verification.
 */
class BundleReproducibilityTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private fun sha256(file: File): String =
        MessageDigest.getInstance("SHA-256")
            .digest(file.readBytes())
            .joinToString("") { "%02x".format(it) }

    private fun project(): File {
        val dir = tmp.newFolder("proj")
        File(dir, "src").mkdirs()
        File(dir, "src/main.py").writeText("print('hi')\n")
        File(dir, "src/util.py").writeText("x = 1\n")
        File(dir, "notes.md").writeText("# notes\n")
        return dir
    }

    private fun export(root: File, out: File): File {
        val res = BundleExporter.exportBundle(
            projectDir = root,
            outputZip = out,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
        )
        assertTrue("export must succeed: ${res.issues}", res.ok)
        return out
    }

    @Test
    fun sameProjectExportsByteIdenticalZips() {
        val project = project()
        val first = export(project, File(tmp.root, "first.zip"))
        val second = export(project, File(tmp.root, "second.zip"))
        assertEquals(sha256(first), sha256(second))
    }

    @Test
    fun fileMtimesDoNotAffectExportBytes() {
        val project = project()
        val first = export(project, File(tmp.root, "first.zip"))
        // Rewrite identical content so every mtime changes between exports.
        File(project, "notes.md").writeText("# notes\n")
        File(project, "src/main.py").writeText("print('hi')\n")
        File(project, "src/util.py").writeText("x = 1\n")
        val second = export(project, File(tmp.root, "second.zip"))
        assertEquals(sha256(first), sha256(second))
    }
}
