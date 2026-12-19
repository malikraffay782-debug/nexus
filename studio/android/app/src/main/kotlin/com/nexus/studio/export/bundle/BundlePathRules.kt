package com.nexus.studio.export.bundle

import java.util.Locale

object BundlePathRules {
    private val PROJECT_ID_PATTERN = Regex("^[a-z0-9][a-z0-9_-]*$")
    private val DRIVE_PREFIX_PATTERN = Regex("^[A-Za-z]:")
    private val CONTROL_CHAR_PATTERN = Regex("[\\x00-\\x1f\\x7f]")
    private val SEGMENT_PATTERN = Regex("^[A-Za-z0-9._-]+$")
    private val PYTHON_PACKAGE_PATTERN = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
    private val SHA256_PATTERN = Regex("^[0-9a-f]{64}$")

    val SUPPORTED_LANGUAGES = setOf("python", "cpp")

    private val RESERVED_WINDOWS_NAMES = setOf(
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    )

    fun isValidProjectId(projectId: String): Boolean {
        if (projectId.isEmpty() || projectId.length > 64) return false
        if (projectId != projectId.lowercase(Locale.ROOT)) return false
        return PROJECT_ID_PATTERN.matches(projectId)
    }

    fun isSupportedLanguage(language: String): Boolean = SUPPORTED_LANGUAGES.contains(language)

    fun isSafePackageName(language: String, packageName: String, limits: BundleLimits): Boolean {
        if (language != "python") return false
        if (packageName.length > limits.maxPackageNameLength) return false
        return PYTHON_PACKAGE_PATTERN.matches(packageName)
    }

    fun isValidSha256(digest: String): Boolean = SHA256_PATTERN.matches(digest)

    fun validatePath(path: String, limits: BundleLimits = BundleLimits()): String? {
        if (path.startsWith("/") || DRIVE_PREFIX_PATTERN.containsMatchIn(path) || path.startsWith("\\\\")) {
            return "Path must be relative"
        }
        if (path.contains("..")) {
            val segments = path.split('/')
            if (segments.contains("..")) return "Path contains a traversal segment"
        }
        if (path.contains('\\') || path.isEmpty() || path.length > limits.maxPathLength) {
            return "Path is not a safe relative file path"
        }
        if (path.trim() != path || path.endsWith("/")) {
            return "Path is not a safe relative file path"
        }
        if (CONTROL_CHAR_PATTERN.containsMatchIn(path)) {
            return "Path is not a safe relative file path"
        }
        val segments = path.split('/')
        for (segment in segments) {
            if (segment.isEmpty() || segment == ".") {
                return "Path is not a safe relative file path"
            }
            if (segment.length > limits.maxSegmentLength ||
                segment.startsWith(".") ||
                !SEGMENT_PATTERN.matches(segment) ||
                segment.endsWith(".") ||
                segment.endsWith(" ")
            ) {
                return "Path is not a safe relative file path"
            }
            val deviceBase = segment.substringBefore('.').uppercase(Locale.ROOT)
            if (RESERVED_WINDOWS_NAMES.contains(deviceBase)) {
                return "Path is not a safe relative file path"
            }
        }
        return null
    }

    fun normalizeLower(path: String): String = path.lowercase(Locale.ROOT)

    fun compareFiles(a: BundleFile, b: BundleFile): Int {
        val byPath = a.path.compareTo(b.path)
        if (byPath != 0) return byPath
        val bySize = a.size.compareTo(b.size)
        if (bySize != 0) return bySize
        return a.sha256.compareTo(b.sha256)
    }
}
