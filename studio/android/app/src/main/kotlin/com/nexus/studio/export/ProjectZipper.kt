package com.nexus.studio.export

import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class ExportLimitException(message: String) : Exception(message)

/**
 * Packs a project folder into a zip. Pure JVM code (no Android types) so it
 * is covered by plain JUnit tests.
 *
 * Symlinks are never followed or stored: a link inside a project must not be
 * able to pull files from outside it into the export.
 */
object ProjectZipper {
    const val MAX_FILES = 5_000
    const val MAX_TOTAL_BYTES = 200L * 1024 * 1024

    /** Writes [sourceDir] to [dest] atomically. Returns the number of files. */
    fun zip(
        sourceDir: File,
        dest: File,
        maxFiles: Int = MAX_FILES,
        maxBytes: Long = MAX_TOTAL_BYTES,
    ): Int = zipWithInput(sourceDir, dest, maxFiles, maxBytes) { it.inputStream() }

    internal fun zipWithInput(
        sourceDir: File,
        dest: File,
        maxFiles: Int = MAX_FILES,
        maxBytes: Long = MAX_TOTAL_BYTES,
        openInput: (File) -> InputStream,
    ): Int {
        require(sourceDir.isDirectory) { "not a directory: ${sourceDir.name}" }
        val root = sourceDir.canonicalFile
        dest.parentFile?.mkdirs()
        val tmp = File(dest.parentFile, dest.name + ".part")
        var files = 0
        var bytes = 0L
        try {
            ZipOutputStream(BufferedOutputStream(FileOutputStream(tmp))).use { zos ->
                root.walkTopDown()
                    .onEnter { dir -> dir == root || !Files.isSymbolicLink(dir.toPath()) }
                    .filter { it != root && it.isFile && !Files.isSymbolicLink(it.toPath()) }
                    .forEach { file ->
                        files++
                        if (files > maxFiles) {
                            throw ExportLimitException("Project has more than $maxFiles files")
                        }
                        if (bytes + file.length() > maxBytes) {
                            throw ExportLimitException("Project is larger than ${maxBytes / (1024 * 1024)} MB")
                        }
                        zos.putNextEntry(ZipEntry(file.relativeTo(root).invariantSeparatorsPath))
                        openInput(file).use { input ->
                            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                            while (true) {
                                val read = input.read(buffer)
                                if (read < 0) break
                                if (bytes + read > maxBytes) {
                                    throw ExportLimitException("Project is larger than ${maxBytes / (1024 * 1024)} MB")
                                }
                                bytes += read
                                zos.write(buffer, 0, read)
                            }
                        }
                        zos.closeEntry()
                    }
            }
            if (dest.exists() && !dest.delete()) throw java.io.IOException("cannot replace ${dest.name}")
            if (!tmp.renameTo(dest)) throw java.io.IOException("cannot finish ${dest.name}")
            return files
        } catch (e: Throwable) {
            tmp.delete()
            throw e
        }
    }
}
