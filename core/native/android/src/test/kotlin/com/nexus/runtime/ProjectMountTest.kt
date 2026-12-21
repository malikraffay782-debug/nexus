package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files

/**
 * Pure-JVM tests for the host -> guest path-resolution chain:
 * [ProjectMount.resolve] (project id + containment + symlink + bind-spec
 * guards), its entry-path validation, [ProjectMount.ensureGuestMountPoint],
 * [ProjectMount.isSymlink], and the [NexusRuntime.safeRelativeEntry]
 * pre-filter. No Android dependencies; symlinks are created with
 * java.nio (works on the Linux CI runner).
 */
class ProjectMountTest {

    @get:Rule
    val tmp = TemporaryFolder()

    private fun newRoot(): File = tmp.newFolder("projects")

    private fun newProject(root: File, id: String = "proj1"): File {
        val dir = File(root, id)
        File(dir, "src").mkdirs()
        File(dir, "src/main.py").writeText("print('hi')\n")
        return dir
    }

    private fun expectResolveError(root: File, id: String, entry: String = ProjectMount.ENTRY_REL, msg: String) {
        try {
            ProjectMount.resolve(root, id, entry)
            fail("expected ProjectMountException: $msg")
        } catch (e: ProjectMountException) {
            assertEquals(msg, e.message)
        }
    }

    // ---------- resolve: happy path ----------

    @Test
    fun resolve_validProject_returnsCanonicalHostDirAndArgvBindSpec() {
        val root = newRoot()
        val proj = newProject(root)
        val m = ProjectMount.resolve(root, "proj1")
        assertEquals("proj1", m.projectId)
        assertEquals(proj.canonicalFile, m.hostDir)
        // bindSpec feeds proot -b: host path must be canonical and colon-free
        assertEquals("${m.hostDir.path}:/home/project", m.bindSpec)
        assertEquals(listOf("-b", m.bindSpec, "-w", "/home/project"), m.prootArgs())
        // argv list, never a shell string
        assertEquals(
            listOf(
                "env", "PYTHONUNBUFFERED=1", "PYTHONDONTWRITEBYTECODE=1",
                "python3", "/home/project/src/main.py"
            ),
            m.guestCommand()
        )
    }

    @Test
    fun resolve_validNestedEntry_passes() {
        val root = newRoot()
        val proj = newProject(root)
        File(proj, "src/nested").mkdirs()
        File(proj, "src/nested/run.py").writeText("x = 1\n")
        val m = ProjectMount.resolve(root, "proj1", "src/nested/run.py")
        assertEquals("/home/project/src/nested/run.py", m.guestCommand("src/nested/run.py")[4])
    }

    // ---------- resolve: project id / root guards ----------

    @Test
    fun resolve_rejectsMalformedProjectIds() {
        val root = newRoot()
        newProject(root)
        val badIds = listOf(
            "../evil", "a/b", ".", "..", "", "x".repeat(65),
            "id:with", "id,comma", "id with space", "id\\back"
        )
        for (bad in badIds) {
            expectResolveError(root, bad, msg = "Invalid project id")
        }
    }

    @Test
    fun resolve_rejectsMissingRootAndNonDirectoryRoot() {
        expectResolveError(File(tmp.root, "no-such-root"), "proj1", msg = "Projects folder not found")
        expectResolveError(tmp.newFile("not-a-dir"), "proj1", msg = "Projects folder not found")
    }

    @Test
    fun resolve_rejectsMissingProjectDir() {
        expectResolveError(newRoot(), "ghost", msg = "Project folder not found")
    }

    @Test
    fun resolve_rejectsSymlinkedProjectDir() {
        val root = newRoot()
        val outside = tmp.newFolder("outside")
        File(outside, "marker.txt").writeText("x")
        Files.createSymbolicLink(File(root, "linkproj").toPath(), outside.toPath())
        expectResolveError(root, "linkproj", msg = "Project folder is a symlink")
    }

    @Test
    fun resolve_rejectsColonInCanonicalProjectPath() {
        // A ':' in the host path would inject into proot's "host:guest" bind spec.
        val root = tmp.newFolder("ro:ot")
        newProject(root)
        expectResolveError(root, "proj1", msg = "Unsupported characters in project path")
    }

    // ---------- resolve: entry-path guards ----------

    @Test
    fun resolve_rejectsTraversalAndMalformedEntries() {
        val root = newRoot()
        newProject(root)
        val badEntries = listOf(
            "../../etc/passwd", "/etc/passwd", "src/../../x", "..", ".",
            "src//main.py", "src\\main.py", "", "./", "src/./main.py"
        )
        for (bad in badEntries) {
            expectResolveError(root, "proj1", entry = bad, msg = "Invalid entry path: $bad")
        }
    }

    @Test
    fun resolve_rejectsSymlinkInEntryChain() {
        val root = newRoot()
        val proj = newProject(root)
        val outside = tmp.newFolder("outside2")
        File(outside, "evil.py").writeText("import os\n")
        Files.createSymbolicLink(File(proj, "src/link.py").toPath(), File(outside, "evil.py").toPath())
        expectResolveError(root, "proj1", entry = "src/link.py", msg = "src/link.py must not be a symlink")
    }

