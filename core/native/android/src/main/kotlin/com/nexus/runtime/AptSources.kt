package com.nexus.runtime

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
    private const val HTTPS = "https://"

    val sources: List<String> = listOf(
        "deb https://packages-cf.termux.dev/apt/termux-main stable main",
        "deb https://packages.termux.dev/apt/termux-main stable main"
    )

    /**
     * True only for a well-formed `deb`/`deb-src` line whose URI uses HTTPS.
     * Cleartext, `file:`, missing-URI and non-apt lines are rejected.
     */
    fun isHttpsSource(line: String): Boolean {
        val tokens = line.trim().split(WHITESPACE).filter { it.isNotEmpty() }
        if (tokens.size < 3) return false
        if (tokens.first() != "deb" && tokens.first() != "deb-src") return false
        val uri = tokens.drop(1).firstOrNull { it.contains("://") } ?: return false
        return uri.startsWith(HTTPS) && !uri.drop(HTTPS.length).isBlank()
    }

    init {
        val insecure = sources.filterNot(::isHttpsSource)
        require(insecure.isEmpty()) {
            "Cleartext/non-HTTPS apt source rejected: ${insecure.joinToString()}"
        }
    }
}
