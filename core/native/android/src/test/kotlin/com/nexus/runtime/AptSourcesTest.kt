package com.nexus.runtime

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The apt sources handed to the guest must stay HTTPS-only: a cleartext mirror
 * lets an on-path attacker swap both the debs and the hashes in the index.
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
    fun acceptsHttpsAptSources() {
        assertTrue(
            AptSources.isHttpsSource("deb https://packages.termux.dev/apt/termux-main stable main")
        )
        assertTrue(
            AptSources.isHttpsSource("deb-src https://packages.termux.dev/apt/termux-main stable main")
        )
    }

    @Test
    fun rejectsCleartextAptSources() {
        assertFalse(
            AptSources.isHttpsSource("deb http://mirror.mephi.ru/termux/termux-main stable main")
        )
        assertFalse(
            AptSources.isHttpsSource("deb-src http://mirror.mephi.ru/termux/termux-main stable main")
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
}
