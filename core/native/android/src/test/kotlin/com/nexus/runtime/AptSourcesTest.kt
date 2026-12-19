package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The apt sources handed to the guest must stay HTTPS-only and pinned to
 * the single audited signer keyring: a cleartext mirror lets an on-path
 * attacker swap both the debs and the hashes in the index, and a source
 * without `signed-by=` would let apt trust whatever key material ships
 * in the default (empty) trust directory.
 */
class AptSourcesTest {

    @Test
    fun everyConfiguredSourceIsHttps() {
        assertTrue(AptSources.sources.isNotEmpty())
        AptSources.sources.forEach { source ->
            assertTrue("not an HTTPS apt source: $source", AptSources.isHttpsSource(source))
        }
    }

    @Test
    fun noCleartextSourceRemains() {
        assertTrue(AptSources.sources.none { it.contains("http://") })
    }

    @Test
    fun everyConfiguredSourcePinsTheAuditedKeyring() {
        AptSources.sources.forEach { source ->
            assertTrue("source lacks pinned signed-by=: $source", AptSources.hasPinnedSignedBy(source))
            assertTrue("source is not fully trusted: $source", AptSources.isTrustedSource(source))
            assertEquals(
                TermuxSignerKey.GUEST_KEYRING_PATH,
                AptSources.signedByPath(source)
            )
        }
    }

    @Test
    fun signerConstantsMatchTheAuditedPin() {
        // Fingerprint of share/termux-keyring/termux-autobuilds.gpg inside the
        // SHA-256-pinned bootstrap — the same key pinned host-side in
        // scripts/termux-signing-key.gpg (see bootstrap-keyring-audit.md).
        assertEquals(
            "CC72CF8BA7DBFA0182877D045A897D96E57CF20C",
            TermuxSignerKey.FINGERPRINT
        )
        // OpenPGP v4 fingerprints are SHA-1: exactly 40 hex characters.
        assertTrue(
            TermuxSignerKey.FINGERPRINT.matches(Regex("^[0-9A-F]{40}$"))
        )
        val path = TermuxSignerKey.GUEST_KEYRING_PATH
        assertTrue("keyring path must be absolute: $path", path.startsWith("/"))
        assertTrue(
            "keyring path must live under the guest PREFIX: $path",
            path.startsWith("/data/data/com.termux/files/usr/share/termux-keyring/")
        )
        assertTrue("unexpected keyring file: $path", path.endsWith("termux-autobuilds.gpg"))
        assertFalse("keyring path must not contain whitespace", path.any { it.isWhitespace() })
    }

    @Test
    fun acceptsHttpsAptSources() {
        assertTrue(
            AptSources.isHttpsSource("deb https://packages.termux.dev/apt/termux-main stable main")
        )
        assertTrue(
            AptSources.isHttpsSource("deb-src https://packages.termux.dev/apt/termux-main stable main")
        )
        // Signed-by option on an otherwise valid HTTPS source is fine for
        // the HTTPS predicate (pinning is enforced by hasPinnedSignedBy).
        assertTrue(
            AptSources.isHttpsSource(
                "deb [signed-by=/some/where/else.gpg] https://packages.termux.dev/apt/termux-main stable main"
            )
        )
    }

    @Test
    fun rejectsCleartextAptSources() {
        assertFalse(AptSources.isHttpsSource("deb http://mirror.mephi.ru/termux/termux-main stable main"))
        assertFalse(AptSources.isHttpsSource("deb-src http://mirror.mephi.ru/termux/termux-main stable main"))
        // Cleartext even with the pinned signed-by option.
        assertFalse(
            AptSources.isHttpsSource(
                "deb [signed-by=${TermuxSignerKey.GUEST_KEYRING_PATH}] http://mirror.example/termux stable main"
            )
        )
    }

    @Test
    fun rejectsNonNetworkAndMalformedLines() {
        assertFalse(AptSources.isHttpsSource("deb file:/opt/repo stable main"))
        assertFalse(AptSources.isHttpsSource("deb stable main"))
        assertFalse(AptSources.isHttpsSource("deb https:// stable main"))
        assertFalse(AptSources.isHttpsSource("deb https://user@packages.termux.dev/apt stable main"))
        assertFalse(AptSources.isHttpsSource("deb https://packages.termux.dev/apt stable"))
        assertFalse(AptSources.isHttpsSource("https://packages.termux.dev/apt/termux-main stable main"))
        assertFalse(AptSources.isHttpsSource(""))
        assertFalse(AptSources.isHttpsSource("   "))
    }

    @Test
    fun rejectsInsecureOrForeignOptions() {
        val https = "https://packages.termux.dev/apt/termux-main stable main"
        // trusted=yes / allow-insecure are exactly what signed-by= must replace.
        assertFalse(AptSources.isHttpsSource("deb [trusted=yes] $https"))
        assertFalse(AptSources.isHttpsSource("deb [allow-insecure=true] $https"))
        assertFalse(AptSources.isHttpsSource("deb [signed-by=${TermuxSignerKey.GUEST_KEYRING_PATH} trusted=yes] $https"))
        // Unclosed option group.
        assertFalse(AptSources.isHttpsSource("deb [signed-by=/x.gpg $https"))
    }

    @Test
    fun signedByRequiresPinnedPathAndPosition() {
        val pinned = AptSources.sources.first()
        assertTrue(AptSources.hasPinnedSignedBy(pinned))

        // No option at all.
        val bare = "deb https://packages.termux.dev/apt/termux-main stable main"
        assertNull(AptSources.signedByPath(bare))
        assertFalse(AptSources.hasPinnedSignedBy(bare))
        assertFalse(AptSources.isTrustedSource(bare))

        // Right keyring, but option not directly after deb.
        val lateOption =
            "deb https://packages.termux.dev/apt/termux-main [signed-by=${TermuxSignerKey.GUEST_KEYRING_PATH}] stable main"
        assertNull(AptSources.signedByPath(lateOption))
        assertFalse(AptSources.isTrustedSource(lateOption))

        // Well-formed but wrong keyring path.
        val wrongRing =
            "deb [signed-by=/data/data/com.termux/files/usr/share/termux-keyring/other.gpg] https://packages.termux.dev/apt/termux-main stable main"
        assertEquals(
            "/data/data/com.termux/files/usr/share/termux-keyring/other.gpg",
            AptSources.signedByPath(wrongRing)
        )
        assertFalse(AptSources.hasPinnedSignedBy(wrongRing))
        assertFalse(AptSources.isTrustedSource(wrongRing))

        // trusted=yes can never be "trusted" by this predicate.
        val trusted =
            "deb [trusted=yes] https://packages.termux.dev/apt/termux-main stable main"
        assertFalse(AptSources.isTrustedSource(trusted))
    }

    @Test
    fun pinnedOptionIsExactlyTheGeneratedForm() {
        // Regenerate the expected line shape: the sources in AptSources must
        // be exactly `deb [signed-by=PATH] URL suite components`.
        AptSources.sources.forEach { source ->
            val tokens = source.split(Regex("\\s+")).filter { it.isNotEmpty() }
            assertEquals("deb", tokens[0])
            assertEquals("[signed-by=${TermuxSignerKey.GUEST_KEYRING_PATH}]", tokens[1])
            assertTrue(tokens[2].startsWith("https://"))
            assertEquals("stable", tokens[3])
            assertEquals("main", tokens[4])
            assertEquals(5, tokens.size)
        }
    }
}
