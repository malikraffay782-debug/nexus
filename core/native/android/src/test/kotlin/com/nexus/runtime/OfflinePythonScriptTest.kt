package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [OfflinePythonScript] must embed the pinned signer fingerprint from
 * [TermuxSignerKey] as its single source of truth (the hardcoded literal
 * found in the PR #48 audit would silently drift from the Kotlin pin on
 * the next key rotation — this suite locks that down), and must keep the
 * fail-closed verification structure shipped in PRs #44–#47.
 *
 * The script value is already rendered (§ -> $, trimIndent applied), so
 * these assertions run on the exact shell text the guest will execute.
 */
class OfflinePythonScriptTest {

    private val script = OfflinePythonScript.script

    @Test
    fun embedsThePinnedFingerprintFromTermuxSignerKey() {
        // The VALIDSIG check must contain the constant's current value —
        // interpolated from TermuxSignerKey, not copied.
        assertTrue(
            "script must check VALIDSIG of the pinned fingerprint",
            script.contains("VALIDSIG ${TermuxSignerKey.FINGERPRINT}")
        )
    }

    @Test
    fun containsExactlyOneBoundedFortyHexTokenAndItIsThePin() {
        // Every bounded 40-hex token in the rendered script must be the
        // pin itself: a second, stale literal (drift after rotation) or
        // a wrong value fails here. Lookaround prevents matching inside
        // any longer hex run.
        val hits = Regex("(?<![0-9A-Fa-f])[0-9A-F]{40}(?![0-9A-Fa-f])")
            .findAll(script)
            .map { it.value }
            .toList()
        assertEquals(
            "rendered script must contain TermuxSignerKey.FINGERPRINT exactly once",
            listOf(TermuxSignerKey.FINGERPRINT),
            hits
        )
    }

    @Test
    fun keepsFailClosedVerificationStructure() {
        // Regression tripwires for the PR #11/#12/#44–#47 guarantees that
        // this edit must not disturb.
        assertTrue(script.contains("gpgv --keyring"))
        assertTrue(script.contains("--status-fd 1 InRelease"))
        assertTrue(script.contains("refusing unsigned metadata"))
        assertTrue(script.contains("refusing to trust an unverified index"))
        assertTrue(script.contains("index path not uniquely listed in verified InRelease"))
        assertTrue(script.contains("index not covered by verified InRelease"))
        assertTrue(script.contains("set -e"))
        // Transport stays HTTPS-only (https:// does not contain http://).
        assertTrue(script.contains("https://packages-cf.termux.dev"))
        assertFalse(script.contains("http://"))
        // The pinned keyring path is still the audited single-key file.
        assertTrue(script.contains("share/termux-keyring/termux-autobuilds.gpg"))
    }
}
