package com.nexus.studio.export.bundle

enum class BundleIssueCode {
    manifestMissing,
    manifestInvalid,
    missingFile,
    extraFile,
    duplicateEntry,
    invalidEntryPath,
    symlinkEntry,
    unsupportedEntryKind,
    sizeMismatch,
    sha256Mismatch,
    tooManyFiles,
    tooManyBytes,
    destinationExists,
    stagingFailed,
    publishFailed,
    ioError,
}

data class BundleIssue(
    val code: BundleIssueCode,
    val path: String,
    val message: String,
)

data class BundleResult(
    val issues: List<BundleIssue>,
    val manifest: BundleManifest? = null,
    val outputPath: String? = null,
    val skippedSymlinks: List<String> = emptyList(),
) {
    val ok: Boolean get() = issues.isEmpty()

    companion object {
        fun sorted(
            issues: Iterable<BundleIssue>,
            manifest: BundleManifest? = null,
            outputPath: String? = null,
            skippedSymlinks: List<String> = emptyList(),
        ): BundleResult {
            val sortedIssues = issues.sortedWith(
                compareBy<BundleIssue>({ it.code.name }, { it.path }, { it.message })
            )
            return BundleResult(
                issues = sortedIssues,
                manifest = manifest,
                outputPath = outputPath,
                skippedSymlinks = skippedSymlinks.sorted(),
            )
        }
    }
}
