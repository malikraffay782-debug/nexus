package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Ordered predicate rule: command matcher -> canned result. */
private typealias Rule = Pair<(String) -> Boolean, ProotExecutor.CommandResult>

/**
 * Pure-JVM tests for PackageManager orchestration: runLockedCmd sequencing,
 * name validation before any runtime call, apt security-option wiring, and
 * error propagation. The runtime is a scripted lambda — no Android, no proot.
 */
class PackageManagerTest {

    /** Records every runLocked call and answers via ordered predicate rules. */
    private class ScriptedRun(
        private val rules: List<Rule>,
        private val fallback: ProotExecutor.CommandResult = ok()
    ) {
        val calls = mutableListOf<Pair<String, Long>>()
        fun asLambda(): (String, Long) -> ProotExecutor.CommandResult = { cmd, timeout ->
            calls += cmd to timeout
            val rule = rules.firstOrNull { it.first(cmd) }
            if (rule != null) rule.second else fallback
        }
        fun cmdContaining(marker: String): String =
            calls.first { it.first.contains(marker) }.first
    }

    companion object {
        private fun ok(stdout: String = "") =
            ProotExecutor.CommandResult(0, stdout, "")

        private fun fail(exit: Int = 1, stderr: String = "") =
            ProotExecutor.CommandResult(exit, "", stderr)

        private const val PROBE_TRUE = "/bin/true"
        private const val PROBE_ECHO = "echo NEXUS_OK"

        /** Standard happy rules: probes succeed; everything else uses fallback. */
        private fun happyRules(): List<Rule> = listOf(
            { c: String -> c.trim() == PROBE_TRUE } to ok(),
            { c: String -> c.trim() == PROBE_ECHO } to ok("NEXUS_OK"),
        )
    }

    // ---------- validation (no runtime call may happen) ----------

    @Test
    fun install_rejectsMalformedNamesBeforeAnyRuntimeCall() {
        val run = ScriptedRun(happyRules())
        val pm = PackageManager(run.asLambda())
        val hostile = listOf(
            "bad name", "x;rm -rf /", "../evil", "-flag", "", ".hidden",
            "a'b", "a`b", "\$(id)", "a&&b", "pkg/../../etc"
        )
        for (name in hostile) {
            val r = pm.install(listOf(name))
            assertFalse("expected rejection for '$name'", r.success)
            assertTrue(r.error.startsWith("Invalid package name"))
        }
        assertTrue("runLocked must never be called", run.calls.isEmpty())
    }

    @Test
    fun install_emptyList_failsFast() {
        val run = ScriptedRun(happyRules())
        val pm = PackageManager(run.asLambda())
        val r = pm.install(emptyList())
        assertFalse(r.success)
        assertEquals("No packages specified", r.error)
        assertTrue(run.calls.isEmpty())
    }

    @Test
    fun remove_and_isInstalled_validateNamesFirst() {
        val run = ScriptedRun(
            happyRules() + listOf(
                { c: String -> c.contains("dpkg-query") } to ok("install ok installed\n"),
                { c: String -> c.contains("pkg uninstall") || c.contains("apt-get remove") } to ok(),
            )
        )
        val pm = PackageManager(run.asLambda())

        assertFalse(pm.isInstalled("bad name"))
        assertFalse(pm.remove("bad;name").success)
        assertTrue("validation must not reach the runtime", run.calls.isEmpty())

        assertTrue(pm.isInstalled("curl"))
        assertTrue(pm.remove("curl").success)
        assertEquals(2, run.calls.size)
    }

    // ---------- sequencing + security wiring ----------

    @Test
    fun install_happyPath_sequencesProbeUpdateInstall_andKeepsHardenedAptFlags() {
        val run = ScriptedRun(happyRules())
        val pm = PackageManager(run.asLambda())

        val r = pm.install(listOf("curl"))
        assertTrue(r.success)

        // Sequencing: probe -> update -> install, with documented timeouts.
        val markers = run.calls.map { it.first }
        assertTrue(markers.any { it.trim() == PROBE_TRUE })
        assertTrue(markers.any { it.trim() == PROBE_ECHO })
        val updateCmd = run.cmdContaining("try_update")
        val installCmd = run.cmdContaining("install -y")
        assertEquals(300L, run.calls.first { it.first.contains("try_update") }.second)
        assertEquals(600L, run.calls.first { it.first.contains("install -y") }.second)
        assertEquals(
            listOf(PROBE_TRUE, PROBE_ECHO),
            run.calls.take(2).map { it.first.trim() }
        )

        // update hardening (focus: no bypass around AptSources / HTTPS-only).
        for (flag in listOf(
            "AllowUnauthenticated=false",
            "AllowInsecureRepositories=false",
            "Acquire::https::Verify-Peer=true",
            "Acquire::https::Verify-Host=true",
            "Acquire::http::AllowRedirect=false",
            "Acquire::https::AllowRedirect=false",
            "APT_CONFIG=/dev/null",
            "Dir::Etc::sourceparts=-",
            "signed-by=",                       // AptSources single pinned keyring
            "https://packages"                  // HTTPS-only sources
        )) {
            assertTrue("update cmd must contain '$flag'", updateCmd.contains(flag))
        }

        // install hardening + shell-quoted, validated name.
        assertTrue(installCmd.contains("AllowUnauthenticated=false"))
        assertTrue(installCmd.contains("Acquire::https::Verify-Peer=true"))
        assertTrue(installCmd.contains("install -y 'curl'"))

        // Output labels surface every stage.
        assertTrue(r.output.contains("runtime probe"))
        assertTrue(r.output.contains("pkg update"))
        assertTrue(r.output.contains("pkg install curl"))
    }

