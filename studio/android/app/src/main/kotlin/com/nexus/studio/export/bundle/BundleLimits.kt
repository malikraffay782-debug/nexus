package com.nexus.studio.export.bundle

data class BundleLimits(
    val maxFiles: Int = DEFAULT_MAX_FILES,
    val maxBytes: Long = DEFAULT_MAX_BYTES,
    val maxPathLength: Int = DEFAULT_MAX_PATH_LENGTH,
    val maxSegmentLength: Int = DEFAULT_MAX_SEGMENT_LENGTH,
    val maxPackages: Int = DEFAULT_MAX_PACKAGES,
    val maxPackageNameLength: Int = DEFAULT_MAX_PACKAGE_NAME_LENGTH,
    val maxManifestBytes: Int = DEFAULT_MAX_MANIFEST_BYTES,
    val maxExtraDirectoryEntries: Int = DEFAULT_MAX_EXTRA_DIRECTORY_ENTRIES,
) {
    companion object {
        const val DEFAULT_MAX_FILES = 10_000
        const val DEFAULT_MAX_BYTES = 512L * 1024L * 1024L
        const val DEFAULT_MAX_PATH_LENGTH = 1_024
        const val DEFAULT_MAX_SEGMENT_LENGTH = 255
        const val DEFAULT_MAX_PACKAGES = 256
        const val DEFAULT_MAX_PACKAGE_NAME_LENGTH = 128
        const val DEFAULT_MAX_MANIFEST_BYTES = 1_024 * 1_024
        const val DEFAULT_MAX_EXTRA_DIRECTORY_ENTRIES = 10_000
        const val MANIFEST_FILE_NAME = "bundle.manifest.json"
        const val FIXED_ENTRY_TIME_MILLIS = 0L
        const val BUFFER_SIZE = 16 * 1024
    }
}
