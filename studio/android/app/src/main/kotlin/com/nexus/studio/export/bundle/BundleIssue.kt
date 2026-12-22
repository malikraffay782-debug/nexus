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

/**
 * What to do when the destination project directory already exists.
 * [FAIL] is the pre-Phase-4 default and preserves the historical behaviour
 * exactly (a `destinationExists` issue, nothing written).
 */
enum class BundleConflictPolicy {
    FAIL,
    SKIP,
    OVERWRITE,
    RENAME,
}

data class BundleResult(
    val issues: List<BundleIssue>,
    val manifest: BundleManifest? = null,
    val outputPath: String? = null,
    val skippedSymlinks: List<String> = emptyList(),
    /**
     * Additive Phase-4 field: which conflict policy acted, if any —
     * "skipped" (existing kept, nothing imported), "overwritten"
     * (existing replaced after full validation), or "renamed" (imported
     * under a fresh project id). Null on plain imports and failures.
     */
    val conflict: String? = null,
) {
    val ok: Boolean get() = issues.isEmpty()

    companion object {
        fun sorted(
            issues: Iterable<BundleIssue>,
            manifest: BundleManifest? = null,
            outputPath: String? = null,
            skippedSymlinks: List<String> = emptyList(),
            conflict: String? = null,
        ): BundleResult {
            val sortedIssues = issues.sortedWith(
                compareBy<BundleIssue>({ it.code.name }, { it.path }, { it.message })
            )
            return BundleResult(
                issues = sortedIssues,
                manifest = manifest,
                outputPath = outputPath,
                skippedSymlinks = skippedSymlinks.sorted(),
                conflict = conflict,
            )
        }
    }
}
