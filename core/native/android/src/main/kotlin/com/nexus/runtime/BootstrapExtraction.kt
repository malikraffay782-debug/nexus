package com.nexus.runtime

import java.io.BufferedReader
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.io.StringReader
import java.util.zip.ZipInputStream

/** (rawTarget, linkAbsPath, linkParentAbs) — spec produced by SYMLINKS.txt. */
internal typealias SymlinkSpec = Triple<String, String, File>

/**
 * Pure-JVM core of [BootstrapManager]'s first-launch extraction: the zip-slip
 * gate, the SYMLINKS.txt parser/validator, and the symlink target-safety rule.
 *
 * Android-free (java.io / java.util.zip only) so the security invariants are
 * covered by plain JUnit in `BootstrapExtractionTest`. Logging goes through
 * [RuntimeLogger], which tests disable (`enabled = false`) so no android.util
 * Log stub is ever touched. The Android-only creation step (Os.symlink) stays
 * in BootstrapManager and consumes the validated [SymlinkSpec]s returned here.
 */
internal object BootstrapExtraction {

    /**
     * Streams [input] (a bootstrap zip) into [targetDir], enforcing:
     *  - Zip Slip: every entry's canonical path must stay inside [targetDir]
     *    or a [SecurityException] is thrown (fail closed, caller cleans up);
     *  - SYMLINKS.txt (root or nested) is parsed, never extracted as a file;
     *    unsafe destinations/targets are skipped with a warning, not created.
     *
     * Returns the validated symlink specs for the caller's creation phase.
     */
    internal fun extract(
        input: InputStream,
        targetDir: File,
        onProgress: ((Int, String) -> Unit)?
    ): List<SymlinkSpec> {
        val symlinks = mutableListOf<SymlinkSpec>()

        ZipInputStream(input).use { zis ->
            var entry = zis.nextEntry
            var count = 0
            while (entry != null) {
                val name = entry.name

                if (name == "SYMLINKS.txt" || name.endsWith("/SYMLINKS.txt")) {
                    // Do NOT wrap ZipInputStream in Reader.use — that closes the zip stream.
                    val baos = ByteArrayOutputStream()
                    val buf = ByteArray(8192)
                    while (true) {
                        val n = zis.read(buf)
                        if (n <= 0) break
                        baos.write(buf, 0, n)
                    }
                    BufferedReader(StringReader(String(baos.toByteArray(), Charsets.UTF_8))).use { reader ->
                        var line = reader.readLine()
                        while (line != null) {
                            val parts = line.split("←")
                            if (parts.size == 2) {
                                val target = parts[0].trim()
                                val linkRel = parts[1].trim().removePrefix("./")

                                val linkAbsFile = File(targetDir, linkRel).canonicalFile
                                if (!linkAbsFile.toPath().startsWith(targetDir.toPath())) {
                                    RuntimeLogger.w("Skipping unsafe symlink destination: $linkRel")
                                } else {
                                    val parent = linkAbsFile.parentFile ?: targetDir
                                    if (isResolvedTargetSafe(target, parent, targetDir)) {
                                        symlinks.add(SymlinkSpec(target, linkAbsFile.absolutePath, parent))
                                    } else {
                                        RuntimeLogger.w("Skipping symlink whose resolved target escapes prefix: $target (from $linkRel)")
                                    }
                                }
                            } else {
                                RuntimeLogger.w("Malformed SYMLINKS line: $line")
                            }
                            line = reader.readLine()
                        }
                    }
                    zis.closeEntry()
                    entry = zis.nextEntry
                    continue
                }

                // Zip Slip protection
                val outFile = File(targetDir, name).canonicalFile
                if (!outFile.toPath().startsWith(targetDir.toPath())) {
                    throw SecurityException("Zip Slip blocked: $name")
                }

                if (entry.isDirectory) {
                    outFile.mkdirs()
                } else {
                    outFile.parentFile?.mkdirs()
                    FileOutputStream(outFile).use { fos -> zis.copyTo(fos) }
                    if (name.startsWith("bin/") || name.startsWith("libexec/") || name.contains("/bin/")) {
                        outFile.setExecutable(true, false)
                    }
                }

                count++
                if (count % 25 == 0) {
                    val pct = (20 + (count.coerceAtMost(800) * 60 / 800)).coerceAtMost(85)
                    onProgress?.invoke(pct, "Extracting... ($count files)")
                }

                zis.closeEntry()
                entry = zis.nextEntry
            }
        }

        return symlinks
    }

    /**
     * Resolve [target] relative to [linkParent] and ensure the final
     * canonical path stays inside [prefixDir].
     *
     * This blocks both absolute host paths and relative escapes like
     * ../../../../system/bin/sh.
     */
    internal fun isResolvedTargetSafe(target: String, linkParent: File, prefixDir: File): Boolean {
        if (target.isBlank()) return false

        return try {
            val resolved = if (target.startsWith("/")) {
                // Absolute target – almost never legitimate for Termux bootstrap
                File(target).canonicalFile
            } else {
                // Relative target resolved against the directory that will contain the symlink
                File(linkParent, target).canonicalFile
            }

            val prefixCanon = prefixDir.canonicalFile
            resolved.toPath().startsWith(prefixCanon.toPath())
        } catch (t: Throwable) {
            RuntimeLogger.w("Failed to resolve symlink target '$target': ${t.message}")
            false
        }
    }
}
