package com.nexus.studio.export.bundle

import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

object BundleExporter {
    fun exportBundle(
        projectDir: File,
        outputZip: File,
        projectId: String,
        entryPoint: String,
        runtimeRequirements: BundleRuntimeRequirements,
        limits: BundleLimits = BundleLimits(),
        onFilePass2Start: ((String) -> Unit)? = null,
    ): BundleResult {
        val skippedSymlinks = mutableListOf<String>()
        var partFile: File? = null
        var published = false
        try {
            if (!projectDir.exists() || !projectDir.isDirectory || Files.isSymbolicLink(projectDir.toPath())) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.ioError, "", "Project directory is not a regular directory"))
                )
            }
            val root = projectDir.canonicalFile
            val entryPointPathIssue = BundlePathRules.validatePath(entryPoint, limits)
            if (entryPointPathIssue != null) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.manifestInvalid, "entryPoint", entryPointPathIssue))
                )
            }
            val entryCandidate = File(root, entryPoint)
            if (Files.isSymbolicLink(entryCandidate.toPath())) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.symlinkEntry, entryPoint, "Entry point cannot be a symlink"))
                )
            }

            val collected = mutableListOf<Pair<String, File>>()
            val rootLowerSeen = mutableSetOf<String>()
            val walkStack = ArrayDeque<File>()
            walkStack.add(root)
            while (walkStack.isNotEmpty()) {
                val current = walkStack.removeLast()
                val children = current.listFiles() ?: continue
                children.sortBy { it.name }
                for (child in children) {
                    val rel = child.relativeTo(root).invariantSeparatorsPath
                    if (Files.isSymbolicLink(child.toPath())) {
                        skippedSymlinks.add(rel)
                        continue
                    }
                    if (child.isDirectory) {
                        walkStack.add(child)
                    } else if (child.isFile) {
                        if (rel == BundleLimits.MANIFEST_FILE_NAME ||
                            BundlePathRules.normalizeLower(rel) == BundleLimits.MANIFEST_FILE_NAME
                        ) {
                            return BundleResult.sorted(
                                listOf(
                                    BundleIssue(
                                        BundleIssueCode.duplicateEntry,
                                        rel,
                                        "Project already contains ${BundleLimits.MANIFEST_FILE_NAME}",
                                    )
                                ),
                                skippedSymlinks = skippedSymlinks,
                            )
                        }
                        val pathIssue = BundlePathRules.validatePath(rel, limits)
                        if (pathIssue != null) {
                            return BundleResult.sorted(
                                listOf(BundleIssue(BundleIssueCode.invalidEntryPath, rel, pathIssue)),
                                skippedSymlinks = skippedSymlinks,
                            )
                        }
                        val lower = BundlePathRules.normalizeLower(rel)
                        if (!rootLowerSeen.add(lower)) {
                            return BundleResult.sorted(
                                listOf(BundleIssue(BundleIssueCode.duplicateEntry, rel, "Duplicate or case-colliding path")),
                                skippedSymlinks = skippedSymlinks,
                            )
                        }
                        collected.add(rel to child)
                        if (collected.size > limits.maxFiles) {
                            return BundleResult.sorted(
                                listOf(BundleIssue(BundleIssueCode.tooManyFiles, rel, "Bundle exceeds maximum allowed file count")),
                                skippedSymlinks = skippedSymlinks,
                            )
                        }
                    }
                }
            }

            collected.sortBy { it.first }
            val buffer = ByteArray(BundleLimits.BUFFER_SIZE)
            var totalBytes = 0L
            val manifestFiles = mutableListOf<BundleFile>()

            for ((rel, file) in collected) {
                val digest = MessageDigest.getInstance("SHA-256")
                var fileSize = 0L
                file.inputStream().use { input ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        if (read > limits.maxBytes - totalBytes) {
                            return BundleResult.sorted(
                                listOf(BundleIssue(BundleIssueCode.tooManyBytes, rel, "Bundle exceeds maximum allowed byte count")),
                                skippedSymlinks = skippedSymlinks,
                            )
                        }
                        digest.update(buffer, 0, read)
                        fileSize += read
                        totalBytes += read
                    }
                }
                manifestFiles.add(
                    BundleFile(
                        path = rel,
                        size = fileSize,
                        sha256 = digest.digest().toHexLower(),
                    )
                )
            }

            val manifest = BundleManifest(
                formatVersion = 1,
                projectId = projectId,
                entryPoint = entryPoint,
                runtimeRequirements = runtimeRequirements,
                files = manifestFiles,
            )
            val validationIssues = BundleManifestCodec.validate(manifest, limits)
            if (validationIssues.isNotEmpty()) {
                return BundleResult.sorted(validationIssues, skippedSymlinks = skippedSymlinks)
            }

            val manifestBytes = BundleManifestCodec.writeCanonicalBytes(manifest)
            if (manifestBytes.size > limits.maxManifestBytes) {
                return BundleResult.sorted(
                    listOf(
                        BundleIssue(
                            BundleIssueCode.manifestInvalid,
                            BundleLimits.MANIFEST_FILE_NAME,
                            "Manifest exceeds maximum allowed size",
                        )
                    ),
                    skippedSymlinks = skippedSymlinks,
                )
            }

            val parent = outputZip.parentFile
            if (parent != null && !parent.exists() && !parent.mkdirs()) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.ioError, outputZip.path, "Could not create output directory")),
                    skippedSymlinks = skippedSymlinks,
                )
            }
            val tmp = File(parent, "${outputZip.name}.part")
            partFile = tmp
            if (tmp.exists() && !tmp.delete()) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.ioError, tmp.path, "Could not remove existing partial output")),
                    skippedSymlinks = skippedSymlinks,
                )
            }

            ZipOutputStream(BufferedOutputStream(FileOutputStream(tmp))).use { zos ->
                val manifestEntry = ZipEntry(BundleLimits.MANIFEST_FILE_NAME).apply {
                    time = BundleLimits.FIXED_ENTRY_TIME_MILLIS
                }
                zos.putNextEntry(manifestEntry)
                zos.write(manifestBytes)
                zos.closeEntry()

                val expectedByPath = manifest.sortedFiles.associateBy { it.path }
                for ((rel, file) in collected) {
                    onFilePass2Start?.invoke(rel)
                    val expected = expectedByPath[rel]!!
                    val entry = ZipEntry(rel).apply {
                        time = BundleLimits.FIXED_ENTRY_TIME_MILLIS
                    }
                    zos.putNextEntry(entry)
                    val digest = MessageDigest.getInstance("SHA-256")
                    var written = 0L
                    file.inputStream().use { input ->
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (written + read > expected.size) {
                                return BundleResult.sorted(
                                    listOf(BundleIssue(BundleIssueCode.sizeMismatch, rel, "File grew during export")),
                                    skippedSymlinks = skippedSymlinks,
                                )
                            }
                            digest.update(buffer, 0, read)
                            zos.write(buffer, 0, read)
                            written += read
                        }
                    }
                    zos.closeEntry()
                    if (written != expected.size) {
                        return BundleResult.sorted(
                            listOf(BundleIssue(BundleIssueCode.sizeMismatch, rel, "File size changed during export")),
                            skippedSymlinks = skippedSymlinks,
                        )
                    }
                    if (digest.digest().toHexLower() != expected.sha256) {
                        return BundleResult.sorted(
                            listOf(BundleIssue(BundleIssueCode.sha256Mismatch, rel, "File content changed during export")),
                            skippedSymlinks = skippedSymlinks,
                        )
                    }
                }
            }

            if (outputZip.exists() && !outputZip.delete()) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.publishFailed, outputZip.path, "Cannot replace existing output zip")),
                    skippedSymlinks = skippedSymlinks,
                )
            }
            if (!tmp.renameTo(outputZip)) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.publishFailed, outputZip.path, "Cannot rename partial export to destination")),
                    skippedSymlinks = skippedSymlinks,
                )
            }
            published = true
            return BundleResult.sorted(
                issues = emptyList(),
                manifest = manifest,
                outputPath = outputZip.absolutePath,
                skippedSymlinks = skippedSymlinks,
            )
        } catch (e: IOException) {
            return BundleResult.sorted(
                listOf(BundleIssue(BundleIssueCode.ioError, "", e.message ?: "Export I/O error")),
                skippedSymlinks = skippedSymlinks,
            )
        } catch (e: Exception) {
            return BundleResult.sorted(
                listOf(BundleIssue(BundleIssueCode.ioError, "", e.message ?: "Export failed")),
                skippedSymlinks = skippedSymlinks,
            )
        } finally {
            if (!published && partFile != null && partFile.exists()) {
                partFile.delete()
            }
        }
    }
}

internal fun ByteArray.toHexLower(): String {
    val chars = CharArray(size * 2)
    val digits = "0123456789abcdef"
    for (i in indices) {
        val v = this[i].toInt() and 0xff
        chars[i * 2] = digits[v ushr 4]
        chars[i * 2 + 1] = digits[v and 0x0f]
    }
    return String(chars)
}
