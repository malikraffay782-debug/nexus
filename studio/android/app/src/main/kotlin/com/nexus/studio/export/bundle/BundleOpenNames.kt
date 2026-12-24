package com.nexus.studio.export.bundle

/**
 * Pure naming rules for P4 `.nexusbundle` open-with intake.
 *
 * No Android types: every decision here is unit-tested by native-check.
 * A VIEW intent is accepted only for `.nexusbundle` files (never arbitrary
 * zips), and the on-disk cache name is sanitized to a short, safe,
 * extension-preserving file name.
 */
object BundleOpenNames {
    const val SUFFIX = ".nexusbundle"
    const val MAX_NAME_LENGTH = 80

    /** Only `.nexusbundle` files route into Nexus (case-insensitive). */
    fun accepts(displayName: String): Boolean =
        displayName.lowercase().endsWith(SUFFIX)

    /**
     * Deterministic cache file name: basename only, `[A-Za-z0-9._-]`
     * preserved (everything else becomes `_`), always ends with [SUFFIX],
     * total length <= [MAX_NAME_LENGTH].
     */
    fun sanitize(displayName: String): String {
        val base = displayName.substringAfterLast('/').substringAfterLast('\\')
        val filtered = buildString {
            for (ch in base) {
                append(
                    if (ch.isLetterOrDigit() || ch == '.' || ch == '_' || ch == '-') ch else '_'
                )
            }
        }
        var stem = filtered.trimStart('.')
        if (stem.lowercase().endsWith(SUFFIX)) {
            stem = stem.dropLast(SUFFIX.length)
        }
        stem = stem.trimStart('.')
        if (stem.isEmpty()) stem = "bundle"
        val maxStem = MAX_NAME_LENGTH - SUFFIX.length
        if (stem.length > maxStem) stem = stem.take(maxStem)
        return stem + SUFFIX
    }
}
