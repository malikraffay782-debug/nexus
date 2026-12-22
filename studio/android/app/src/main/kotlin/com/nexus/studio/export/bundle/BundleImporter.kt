package com.nexus.studio.export.bundle

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipInputStream

object BundleImporter {
    private val rng = SecureRandom()

    fun importZip(
        zipFile: File,
        projectsRoot: File,
        limits: BundleLimits = BundleLimits(),
        stagingNameGenerator: (() -> String)? = null,
        onWriteChunk: ((String, Long) -> Unit)? = null,
        onConflict: BundleConflictPolicy = BundleConflictPolicy.FAIL,
        dryRun: Boolean = false,
    ): BundleResult {
        return try {
            BufferedInputStream(FileInputStream(zipFile)).use { input ->
                importStream(
                    input = input,
                    projectsRoot = projectsRoot,
                    limits = limits,
                    stagingNameGenerator = stagingNameGenerator,
                    onWriteChunk = onWriteChunk,
                    onConflict = onConflict,
                    dryRun = dryRun,
                )
            }
        } catch (e: IOException) {
            BundleResult.sorted(listOf(BundleIssue(BundleIssueCode.ioError, zipFile.path, e.message ?: "Could not read bundle zip")))
        } catch (e: Exception) {
            BundleResult.sorted(listOf(BundleIssue(BundleIssueCode.ioError, zipFile.path, e.message ?: "Import failed")))
        }
    }

