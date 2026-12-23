package com.nexus.studio.export

import java.io.File

/**
 * Guard for screenshot share/save: [path] must resolve to an existing
 * regular file directly inside the app's scene-captures cache directory.
 *
 * The comparison is canonical, so `../` traversal and symlink escapes
 * resolve outside the directory and are rejected — the export plugin
 * never shares or publishes a file the capture flow did not write.
 */
internal fun isSceneCaptureFile(path: String?, capturesDir: File): Boolean {
    if (path.isNullOrEmpty()) return false
    return try {
        val file = File(path).canonicalFile
        file.isFile && file.parentFile == capturesDir.canonicalFile
    } catch (e: Exception) {
        false
    }
}
