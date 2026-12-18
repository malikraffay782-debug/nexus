package com.nexus.runtime

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CppInstallerTest {
    @Test
    fun rejectsNonzeroDpkgOrCompileResultEvenIfClangWasPresent() {
        assertFalse(cppInstallSucceeded(1, "CPP_OK\nCPP17_COMPILE_FAIL"))
    }

    @Test
    fun rejectsMissingSuccessfulCompileMarker() {
        assertFalse(cppInstallSucceeded(0, "CPP_OK\nclang version 20"))
        assertFalse(cppInstallSucceeded(0, "CPP17_COMPILE_OK"))
    }

    @Test
    fun acceptsOnlySuccessfulInstallAndCxx17Compile() {
        assertTrue(cppInstallSucceeded(0, "CPP_OK\nCPP17_COMPILE_OK"))
    }
}
