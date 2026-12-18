package com.nexus.runtime

import java.net.URI

/**
 * Termux apt sources used by [PackageManager].
 *
 * Only HTTPS endpoints are allowed: a cleartext (`http://`) mirror lets anyone
 * on the path rewrite both package bytes and the hashes in the `Packages`
 * index, which defeats every downstream integrity check. [sources] is validated
 * at class-init time so an insecure entry fails closed instead of silently
 * weakening the install path.
 */
internal object AptSources {

    private val WHITESPACE = Regex("\\s+")

    val sources: List<String> = listOf(
        "deb https://packages-cf.termux.dev/apt/termux-main stable main",
        "deb https://packages.termux.dev/apt/termux-main stable main"
    )

    /**
     * True only for a well-formed `deb`/`deb-src` line whose URI has an HTTPS
     * scheme and a valid host. Cleartext, file:, user-info, missing suite or
     * component, and malformed authorities are rejected.
     */
    fun isHttpsSource(line: String): Boolean {
        if (line.any { Character.isISOControl(it) && it != '\t' }) return false
        val tokens = line.trim().split(WHITESPACE).filter { it.isNotEmpty() }
        if (tokens.size < 3) return false
        if (tokens.first() != "deb" && tokens.first() != "deb-src") return false
        val uriIndex = tokens.indexOfFirst { it.contains("://") }
        if (uriIndex < 1 || tokens.size - uriIndex - 1 < 2) return false
        val uri = try {
            URI(tokens[uriIndex])
        } catch (_: Exception) {
            return false
        }
        return uri.scheme?.equals("https", ignoreCase = true) == true &&
            !uri.host.isNullOrBlank() &&
            uri.userInfo == null
    }

    init {
        val insecure = sources.filterNot(::isHttpsSource)
        require(insecure.isEmpty()) {
            "Cleartext/non-HTTPS apt source rejected: ${insecure.joinToString()}"
        }
    }
}