    @Test
    fun install_deduplicatesBeforeBatching() {
        val run = ScriptedRun(happyRules())
        val pm = PackageManager(run.asLambda())
        val r = pm.install(listOf("curl", "curl", "curl"))
        assertTrue(r.success)
        val installCmd = run.cmdContaining("install -y")
        assertTrue(installCmd.contains("install -y 'curl'"))
        assertFalse("duplicate must be deduped", installCmd.contains("'curl' 'curl'"))
    }

    @Test
    fun install_cppMetaFallsBackToAptWhenHostInstallerAbsent() {
        val run = ScriptedRun(happyRules())
        val pm = PackageManager(run.asLambda())  // cppInstaller = null
        val r = pm.install(listOf("clang"))
        assertTrue(r.success)
        assertTrue(run.cmdContaining("install -y").contains("'clang'"))
    }

    // ---------- error propagation (no swallowed failures) ----------

    @Test
    fun install_probeFailure_returnsFailureWithActionableHint() {
        val run = ScriptedRun(
            listOf(
                { c: String -> c.trim() == PROBE_TRUE } to fail(stderr = "exec failed"),
                { c: String -> c.trim() == PROBE_ECHO } to fail(stderr = "echo failed"),
            ),
            fallback = fail(stderr = "everything broken")
        )
        val pm = PackageManager(run.asLambda())
        val r = pm.install(listOf("curl"))
        assertFalse(r.success)
        // Probe stderrs are the surfaced detail (fallback never reached: both
        // probe commands match their own rules).
        assertTrue(r.error.contains("echo failed"))
        assertTrue(r.error.contains("exec failed"))
        assertTrue("hint must be surfaced", r.error.contains("Hint:"))
        assertTrue("apt must never run after probe failure",
            run.calls.none { it.first.contains("try_update") })
    }

    @Test
    fun install_updateFailure_failsWithDetailForAptOnlyPackages() {
        val run = ScriptedRun(
            happyRules() + listOf(
                { c: String -> c.contains("try_update") } to fail(stderr = "E: repository changed"),
            )
        )
        val pm = PackageManager(run.asLambda())
        val r = pm.install(listOf("curl"))
        assertFalse(r.success)
        assertTrue(r.error.contains("E: repository changed"))
        assertTrue(r.error.contains("Hint: apt https broken"))
        assertTrue("install must not run after update failure",
            run.calls.none { it.first.contains("install -y") })
    }

    @Test
    fun install_updateFailure_pythonOnly_succeedsViaOfflineFallback() {
        val run = ScriptedRun(
            listOf(
                { c: String -> c.trim() == PROBE_TRUE } to ok(),
                { c: String -> c.trim() == PROBE_ECHO } to ok("NEXUS_OK"),
                { c: String -> c.contains("try_update") } to fail(stderr = "E: https dead"),
            ),
            fallback = ok("PYTHON_OK\nPython 3.12")  // offline script path
        )
        val pm = PackageManager(run.asLambda())
        val r = pm.install(listOf("python"))
        assertTrue("python-only must succeed via offline fallback", r.success)
        assertTrue(r.output.contains("offline python install"))
    }

    @Test
    fun install_batchFailure_surfacesPackageError() {
        val run = ScriptedRun(
            happyRules() + listOf(
                { c: String -> c.contains("try_update") } to ok(),
                { c: String -> c.contains("install -y") } to
                    fail(exit = 100, stderr = "E: Unable to locate package zzz"),
            )
        )
        val pm = PackageManager(run.asLambda())
        val r = pm.install(listOf("zzz"))
        assertFalse(r.success)
        assertTrue(r.error.contains("E: Unable to locate package zzz"))
        assertTrue(r.output.contains("pkg install zzz"))
    }

    @Test
    fun update_mapsExitCodeAndSurfacesStderr() {
        val good = ScriptedRun(
            happyRules() + listOf({ c: String -> c.contains("try_update") } to ok())
        )
        assertTrue(PackageManager(good.asLambda()).update().success)

        val bad = ScriptedRun(
            happyRules() + listOf({ c: String -> c.contains("try_update") } to fail(stderr = "net down"))
        )
        val r = PackageManager(bad.asLambda()).update()
        assertFalse(r.success)
        assertEquals("net down", r.error)
    }
}
