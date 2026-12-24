package com.nexus.studio.export.bundle

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * P4 follow-up: package NAMES must round-trip through the canonical
 * manifest (the source of the reply's `packageNames` key), including the
 * empty and invalid-list cases.
 */
class BundlePackageNamesTest {

    private fun manifestWith(packages: List<String>?): BundleManifest =
        BundleManifest(
            formatVersion = 1,
            projectId = "demo_app",
            entryPoint = "src/main.py",
            runtimeRequirements = BundleRuntimeRequirements(
                language = "python",
                packages = packages,
            ),
            files = listOf(
                BundleFile(
                    "src/main.py",
                    0,
                    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                ),
            ),
        )

    @Test
    fun packageNames_roundTripThroughCanonicalManifest() {
        val bytes = BundleManifestCodec.writeCanonicalBytes(
            manifestWith(listOf("requests", "numpy")),
        )
        val res = BundleManifestCodec.parseAndValidate(bytes)

        assertTrue(res.issues.isEmpty())
        val names = res.manifest?.runtimeRequirements?.packages
        assertEquals(listOf("requests", "numpy"), names)
    }

    @Test
    fun packageNames_emptyListStaysEmpty_notNull() {
        val bytes = BundleManifestCodec.writeCanonicalBytes(manifestWith(emptyList()))
        val res = BundleManifestCodec.parseAndValidate(bytes)

        assertTrue(res.issues.isEmpty())
        assertEquals(emptyList<String>(), res.manifest?.runtimeRequirements?.packages)
    }

    @Test
    fun packageNames_absentKeyParsesAsNull() {
        val bytes = BundleManifestCodec.writeCanonicalBytes(manifestWith(null))
        val res = BundleManifestCodec.parseAndValidate(bytes)

        assertTrue(res.issues.isEmpty())
        assertNull(res.manifest?.runtimeRequirements?.packages)
    }

    @Test
    fun packageNames_invalidEntriesFailClosed_noManifest() {
        val raw = (
            "{\"formatVersion\":1,\"projectId\":\"demo_app\"," +
                "\"entryPoint\":\"src/main.py\"," +
                "\"runtimeRequirements\":{\"language\":\"python\"," +
                "\"packages\":[1,\"ok\",null]}," +
                "\"files\":[{\"path\":\"src/main.py\",\"size\":0," +
                "\"sha256\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"}]}"
            ).toByteArray()
        val res = BundleManifestCodec.parseAndValidate(raw)

        // Fail-closed: any invalid entry voids the manifest, so NO names
        // ship in the reply (the import is a failure anyway).
        assertNull(res.manifest)
        val badEntries = res.issues.count {
            it.path.startsWith("runtimeRequirements.packages[")
        }
        assertEquals(2, badEntries)
    }

    @Test
    fun packageNames_nonListFailsClosed() {
        val raw = (
            "{\"formatVersion\":1,\"projectId\":\"demo_app\"," +
                "\"entryPoint\":\"src/main.py\"," +
                "\"runtimeRequirements\":{\"language\":\"python\"," +
                "\"packages\":\"numpy\"}," +
                "\"files\":[{\"path\":\"src/main.py\",\"size\":0," +
                "\"sha256\":\"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"}]}"
            ).toByteArray()
        val res = BundleManifestCodec.parseAndValidate(raw)

        assertNull(res.manifest?.runtimeRequirements?.packages)
        assertTrue(
            res.issues.any {
                it.path == "runtimeRequirements.packages" && it.code == BundleIssueCode.manifestInvalid
            },
        )
    }

    @Test
    fun packageNames_overLimitIsFlagged() {
        val many = (1..BundleLimits.DEFAULT_MAX_PACKAGES + 1).map { "pkg$it" }
        val bytes = BundleManifestCodec.writeCanonicalBytes(manifestWith(many))
        val res = BundleManifestCodec.parseAndValidate(bytes)

        assertTrue(
            res.issues.any {
                it.path == "runtimeRequirements.packages" &&
                    it.message.contains("Too many")
            },
        )
    }
}
