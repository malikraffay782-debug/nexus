package com.nexus.runtime

import java.io.File
import java.io.IOException
import java.nio.file.Files

class ProjectMountException(message: String) : Exception(message)

/**
 * Validated host -> guest mount for one project.
 * Dart only sends projectId; Kotlin builds and validates the host path.
 */
class ProjectMount private constructor(
    val projectId: String,
    val hostDir: File,
) {
    val bindSpec: String get() = "${hostDir.path}:$GUEST_DIR"

    fun prootArgs(): List<String> = listOf("-b", bindSpec, "-w", GUEST_DIR)

    fun guestCommand(entryRel: String = ENTRY_REL): List<String> = listOf(
        "env",
        "PYTHONUNBUFFERED=1",
        "PYTHONDONTWRITEBYTECODE=1",
        "python3",
        "$GUEST_DIR/${entryRel.trim().removePrefix("./")}",
    )

    companion object {
        const val GUEST_DIR = "/home/project"
        const val ENTRY_REL = "src/main.py"
        const val GUEST_SCRIPT = "$GUEST_DIR/$ENTRY_REL"

        private val ID_RE = Regex("^[A-Za-z0-9_-]{1,64}$")

        fun resolve(projectsRoot: File, projectId: String, entryRel: String = ENTRY_REL): ProjectMount {
            if (!ID_RE.matches(projectId)) {
                throw ProjectMountException("Invalid project id")
            }
            val rootCanon = try {
                projectsRoot.canonicalFile
            } catch (e: IOException) {
                throw ProjectMountException("Cannot resolve projects folder")
            }
            if (!rootCanon.isDirectory) {
                throw ProjectMountException("Projects folder not found")
            }

            val candidate = File(rootCanon, projectId)
            if (isSymlink(candidate)) {
                throw ProjectMountException("Project folder is a symlink")
            }
            if (!candidate.isDirectory) {
                throw ProjectMountException("Project folder not found")
            }

            val canon = try {
                candidate.canonicalFile
            } catch (e: IOException) {
                throw ProjectMountException("Cannot resolve project folder")
            }
            val parent = canon.parentFile
            if (parent == null || parent.canonicalFile != rootCanon || canon.name != projectId) {
                throw ProjectMountException("Project is outside the projects folder")
            }
            if (canon.path.contains(':') || canon.path.contains(',')) {
                throw ProjectMountException("Unsupported characters in project path")
            }

            checkEntry(canon, entryRel)
            return ProjectMount(projectId, canon)
        }

        /** Max size for the project entry script (low-end / DoS guard). */
        private const val MAX_ENTRY_BYTES = 2L * 1024L * 1024L // 2 MB

        private fun checkEntry(projectDir: File, entryRel: String) {
            val rel = entryRel.trim().removePrefix("./")
            if (rel.isEmpty() || rel.startsWith("/") || rel.contains("\\") || rel.contains("..")) {
                throw ProjectMountException("Invalid entry path: $entryRel")
            }
            val segments = rel.split('/')
            if (segments.any { it.isEmpty() || it == "." || it == ".." }) {
                throw ProjectMountException("Invalid entry path: $entryRel")
            }
            var script = projectDir
            for (seg in segments) {
                script = File(script, seg)
                if (isSymlink(script)) {
                    throw ProjectMountException("$rel must not be a symlink")
                }
            }
            if (!script.isFile) {
                throw ProjectMountException("$rel not found")
            }
            val len = script.length()
            if (len <= 0L) {
                throw ProjectMountException("$rel is empty")
            }
            if (len > MAX_ENTRY_BYTES) {
                throw ProjectMountException(
                    "$rel is too large (max ${MAX_ENTRY_BYTES / (1024 * 1024)} MB)"
                )
            }
            val sc = try {
                script.canonicalFile
            } catch (e: IOException) {
                throw ProjectMountException("Cannot resolve $rel")
            }
            val projectCanon = try {
                projectDir.canonicalFile
            } catch (e: IOException) {
                throw ProjectMountException("Cannot resolve project folder")
            }
            val prefix = projectCanon.path + File.separator
            if (sc != projectCanon && !sc.path.startsWith(prefix)) {
                throw ProjectMountException("$rel is outside the project")
            }
        }

        fun ensureGuestMountPoint(rootfs: File) {
            val rootCanon = try {
                rootfs.canonicalFile
            } catch (e: IOException) {
                throw ProjectMountException("Cannot resolve runtime rootfs")
            }
            var cur = rootCanon
            for (part in listOf("home", "project")) {
                cur = File(cur, part)
                if (isSymlink(cur)) {
                    throw ProjectMountException("Guest mount point contains a symlink")
                }
            }
            if (!cur.exists() && !cur.mkdirs()) {
                throw ProjectMountException("Cannot create /home/project in runtime")
            }
            if (!cur.isDirectory) {
                throw ProjectMountException("/home/project is not a directory")
            }
        }

        /**
         * True only for real symlinks.
         *
         * Do NOT compare absolute vs canonical paths: on Android
         * /data/user/0 vs /data/data often differs without any symlink and
         * previously caused false "Project folder is a symlink" failures.
         * Escape resistance is handled by canonical parent checks in [resolve].
         */
        internal fun isSymlink(f: File): Boolean {
            return try {
                Files.isSymbolicLink(f.toPath())
            } catch (_: Exception) {
                // Unreadable existing path: fail closed. Missing path: not a link.
                try {
                    f.exists()
                } catch (_: Exception) {
                    true
                }
            }
        }
    }
}
