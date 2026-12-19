package com.nexus.studio.export.bundle

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets

data class BundleRuntimeRequirements(
    val language: String,
    val packages: List<String>? = null,
)

data class BundleFile(
    val path: String,
    val size: Long,
    val sha256: String,
)

data class BundleManifest(
    val formatVersion: Int,
    val projectId: String,
    val entryPoint: String,
    val runtimeRequirements: BundleRuntimeRequirements,
    val files: List<BundleFile>,
) {
    val sortedFiles: List<BundleFile> = files.sortedWith(BundlePathRules::compareFiles)

    companion object {
        val SUPPORTED_FORMAT_VERSIONS = setOf(1)
    }
}

object BundleManifestCodec {
    private val ALLOWED_ROOT_KEYS = setOf(
        "formatVersion", "projectId", "entryPoint", "runtimeRequirements", "files",
    )
    private val ALLOWED_REQ_KEYS = setOf("language", "packages")
    private val ALLOWED_FILE_KEYS = setOf("path", "size", "sha256")

    fun writeCanonical(manifest: BundleManifest): String {
        val sb = StringBuilder()
        sb.append('{')
        sb.append("\"formatVersion\":").append(manifest.formatVersion)
        sb.append(",\"projectId\":").append(quoteJson(manifest.projectId))
        sb.append(",\"entryPoint\":").append(quoteJson(manifest.entryPoint))
        sb.append(",\"runtimeRequirements\":{")
        sb.append("\"language\":").append(quoteJson(manifest.runtimeRequirements.language))
        val packages = manifest.runtimeRequirements.packages
        if (packages != null) {
            sb.append(",\"packages\":[")
            packages.forEachIndexed { index, pkg ->
                if (index > 0) sb.append(',')
                sb.append(quoteJson(pkg))
            }
            sb.append(']')
        }
        sb.append('}')
        sb.append(",\"files\":[")
        manifest.sortedFiles.forEachIndexed { index, file ->
            if (index > 0) sb.append(',')
            sb.append("{\"path\":").append(quoteJson(file.path))
            sb.append(",\"size\":").append(file.size)
            sb.append(",\"sha256\":").append(quoteJson(file.sha256))
            sb.append('}')
        }
        sb.append("]}")
        return sb.toString()
    }

    fun writeCanonicalBytes(manifest: BundleManifest): ByteArray =
        writeCanonical(manifest).toByteArray(StandardCharsets.UTF_8)

