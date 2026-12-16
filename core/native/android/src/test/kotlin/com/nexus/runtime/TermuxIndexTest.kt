package com.nexus.runtime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TermuxIndexTest {
    private val index = """
Package: python
Version: 3.14.10-3
Depends: openssl, gdbm, libcrypt, zlib
Filename: pool/main/p/python/python_3.14.10-3_aarch64.deb

Package: openssl
Version: 1:4.1.1
Depends: ca-certificates, openssl3, zlib
Pre-Depends: openssl3
Filename: pool/main/o/openssl/openssl_1:4.1.1_aarch64.deb

Package: libcrypt
Version: 0.2-7
Depends: openssl (>= 1:4.1.1)
Pre-Depends: openssl (>= 1:4.1.1)
Filename: pool/main/libc/libcrypt/libcrypt_0.2-7_aarch64.deb

Package: openssl3
Version: 3.6.5
Depends: ca-certificates, zlib
Filename: pool/main/o/openssl3/openssl3_3.6.5_aarch64.deb

Package: ca-certificates
Version: 1:2026.12.03
Filename: pool/main/c/ca-certificates/ca-certificates_1:2026.12.03_all.deb

Package: gdbm
Depends: readline
Filename: pool/main/g/gdbm/gdbm_1.26-1_aarch64.deb

Package: readline
Depends: libandroid-support | other, virtual-thing
Filename: pool/main/r/readline/readline_8.3.6_aarch64.deb

Package: libandroid-support
Filename: pool/main/liba/libandroid-support/libandroid-support_29-1_aarch64.deb

Package: zlib
Filename: pool/main/z/zlib/zlib_1.4_aarch64.deb
"""

    private fun order(): List<String> =
        TermuxIndex.installOrder(TermuxIndex.parse(index), "python")

    @Test
    fun parsesVersionedAndAlternativeDeps() {
        assertEquals(listOf("openssl"), TermuxIndex.depNames("openssl (>= 1:4.1.1)"))
        assertEquals(listOf("a", "b"), TermuxIndex.depNames("a | x, b (<< 2)"))
    }

    @Test
    fun dependenciesComeBeforeDependents() {
        val o = order()
        fun before(a: String, b: String) = assertTrue("$a before $b in $o", o.indexOf(a) in 0 until o.indexOf(b))
        before("ca-certificates", "openssl3")
        before("openssl3", "openssl")
        before("openssl", "libcrypt")
        before("libcrypt", "python")
        before("readline", "gdbm")
        before("libandroid-support", "readline")
        assertEquals("python", o.last())
    }

    @Test
    fun includesTransitivePackagesOnceAndSkipsVirtual() {
        val o = order()
        assertEquals(o.distinct(), o)
        assertTrue(o.contains("openssl3"))
        assertTrue(o.contains("ca-certificates"))
        assertTrue(!o.contains("virtual-thing"))
    }

    @Test
    fun keepsEpochInFilename() {
        val e = TermuxIndex.parse(index)["openssl"]!!
        assertEquals("pool/main/o/openssl/openssl_1:4.1.1_aarch64.deb", e.filename)
    }
}
