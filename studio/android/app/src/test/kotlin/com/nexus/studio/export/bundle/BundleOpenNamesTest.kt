package com.nexus.studio.export.bundle

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** P4 regression: only `.nexusbundle` names are accepted, cache names stay safe. */
class BundleOpenNamesTest {

    @Test
    fun accepts_onlyNexusbundleExtension_caseInsensitive() {
        assertTrue(BundleOpenNames.accepts("demo.nexusbundle"))
        assertTrue(BundleOpenNames.accepts("DEMO.NEXUSBUNDLE"))
        assertTrue(BundleOpenNames.accepts("my.bundle.nexusbundle"))
        assertFalse(BundleOpenNames.accepts("demo.zip"))
        assertFalse(BundleOpenNames.accepts("demo.nexusbundle.zip"))
        assertFalse(BundleOpenNames.accepts("nexusbundle"))
        assertFalse(BundleOpenNames.accepts(""))
        assertFalse(BundleOpenNames.accepts("evil.nexusbundle.exe"))
    }

    @Test
    fun sanitize_stripsPathSegmentsAndUnsafeChars() {
        assertEquals(
            "demo.nexusbundle",
            BundleOpenNames.sanitize("/storage/emulated/0/Download/demo.nexusbundle"),
        )
        // '!' is replaced before the suffix is stripped, so the stem keeps
        // the placeholder underscore.
        assertEquals(
            "my_bundle_.nexusbundle",
            BundleOpenNames.sanitize("my bundle!.nexusbundle"),
        )
        // Basename only: a decoded document path splits at '/'.
        assertEquals(
            "demo.nexusbundle",
            BundleOpenNames.sanitize("primary:Download/demo.nexusbundle"),
        )
        // A colon inside the basename becomes '_'.
        assertEquals(
            "primary_demo.nexusbundle",
            BundleOpenNames.sanitize("primary:demo.nexusbundle"),
        )
    }

    @Test
    fun sanitize_alwaysEndsWithSuffix_andStaysWithinLimit() {
        val weird = BundleOpenNames.sanitize("../../etc/passwd")
        assertTrue(weird.endsWith(BundleOpenNames.SUFFIX))
        assertFalse(weird.contains("/"))
        assertFalse(weird.contains(".."))

        val long = BundleOpenNames.sanitize("x".repeat(500) + ".nexusbundle")
        assertTrue(long.endsWith(BundleOpenNames.SUFFIX))
        assertTrue(long.length <= BundleOpenNames.MAX_NAME_LENGTH)

        val empty = BundleOpenNames.sanitize("...")
        assertEquals("bundle.nexusbundle", empty)
    }

    @Test
    fun sanitize_isDeterministic() {
        val a = BundleOpenNames.sanitize("Demo Bundle (1).nexusbundle")
        val b = BundleOpenNames.sanitize("Demo Bundle (1).nexusbundle")
        assertEquals(a, b)
        assertEquals("Demo_Bundle__1_.nexusbundle", a)
    }
}