    fun parseAndValidate(
        rawBytes: ByteArray,
        limits: BundleLimits = BundleLimits(),
    ): BundleResult {
        if (rawBytes.size > limits.maxManifestBytes) {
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
        val text = try {
            val decoder = StandardCharsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            decoder.decode(ByteBuffer.wrap(rawBytes)).toString()
        } catch (_: CharacterCodingException) {
            return BundleResult.sorted(
                listOf(
                    BundleIssue(
                        BundleIssueCode.manifestInvalid,
                        BundleLimits.MANIFEST_FILE_NAME,
                        "Bundle manifest is not valid UTF-8",
                    )
                )
            )
        }

        val parsed = try {
            StrictJsonParser(text).parseRootObject()
        } catch (e: JsonParseException) {
            return BundleResult.sorted(
                listOf(
                    BundleIssue(
                        BundleIssueCode.manifestInvalid,
                        BundleLimits.MANIFEST_FILE_NAME,
                        e.message ?: "Malformed JSON manifest",
                    )
                )
            )
        }

        val issues = mutableListOf<BundleIssue>()
        for (key in parsed.keys) {
            if (!ALLOWED_ROOT_KEYS.contains(key)) {
                issues.add(
                    BundleIssue(
                        BundleIssueCode.manifestInvalid,
                        key,
                        "Unknown manifest field",
                    )
                )
            }
        }

        val versionVal = parsed["formatVersion"]
        val projectIdVal = parsed["projectId"]
        val entryPointVal = parsed["entryPoint"]
        val reqVal = parsed["runtimeRequirements"]
        val filesVal = parsed["files"]

        val version = if (versionVal is Long && versionVal >= Int.MIN_VALUE && versionVal <= Int.MAX_VALUE) {
            versionVal.toInt()
        } else {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "formatVersion", "Expected an integer"))
            null
        }
        val projectId = if (projectIdVal is String) {
            projectIdVal
        } else {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "projectId", "Expected a string"))
            null
        }
        val entryPoint = if (entryPointVal is String) {
            entryPointVal
        } else {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "entryPoint", "Expected a string"))
            null
        }

        var language: String? = null
        var packages: List<String>? = null
        if (reqVal is Map<*, *>) {
            for (k in reqVal.keys) {
                val key = k as String
                if (!ALLOWED_REQ_KEYS.contains(key)) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.$key", "Unknown runtime requirement field"))
                }
            }
            val langRaw = reqVal["language"]
            if (langRaw is String) {
                language = langRaw
            } else {
                issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.language", "Expected a string"))
            }
            if (reqVal.containsKey("packages")) {
                val pkgRaw = reqVal["packages"]
                if (pkgRaw is List<*>) {
                    val list = mutableListOf<String>()
                    pkgRaw.forEachIndexed { idx, item ->
                        if (item is String) {
                            list.add(item)
                        } else {
                            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.packages[$idx]", "Expected a string"))
                        }
                    }
                    packages = list
                } else {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.packages", "Expected a list of strings"))
                }
            }
        } else {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements", "Expected an object"))
        }

        val files = mutableListOf<BundleFile>()
        if (filesVal is List<*>) {
            filesVal.forEachIndexed { idx, item ->
                if (item !is Map<*, *>) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files[$idx]", "Expected a file object"))
                    return@forEachIndexed
                }
                for (k in item.keys) {
                    val key = k as String
                    if (!ALLOWED_FILE_KEYS.contains(key)) {
                        issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files[$idx].$key", "Unknown file field"))
                    }
                }
                val pathRaw = item["path"]
                val sizeRaw = item["size"]
                val shaRaw = item["sha256"]
                if (pathRaw !is String) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files[$idx].path", "Expected a string"))
                }
                if (sizeRaw !is Long) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files[$idx].size", "Expected an integer"))
                }
                if (shaRaw !is String) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files[$idx].sha256", "Expected a string"))
                }
                if (pathRaw is String && sizeRaw is Long && shaRaw is String) {
                    files.add(BundleFile(pathRaw, sizeRaw, shaRaw))
                }
            }
        } else {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files", "Expected a list"))
        }

        if (version == null || projectId == null || entryPoint == null || language == null || filesVal !is List<*>) {
            return BundleResult.sorted(issues)
        }

        val manifest = BundleManifest(
            formatVersion = version,
            projectId = projectId,
            entryPoint = entryPoint,
            runtimeRequirements = BundleRuntimeRequirements(language = language, packages = packages),
            files = files,
        )
        val validationIssues = validate(manifest, limits)
        return BundleResult.sorted(issues + validationIssues, manifest = if (issues.isEmpty() && validationIssues.isEmpty()) manifest else null)
    }

    fun validate(manifest: BundleManifest, limits: BundleLimits = BundleLimits()): List<BundleIssue> {
        val issues = mutableListOf<BundleIssue>()
        if (!BundleManifest.SUPPORTED_FORMAT_VERSIONS.contains(manifest.formatVersion)) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "formatVersion", "Unsupported bundle format version"))
        }
        if (!BundlePathRules.isValidProjectId(manifest.projectId)) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "projectId", "Project id must use lowercase letters, digits, hyphens, or underscores"))
        }
        val language = manifest.runtimeRequirements.language
        if (!BundlePathRules.isSupportedLanguage(language)) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.language", "Unsupported runtime language"))
        }
        val packages = manifest.runtimeRequirements.packages
        if (packages != null) {
            if (packages.size > limits.maxPackages) {
                issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.packages", "Too many package entries"))
            }
            packages.forEachIndexed { i, pkg ->
                if (!BundlePathRules.isSafePackageName(language, pkg, limits)) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "runtimeRequirements.packages[$i]", "Package identifier is not allowed for this language"))
                }
            }
        }
        if (manifest.sortedFiles.size > limits.maxFiles) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files", "Bundle contains too many files"))
        }
        val entryIssue = BundlePathRules.validatePath(manifest.entryPoint, limits)
        if (entryIssue != null) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "entryPoint", entryIssue))
        }
        val seen = mutableSetOf<String>()
        var totalBytes = 0L
        var totalOverflow = false
        var entryFound = false
        val entryLower = BundlePathRules.normalizeLower(manifest.entryPoint)
        manifest.sortedFiles.forEachIndexed { i, file ->
            val field = "files[$i]"
            val pathIssue = BundlePathRules.validatePath(file.path, limits)
            if (pathIssue != null) {
                issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "$field.path", pathIssue))
            } else {
                val lower = BundlePathRules.normalizeLower(file.path)
                if (!seen.add(lower)) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "$field.path", "Duplicate file path"))
                }
                if (lower == entryLower) {
                    entryFound = true
                }
            }
            if (!BundlePathRules.isValidSha256(file.sha256)) {
                issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "$field.sha256", "SHA-256 must be 64 lowercase hexadecimal characters"))
            }
            if (file.size < 0L) {
                issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "$field.size", "File size must be a non-negative integer"))
            } else {
                if (file.size > limits.maxBytes) {
                    issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "$field.size", "File exceeds the bundle byte limit"))
                }
                if (file.size > limits.maxBytes - totalBytes) {
                    totalOverflow = true
                } else if (!totalOverflow) {
                    totalBytes += file.size
                }
            }
        }
        if (totalOverflow || totalBytes > limits.maxBytes) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "files", "Total file size exceeds the bundle byte limit"))
        }
        if (!entryFound) {
            issues.add(BundleIssue(BundleIssueCode.manifestInvalid, "entryPoint", "Entry point must identify a file in files"))
        }
        return issues
    }

    private fun quoteJson(value: String): String {
        val sb = StringBuilder(value.length + 2)
        sb.append('"')
        for (ch in value) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000c' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> {
                    if (ch.code < 0x20) {
                        sb.append("\\u").append(ch.code.toString(16).padStart(4, '0'))
                    } else {
                        sb.append(ch)
                    }
                }
            }
        }
        sb.append('"')
        return sb.toString()
    }
}