    @Test
    fun resolve_rejectsMissingEntry() {
        val root = newRoot()
        newProject(root)
        expectResolveError(root, "proj1", entry = "src/nope.py", msg = "src/nope.py not found")
    }

    @Test
    fun resolve_rejectsEmptyEntryFile() {
        val root = newRoot()
        val proj = newProject(root)
        File(proj, "src/empty.py").writeText("")
        expectResolveError(root, "proj1", entry = "src/empty.py", msg = "src/empty.py is empty")
    }

    @Test
    fun resolve_rejectsOversizedEntryFile() {
        val root = newRoot()
        val proj = newProject(root)
        // sparse file: length without writing 2 MB
        RandomAccessFile(File(proj, "src/big.py"), "rw").use { it.setLength(2L * 1024 * 1024 + 1) }
        expectResolveError(root, "proj1", entry = "src/big.py", msg = "src/big.py is too large (max 2 MB)")
    }

    // ---------- ensureGuestMountPoint ----------

    @Test
    fun ensureGuestMountPoint_createsHomeProject() {
        val rootfs = tmp.newFolder("rootfs")
        ProjectMount.ensureGuestMountPoint(rootfs)
        assertTrue(File(rootfs, "home/project").isDirectory)
    }

    @Test
    fun ensureGuestMountPoint_rejectsSymlinkedMountPoint() {
        val rootfs = tmp.newFolder("rootfs")
        val outside = tmp.newFolder("outside3")
        File(rootfs, "home").mkdirs()
        Files.createSymbolicLink(File(rootfs, "home/project").toPath(), outside.toPath())
        try {
            ProjectMount.ensureGuestMountPoint(rootfs)
            fail("expected ProjectMountException")
        } catch (e: ProjectMountException) {
            assertEquals("Guest mount point contains a symlink", e.message)
        }
    }

    @Test
    fun ensureGuestMountPoint_rejectsSymlinkedHomeSegment() {
        val rootfs = tmp.newFolder("rootfs")
        val outside = tmp.newFolder("outside4")
        Files.createSymbolicLink(File(rootfs, "home").toPath(), outside.toPath())
        try {
            ProjectMount.ensureGuestMountPoint(rootfs)
            fail("expected ProjectMountException")
        } catch (e: ProjectMountException) {
            assertEquals("Guest mount point contains a symlink", e.message)
        }
    }

    @Test
    fun ensureGuestMountPoint_rejectsFileAtMountPoint() {
        val rootfs = tmp.newFolder("rootfs")
        File(rootfs, "home").mkdirs()
        File(rootfs, "home/project").writeText("i am a file")
        try {
            ProjectMount.ensureGuestMountPoint(rootfs)
            fail("expected ProjectMountException")
        } catch (e: ProjectMountException) {
            assertEquals("/home/project is not a directory", e.message)
        }
    }

    // ---------- isSymlink ----------

    @Test
    fun isSymlink_trueOnlyForRealSymlinks() {
        val root = newRoot()
        val f = File(root, "a.txt").apply { writeText("x") }
        assertFalse(ProjectMount.isSymlink(f))
        assertFalse(ProjectMount.isSymlink(File(root, "missing.txt")))
        val link = File(root, "l.txt")
        Files.createSymbolicLink(link.toPath(), f.toPath())
        assertTrue(ProjectMount.isSymlink(link))
    }

    // ---------- NexusRuntime.safeRelativeEntry pre-filter ----------

    @Test
    fun safeRelativeEntry_rejectsHostileInput() {
        val bad = listOf(
            null, "", "   ", "/etc/passwd", "..", "a..b", "../x",
            "file name.py", "semi;colon", "dollar\$var", "back\\slash"
        )
        for (input in bad) {
            assertNull("input=$input", NexusRuntime.safeRelativeEntry(input))
        }
    }

    @Test
    fun safeRelativeEntry_passesLegitPathsAndTrims() {
        assertEquals("src/main.py", NexusRuntime.safeRelativeEntry("src/main.py"))
        assertEquals("src/main.py", NexusRuntime.safeRelativeEntry("  src/main.py  "))
        assertEquals("./src/main.py", NexusRuntime.safeRelativeEntry("./src/main.py"))
        assertEquals("a-b_c.d/e", NexusRuntime.safeRelativeEntry("a-b_c.d/e"))
    }

    @Test
    fun chain_prefilterOutputAcceptedByResolve() {
        // The pre-filter's "." removal is re-validated by checkEntry: an
        // accepted pre-filter result for an existing file resolves cleanly.
        val root = newRoot()
        newProject(root)
        val filtered = NexusRuntime.safeRelativeEntry("./src/main.py")
        val m = ProjectMount.resolve(root, "proj1", filtered!!)
        assertEquals("/home/project/src/main.py", m.guestCommand(filtered)[4])
    }
}
