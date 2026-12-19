package com.nexus.runtime

import java.net.URI

/**
 * Termux apt sources used by [PackageManager].
 *
 * Two properties are enforced at class-init time so a regression fails
 * closed instead of silently weakening the install path:
 *
 *  1. **HTTPS only** — a cleartext (`http://`) mirror lets anyone on the
 *     path rewrite both package bytes and the hashes in the `Packages`
 *     index, which defeats every downstream integrity check.
 *  2. **Pinned `signed-by=`** — every source must carry exactly
 *     `[signed-by=<TermuxSignerKey.GUEST_KEYRING_PATH>]`, the single-key
 *     ring audited in `embedded-runtime/docs/bootstrap-keyring-audit.md`.
 *     This makes the guest verify InRelease against one pinned key
 *     instead of trusting whatever happens to be in the default trust
 *     directory (which ships empty), and rejects any other apt option —
 *     in particular the blind-trust escape hatch apt offers for
 *     unsigned repositories.
 */
internal object AptSources {

    private val WHITESPACE = Regex("\\s+")

    /** Exactly `[signed-by=<path>]` — no other apt option is accepted. */
    private val SIGNED_BY_OPTION = Regex("""\[signed-by=([^\[\]\s]+)]""")

    private val SIGNED_BY_PREFIX = "[signed-by=${TermuxSignerKey.GUEST_KEYRING_PATH}]"

    val sources: List<String> = listOf(
        "deb $SIGNED_BY_PREFIX https://packages-cf.termux.dev/apt/termux-main stable main",
        "deb $SIGNED_BY_PREFIX https://packages.termux.dev/apt/termux-main stable main"
    )

    /**
     * True only for a well-formed `deb`/`deb-src` line whose URI has an HTTPS
     * scheme and a valid host. Cleartext, file:, user-info, missing suite or
     * component, malformed authorities, and option groups other than a
     * well-formed `signed-by=` (blind-trust options) are rejected.
     */
    fun isHttpsSource(line: String): Boolean {
        if (line.any { Character.isISOControl(it) && it != '\t' }) return false
        val tokens = line.trim().split(WHITESPACE).filter { it.isNotEmpty() }
        if (tokens.size < 3) return false
        if (tokens.first() != "deb" && tokens.first() != "deb-src") return false
        // apt requires options directly after deb/deb-src. If an option
        // group is present there it must be exactly [signed-by=<path>];
        // anything else (blind-trust or foreign options) is refused.
        if (tokens.size > 1 && tokens[1].startsWith("[")) {
            val option = tokens[1]
            if (!option.endsWith("]")) return false
            if (!SIGNED_BY_OPTION.matches(option)) return false
        }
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

    /**
     * The `signed-by=` path of [line], or null when the line has no option
     * group, places it anywhere but directly after `deb`/`deb-src`, or its
     * option group is not exactly `[signed-by=<path>]`.
     */
    fun signedByPath(line: String): String? {
        val tokens = line.trim().split(WHITESPACE).filter { it.isNotEmpty() }
        if (tokens.size < 2) return null
        if (tokens.first() != "deb" && tokens.first() != "deb-src") return null
        if (!tokens[1].startsWith("[")) return null
        val option = tokens[1]
        if (!option.endsWith("]")) return null
        return SIGNED_BY_OPTION.matchEntire(option)?.groupValues?.get(1)
    }

    /** True only when the line pins exactly the audited single-key ring. */
    fun hasPinnedSignedBy(line: String): Boolean =
        signedByPath(line) == TermuxSignerKey.GUEST_KEYRING_PATH

    /**
     * A source this app will actually activate: HTTPS transport **and**
     * the pinned signer keyring. Anything else must never be written to
     * the guest's sources.list.
     */
    fun isTrustedSource(line: String): Boolean =
        isHttpsSource(line) && hasPinnedSignedBy(line)

    init {
        val insecure = sources.filterNot(::isHttpsSource)
        require(insecure.isEmpty()) {
            "Cleartext/non-HTTPS apt source rejected: ${insecure.joinToString()}"
        }
        val unpinned = sources.filterNot(::hasPinnedSignedBy)
        require(unpinned.isEmpty()) {
            "apt source without pinned signed-by= keyring rejected: ${unpinned.joinToString()}"
        }
    }
}