private class JsonParseException(message: String) : Exception(message)

private class StrictJsonParser(private val text: String) {
    private var pos = 0

    fun parseRootObject(): Map<String, Any?> {
        skipWs()
        val value = parseObject()
        skipWs()
        if (pos != text.length) {
            throw JsonParseException("Trailing characters after JSON object")
        }
        return value
    }

    private fun parseValue(): Any? {
        skipWs()
        if (pos >= text.length) throw JsonParseException("Unexpected end of JSON input")
        return when (text[pos]) {
            '{' -> parseObject()
            '[' -> parseArray()
            '"' -> parseString()
            't' -> parseLiteral("true", true)
            'f' -> parseLiteral("false", false)
            'n' -> parseLiteral("null", null)
            '-', in '0'..'9' -> parseStrictInteger()
            else -> throw JsonParseException("Unexpected token in JSON")
        }
    }

    private fun parseObject(): Map<String, Any?> {
        expect('{')
        val map = LinkedHashMap<String, Any?>()
        skipWs()
        if (peek() == '}') {
            pos++
            return map
        }
        while (true) {
            skipWs()
            if (peek() != '"') throw JsonParseException("Expected string key in object")
            val key = parseString()
            if (map.containsKey(key)) throw JsonParseException("Duplicate key: $key")
            skipWs()
            expect(':')
            val value = parseValue()
            map[key] = value
            skipWs()
            when (peek()) {
                ',' -> pos++
                '}' -> {
                    pos++
                    return map
                }
                else -> throw JsonParseException("Expected ',' or '}' in object")
            }
        }
    }

    private fun parseArray(): List<Any?> {
        expect('[')
        val list = ArrayList<Any?>()
        skipWs()
        if (peek() == ']') {
            pos++
            return list
        }
        while (true) {
            list.add(parseValue())
            skipWs()
            when (peek()) {
                ',' -> pos++
                ']' -> {
                    pos++
                    return list
                }
                else -> throw JsonParseException("Expected ',' or ']' in array")
            }
        }
    }

    private fun parseString(): String {
        expect('"')
        val sb = StringBuilder()
        while (pos < text.length) {
            val ch = text[pos++]
            if (ch == '"') return sb.toString()
            if (ch.code < 0x20) throw JsonParseException("Unescaped control character in string")
            if (ch == '\\') {
                if (pos >= text.length) throw JsonParseException("Unterminated escape sequence")
                when (val esc = text[pos++]) {
                    '"', '\\', '/' -> sb.append(esc)
                    'b' -> sb.append('\b')
                    'f' -> sb.append('\u000c')
                    'n' -> sb.append('\n')
                    'r' -> sb.append('\r')
                    't' -> sb.append('\t')
                    'u' -> {
                        if (pos + 4 > text.length) throw JsonParseException("Invalid unicode escape")
                        val hex = text.substring(pos, pos + 4)
                        pos += 4
                        val code = hex.toIntOrNull(16) ?: throw JsonParseException("Invalid unicode escape")
                        sb.append(code.toChar())
                    }
                    else -> throw JsonParseException("Invalid escape character")
                }
            } else {
                sb.append(ch)
            }
        }
        throw JsonParseException("Unterminated string")
    }

    private fun parseStrictInteger(): Long {
        val start = pos
        if (peek() == '-') pos++
        if (pos >= text.length) throw JsonParseException("Invalid number")
        if (text[pos] == '0') {
            pos++
        } else if (text[pos] in '1'..'9') {
            while (pos < text.length && text[pos] in '0'..'9') pos++
        } else {
            throw JsonParseException("Invalid number")
        }
        if (pos < text.length && (text[pos] == '.' || text[pos] == 'e' || text[pos] == 'E')) {
            throw JsonParseException("Floating-point and exponent numbers are not allowed")
        }
        val token = text.substring(start, pos)
        return token.toLongOrNull() ?: throw JsonParseException("Integer overflow")
    }

    private fun parseLiteral(literal: String, value: Any?): Any? {
        if (!text.startsWith(literal, pos)) throw JsonParseException("Unexpected literal")
        pos += literal.length
        return value
    }

    private fun skipWs() {
        while (pos < text.length) {
            when (text[pos]) {
                ' ', '\t', '\r', '\n' -> pos++
                else -> return
            }
        }
    }

    private fun peek(): Char = if (pos < text.length) text[pos] else '\u0000'

    private fun expect(expected: Char) {
        if (pos >= text.length || text[pos] != expected) {
            throw JsonParseException("Expected '$expected'")
        }
        pos++
    }
}