    fun importStream(
        input: InputStream,
        projectsRoot: File,
        limits: BundleLimits = BundleLimits(),
        stagingNameGenerator: (() -> String)? = null,
        onWriteChunk: ((String, Long) -> Unit)? = null,
        onConflict: BundleConflictPolicy = BundleConflictPolicy.FAIL,
        dryRun: Boolean = false,
    ): BundleResult {
        val issues = mutableListOf<BundleIssue>()
        var stagingDir: File? = null
        var published = false
        var manifest: BundleManifest? = null

        try {
            if (Files.isSymbolicLink(projectsRoot.toPath())) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.stagingFailed, "", "Projects root cannot be a symlink"))
                )
            }
            if (!projectsRoot.exists() && !projectsRoot.mkdirs()) {
                return BundleResult.sorted(
                    listOf(BundleIssue(BundleIssueCode.stagingFailed, "", "Could not create projects root"))
                )
            }
            val rootReal = projectsRoot.canonicalFile
            val buffer = ByteArray(BundleLimits.BUFFER_SIZE)

            ZipInputStream(input).use { zis ->
                val firstEntry: ZipEntry = zis.nextEntry ?: return BundleResult.sorted(
                    listOf(
                        BundleIssue(
                            BundleIssueCode.manifestMissing,
                            BundleLimits.MANIFEST_FILE_NAME,
                            "Bundle manifest entry is missing",
                        )
                    )
                )
                if (firstEntry.isDirectory || firstEntry.name != BundleLimits.MANIFEST_FILE_NAME) {
                    val code = if (BundlePathRules.normalizeLower(firstEntry.name) == BundleLimits.MANIFEST_FILE_NAME) {
                        BundleIssueCode.duplicateEntry
                    } else {
                        BundleIssueCode.manifestMissing
                    }
                    return BundleResult.sorted(
                        listOf(
                            BundleIssue(
                                code,
                                firstEntry.name,
                                "First zip entry must be ${BundleLimits.MANIFEST_FILE_NAME}",
                            )
                        )
                    )
                }

                val manifestOut = ByteArrayOutputStream()
                var manifestBytesRead = 0
                while (true) {
                    val read = zis.read(buffer)
                    if (read < 0) break
                    if (manifestBytesRead + read > limits.maxManifestBytes) {
                        return BundleResult.sorted(
                            listOf(
                                BundleIssue(
                                    BundleIssueCode.manifestInvalid,
                                    BundleLimits.MANIFEST_FILE_NAME,
                                    "Bundle manifest exceeds maximum allowed size",
                                )
                            )
                        )
                    }
                    manifestOut.write(buffer, 0, read)
                    manifestBytesRead += read
                }
                zis.closeEntry()

                val manifestBytes = manifestOut.toByteArray()
                val manifestResult = BundleManifestCodec.parseAndValidate(manifestBytes, limits)
                if (!manifestResult.ok || manifestResult.manifest == null) {
                    return manifestResult
                }
                manifest = manifestResult.manifest

                val projectId = manifest.projectId
                val destination = File(rootReal, projectId)
                if (destination.canonicalFile.parentFile != rootReal) {
                    return BundleResult.sorted(
                        listOf(BundleIssue(BundleIssueCode.invalidEntryPath, projectId, "Destination escaped projects root")),
                        manifest = manifest,
                    )
                }
                // Phase 4: policy-aware conflict handling. FAIL keeps the
                // historical early return; SKIP reports success without ever
                // touching the existing project (and without staging); the
                // OVERWRITE/RENAME decisions are deferred to publish time so
                // an invalid zip can never destroy or claim an existing dir.
                // dryRun (inspect) never consults the destination at all.
                if (!dryRun && destinationExistsOnDisk(destination)) {
                    when (onConflict) {
                        BundleConflictPolicy.FAIL -> return BundleResult.sorted(
                            listOf(BundleIssue(BundleIssueCode.destinationExists, projectId, "Destination project already exists")),
                            manifest = manifest,
                        )
                        BundleConflictPolicy.SKIP -> return BundleResult.sorted(
                            emptyList(),
                            manifest = manifest,
                            outputPath = null,
                            conflict = "skipped",
                        )
                        BundleConflictPolicy.OVERWRITE,
                        BundleConflictPolicy.RENAME -> Unit
                    }
                }

                val manifestFilesByLower = mutableMapOf<String, BundleFile>()
                val ancestorDirsLower = mutableSetOf<String>()
                for (file in manifest.sortedFiles) {
                    val lower = BundlePathRules.normalizeLower(file.path)
                    manifestFilesByLower[lower] = file
                    val parts = lower.split('/')
                    for (i in 1 until parts.size) {
                        ancestorDirsLower.add(parts.subList(0, i).joinToString("/"))
                    }
                }

                val stagingName = stagingNameGenerator?.invoke() ?: defaultStagingName()
                val candidateStaging = File(rootReal, stagingName)
                if (candidateStaging.canonicalFile.parentFile != rootReal) {
                    return BundleResult.sorted(
                        listOf(BundleIssue(BundleIssueCode.stagingFailed, "", "Staging path escaped projects root")),
                        manifest = manifest,
                    )
                }
                if (!candidateStaging.mkdir()) {
                    return BundleResult.sorted(
                        listOf(BundleIssue(BundleIssueCode.stagingFailed, "", "Could not create staging directory")),
                        manifest = manifest,
                    )
                }
                stagingDir = candidateStaging
                val stagingReal = candidateStaging.canonicalFile

                val seenEntriesLower = mutableSetOf(BundleLimits.MANIFEST_FILE_NAME)
                val seenFilesLower = mutableSetOf(BundleLimits.MANIFEST_FILE_NAME)
                val seenDirsLower = mutableSetOf<String>()
                val verifiedFilesLower = mutableSetOf<String>()

                var entryCount = 1
                var fileCount = 0
                var totalBytes = 0L
                val maxEntries = limits.maxFiles.toLong() + limits.maxExtraDirectoryEntries.toLong() + 1L

                while (true) {
                    val entry = zis.nextEntry ?: break
                    entryCount++
                    if (entryCount.toLong() > maxEntries) {
                        issues.add(BundleIssue(BundleIssueCode.tooManyFiles, entry.name, "Too many archive entries"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }

                    val rawName = entry.name
                    if (BundlePathRules.normalizeLower(rawName) == BundleLimits.MANIFEST_FILE_NAME) {
                        issues.add(BundleIssue(BundleIssueCode.duplicateEntry, rawName, "Duplicate manifest entry"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }

                    if (entry.isDirectory) {
                        val trimmed = if (rawName.endsWith('/')) rawName.dropLast(1) else rawName
                        val pathIssue = BundlePathRules.validatePath(trimmed, limits)
                        if (pathIssue != null) {
                            issues.add(BundleIssue(BundleIssueCode.invalidEntryPath, rawName, pathIssue))
                            return BundleResult.sorted(issues, manifest = manifest)
                        }
                        val lowerDir = BundlePathRules.normalizeLower(trimmed)
                        if (!seenEntriesLower.add(lowerDir)) {
                            issues.add(BundleIssue(BundleIssueCode.duplicateEntry, rawName, "Duplicate or case-colliding directory entry"))
                            return BundleResult.sorted(issues, manifest = manifest)
                        }
                        if (seenFilesLower.contains(lowerDir) || !ancestorDirsLower.contains(lowerDir)) {
                            issues.add(BundleIssue(BundleIssueCode.invalidEntryPath, rawName, "Directory entry is not an ancestor of a manifest file"))
                            return BundleResult.sorted(issues, manifest = manifest)
                        }
                        seenDirsLower.add(lowerDir)
                        zis.closeEntry()
                        continue
                    }

                    val pathIssue = BundlePathRules.validatePath(rawName, limits)
                    if (pathIssue != null) {
                        issues.add(BundleIssue(BundleIssueCode.invalidEntryPath, rawName, pathIssue))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    val lowerPath = BundlePathRules.normalizeLower(rawName)
                    if (!seenEntriesLower.add(lowerPath)) {
                        issues.add(BundleIssue(BundleIssueCode.duplicateEntry, rawName, "Duplicate or case-colliding archive entry"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    if (seenDirsLower.contains(lowerPath) || hasAncestorIn(lowerPath, seenFilesLower)) {
                        issues.add(BundleIssue(BundleIssueCode.invalidEntryPath, rawName, "File conflicts with a directory entry"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    seenFilesLower.add(lowerPath)

                    val expected = manifestFilesByLower[lowerPath]
                    if (expected == null) {
                        issues.add(BundleIssue(BundleIssueCode.extraFile, rawName, "Archive entry is not listed in the manifest"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }

                    fileCount++
                    if (fileCount > limits.maxFiles) {
                        issues.add(BundleIssue(BundleIssueCode.tooManyFiles, rawName, "Bundle exceeds maximum allowed file count"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }

                    val targetFile = File(stagingReal, rawName)
                    val targetCanonical = targetFile.canonicalFile
                    if (!isStrictlyInside(stagingReal, targetCanonical)) {
                        issues.add(BundleIssue(BundleIssueCode.invalidEntryPath, rawName, "Write path escaped staging directory"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    val parentDir = targetCanonical.parentFile
                    if (parentDir != null && !parentDir.exists() && !parentDir.mkdirs()) {
                        issues.add(BundleIssue(BundleIssueCode.stagingFailed, rawName, "Could not create staging subdirectory"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    if (Files.exists(targetCanonical.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                        issues.add(BundleIssue(BundleIssueCode.duplicateEntry, rawName, "Target file already exists in staging"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }

                    val digest = MessageDigest.getInstance("SHA-256")
                    var entryBytes = 0L
                    FileOutputStream(targetCanonical).use { fos ->
                        while (true) {
                            val read = zis.read(buffer)
                            if (read < 0) break
                            if (read > limits.maxBytes - totalBytes) {
                                issues.add(BundleIssue(BundleIssueCode.tooManyBytes, rawName, "Bundle exceeds maximum allowed byte count"))
                                return BundleResult.sorted(issues, manifest = manifest)
                            }
                            if (entryBytes + read > expected.size) {
                                issues.add(BundleIssue(BundleIssueCode.sizeMismatch, rawName, "Streamed byte count exceeds manifest size"))
                                return BundleResult.sorted(issues, manifest = manifest)
                            }
                            digest.update(buffer, 0, read)
                            fos.write(buffer, 0, read)
                            entryBytes += read
                            totalBytes += read
                            onWriteChunk?.invoke(rawName, entryBytes)
                        }
                        fos.fd.sync()
                    }
                    zis.closeEntry()

                    if (entryBytes != expected.size) {
                        issues.add(BundleIssue(BundleIssueCode.sizeMismatch, rawName, "Streamed byte count does not match manifest size"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    if (digest.digest().toHexLower() != expected.sha256) {
                        issues.add(BundleIssue(BundleIssueCode.sha256Mismatch, rawName, "SHA-256 digest does not match manifest"))
                        return BundleResult.sorted(issues, manifest = manifest)
                    }
                    verifiedFilesLower.add(lowerPath)
                }

                for (file in manifest.sortedFiles) {
                    if (!verifiedFilesLower.contains(BundlePathRules.normalizeLower(file.path))) {
                        issues.add(BundleIssue(BundleIssueCode.missingFile, file.path, "Manifest file is missing from archive"))
                    }
                }
                if (issues.isNotEmpty()) {
                    return BundleResult.sorted(issues, manifest = manifest)
                }

                val stagedManifestFile = File(stagingReal, BundleLimits.MANIFEST_FILE_NAME)
                FileOutputStream(stagedManifestFile).use { fos ->
                    fos.write(manifestBytes)
                    fos.fd.sync()
                }
            }

            val manifestNow = manifest!!
            if (dryRun) {
                // Inspect: the whole zip has been validated (paths, sizes,
                // SHA-256) into staging; nothing is published and the finally
                // block discards staging because published stays false.
                return BundleResult.sorted(
                    emptyList(),
                    manifest = manifestNow,
                    outputPath = null,
                )
            }

            var finalId = manifestNow.projectId
            var finalManifest = manifestNow
            if (onConflict == BundleConflictPolicy.RENAME &&
                destinationExistsOnDisk(File(rootReal, finalId))
            ) {
                val freeId = findFreeProjectId(rootReal, finalId)
                    ?: return BundleResult.sorted(
                        listOf(BundleIssue(BundleIssueCode.publishFailed, finalId, "No free project id available for rename")),
                        manifest = manifestNow,
                    )
                finalId = freeId
                finalManifest = manifestNow.copy(projectId = finalId)
            }
            if (finalId != manifestNow.projectId) {
                // Keep the directory-name == manifest.projectId invariant:
                // rewrite the staged manifest with the renamed id before publish.
                val stagedManifestFile = File(stagingDir!!, BundleLimits.MANIFEST_FILE_NAME)
                FileOutputStream(stagedManifestFile).use { fos ->
                    fos.write(BundleManifestCodec.writeCanonicalBytes(finalManifest))
                    fos.fd.sync()
                }
            }

            val destination = File(rootReal, finalId)
            var replacedExisting = false
            if (destinationExistsOnDisk(destination)) {
                when (onConflict) {
                    BundleConflictPolicy.OVERWRITE -> {
                        if (Files.isSymbolicLink(destination.toPath())) {
                            // Never delete through or replace a link we did not create.
                            return BundleResult.sorted(
                                listOf(BundleIssue(BundleIssueCode.destinationExists, finalId, "Destination project already exists")),
                                manifest = finalManifest,
                            )
                        }
                        if (!destination.deleteRecursively() || destinationExistsOnDisk(destination)) {
                            return BundleResult.sorted(
                                listOf(BundleIssue(BundleIssueCode.publishFailed, finalId, "Could not replace existing project")),
                                manifest = finalManifest,
                            )
                        }
                        replacedExisting = true
                    }
                    else -> return BundleResult.sorted(
                        listOf(BundleIssue(BundleIssueCode.destinationExists, finalId, "Destination project already exists")),
                        manifest = finalManifest,
                    )
                }
            }

            if (!stagingDir!!.renameTo(destination)) {
                val code = if (Files.exists(destination.toPath(), LinkOption.NOFOLLOW_LINKS)) {
                    BundleIssueCode.destinationExists
                } else {
                    BundleIssueCode.publishFailed
                }
                return BundleResult.sorted(
                    listOf(BundleIssue(code, finalId, "Could not publish staged project")),
                    manifest = finalManifest,
                )
            }
            published = true
            val conflict = when {
                replacedExisting -> "overwritten"
                finalId != manifestNow.projectId -> "renamed"
                else -> null
            }
            return BundleResult.sorted(
                issues = emptyList(),
                manifest = finalManifest,
                outputPath = destination.absolutePath,
                conflict = conflict,
            )
        } catch (e: ZipException) {
            issues.add(BundleIssue(BundleIssueCode.ioError, "", e.message ?: "Invalid or corrupt zip archive"))
            return BundleResult.sorted(issues, manifest = manifest)
        } catch (e: IOException) {
            issues.add(BundleIssue(BundleIssueCode.ioError, "", e.message ?: "Import I/O error"))
            return BundleResult.sorted(issues, manifest = manifest)
        } catch (e: Exception) {
            issues.add(BundleIssue(BundleIssueCode.ioError, "", e.message ?: "Import failed"))
            return BundleResult.sorted(issues, manifest = manifest)
        } finally {
            if (!published && stagingDir != null && stagingDir!!.exists()) {
                try {
                    stagingDir!!.deleteRecursively()
                } catch (cleanupError: Exception) {
                    issues.add(
                        BundleIssue(
                            BundleIssueCode.stagingFailed,
                            stagingDir!!.path,
                            "Failed to clean up staging directory: ${cleanupError.message}",
                        )
                    )
                }
            }
        }
    }

    private fun destinationExistsOnDisk(destination: File): Boolean =
        Files.exists(destination.toPath(), LinkOption.NOFOLLOW_LINKS) ||
            Files.isSymbolicLink(destination.toPath())

    /**
     * First free `original-N` project id (N = 1..999) that still satisfies
     * [BundlePathRules.isValidProjectId]; the base is truncated when the
     * 64-char cap would be exceeded. Null when no candidate is free/valid.
     */
    private fun findFreeProjectId(root: File, original: String): String? {
        for (n in 1..999) {
            val suffix = "-$n"
            val base = if (original.length + suffix.length > 64) {
                original.take(64 - suffix.length)
            } else {
                original
            }
            val candidate = base + suffix
            if (!BundlePathRules.isValidProjectId(candidate)) continue
            if (!destinationExistsOnDisk(File(root, candidate))) return candidate
        }
        return null
    }

    private fun defaultStagingName(): String {
        val bytes = ByteArray(8)
        rng.nextBytes(bytes)
        return ".import-staging-${bytes.toHexLower()}"
    }

    private fun hasAncestorIn(lowerPath: String, files: Set<String>): Boolean {
        val parts = lowerPath.split('/')
        for (i in 1 until parts.size) {
            if (files.contains(parts.subList(0, i).joinToString("/"))) return true
        }
        return false
    }

    private fun isStrictlyInside(root: File, candidate: File): Boolean {
        val rootPath = root.toPath().normalize()
        val candidatePath = candidate.toPath().normalize()
        return candidatePath != rootPath && candidatePath.startsWith(rootPath)
    }
}
