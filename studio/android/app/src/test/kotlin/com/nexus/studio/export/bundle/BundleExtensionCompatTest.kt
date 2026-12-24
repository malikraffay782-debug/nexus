package com.nexus.studio.export.bundle

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.MessageDigest

/**
 * The bundle archive is a normal zip; the filename extension is a
 * presentation concern. Export must work under the aligned `.nexusbundle`
 * default AND keep producing archives that import cleanly under the legacy
 * `.zip` name (import never sniffs the extension).
 */
class BundleExtensionCompatTest {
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
        return dir
    }

    private fun export(root: File, out: File): BundleResult {
        val res = BundleExporter.exportBundle(
            projectDir = root,
            outputZip = out,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(language = "python"),
        )
        assertTrue("export must succeed: ${res.issues}", res.ok)
        return res
    }

    @Test
    fun nexusbundleNamedExportImportsBack() {
        val out = export(project(), File(tmp.root, "demo.nexusbundle"))
        assertTrue(out.ok)

        val imported = BundleImporter.importZip(
            zipFile = File(tmp.root, "demo.nexusbundle"),
            projectsRoot = tmp.newFolder("root"),
        )
        assertTrue("import must succeed: ${imported.issues}", imported.ok)
        assertEquals("demo_app", imported.manifest?.projectId)
    }

    @Test
    fun legacyZipNamedExportStillImports() {
        val out = export(project(), File(tmp.root, "legacy.zip"))
        assertTrue(out.ok)

        val imported = BundleImporter.importZip(
            zipFile = File(tmp.root, "legacy.zip"),
            projectsRoot = tmp.newFolder("root"),
        )
        assertTrue("legacy .zip imports must keep working: ${imported.issues}", imported.ok)
        assertEquals("demo_app", imported.manifest?.projectId)
    }

    @Test
    fun extensionDoesNotChangeArchiveBytes() {
        val project = project()
        val a = export(project, File(tmp.root, "same.nexusbundle"))
        val b = export(project, File(tmp.root, "same.zip"))
        // Export result carries outputPath; compare the two files on disk.
        assertEquals(
            sha256(File(tmp.root, "same.nexusbundle")),
            sha256(File(tmp.root, "same.zip")),
        )
        assertTrue(a.ok && b.ok)
    }
}
