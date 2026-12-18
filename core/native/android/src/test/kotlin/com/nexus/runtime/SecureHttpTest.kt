package com.nexus.runtime

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SecureHttpTest {
    private companion object {
        /** sha256("nexus") and sha256("tampered"). */
        const val NEXUS_SHA = "f5cfcb570b7edac2ed16e1a025d50155d6148de7397f4068790cdfc142300070"
    }

    private class FakeConnection(
        requestUrl: URL,
        private val status: Int,
        private val body: ByteArray = ByteArray(0),
        private val location: String? = null,
        private val inputFailure: IOException? = null
    ) : HttpURLConnection(requestUrl) {
        val requestUrl: String get() = url.toString()

        override fun disconnect() = Unit
        override fun usingProxy(): Boolean = false
        override fun connect() = Unit
        override fun getResponseCode(): Int = status

        override fun getHeaderField(name: String): String? =
            if (name.equals("Location", ignoreCase = true)) location else null

        override fun getInputStream(): InputStream {
            inputFailure?.let { throw it }
            return ByteArrayInputStream(body)
        }
    }

    private fun expectFailure(block: () -> Unit): Throwable {
        try {
            block()
        } catch (t: Throwable) {
            return t
        }
        throw AssertionError("Expected operation to fail")
    }

    private fun tempDir(): File =
        File.createTempFile("nexus-secure-http", "").let {
            check(it.delete() && it.mkdir())
            it.deleteOnExit()
            it
        }

    private fun assertNoPartFiles(dir: File) {
        assertTrue(
            "temporary .part file was left behind",
            dir.listFiles().orEmpty().none { it.name.endsWith(".part") }
        )
    }

    @Test
    fun rejectsInitialNonHttpsUrls() {
        expectFailure { SecureHttp.requireHttps("http://example.test/package.deb") }
        expectFailure { SecureHttp.requireHttps("file:///tmp/package.deb") }
        assertEquals(
            "https://example.test/package.deb",
            SecureHttp.requireHttps("https://example.test/package.deb").toString()
        )
    }

    @Test
    fun httpsToHttpRedirectIsRejectedBeforeNextConnection() {
        val started = mutableListOf<String>()
        val opener = SecureHttp.ConnectionOpener { url, _, _ ->
            started += url.toString()
            FakeConnection(
                url,
                302,
                location = "http://insecure.example/package.deb"
            )
        }

        expectFailure {
            SecureHttp.request("https://start.example/package.deb", 10, 10, opener) {
                it.inputStream.use { input -> input.readBytes() }
            }
        }
        assertEquals(listOf("https://start.example/package.deb"), started)
    }

    @Test
    fun relativeHttpsRedirectIsFollowedManually() {
        val started = mutableListOf<String>()
        val responses = mapOf(
            "https://start.example/packages/Packages.gz" to
                FakeConnection(
                    URL("https://start.example/packages/Packages.gz"),
                    302,
                    location = "/final/Packages.gz"
                ),
            "https://start.example/final/Packages.gz" to
                FakeConnection(
                    URL("https://start.example/final/Packages.gz"),
                    200,
                    "index".toByteArray()
                )
        )
        val opener = SecureHttp.ConnectionOpener { url, _, _ ->
            started += url.toString()
            responses[url.toString()] ?: throw IOException("Unexpected URL $url")
        }

        val result = SecureHttp.request(
            "https://start.example/packages/Packages.gz",
            10,
            10,
            opener
        ) { it.inputStream.use { input -> input.readBytes().decodeToString() } }
        assertEquals("index", result)
        assertEquals(
            listOf(
                "https://start.example/packages/Packages.gz",
                "https://start.example/final/Packages.gz"
            ),
            started
        )
    }

    @Test
    fun redirectLoopStopsAtBoundedHopCap() {
        var opened = 0
        val opener = SecureHttp.ConnectionOpener { url, _, _ ->
            opened++
            FakeConnection(url, 302, location = "/loop")
        }

        expectFailure {
            SecureHttp.request("https://start.example/loop", 10, 10, opener) {
                it.inputStream.use { input -> input.readBytes() }
            }
        }
        assertEquals(SecureHttp.MAX_REDIRECTS + 1, opened)
    }

    @Test
    fun verifiedDownloadMovesPartAtomically() {
        val dir = tempDir()
        val destination = File(dir, "python.deb")
        val url = "https://download.example/python.deb"
        val opener = SecureHttp.ConnectionOpener { requestUrl, _, _ ->
            FakeConnection(requestUrl, 200, "nexus".toByteArray())
        }

        SecureHttp.downloadToFile(url, destination, NEXUS_SHA, opener = opener)

        assertEquals("nexus", destination.readText())
        assertNoPartFiles(dir)
        dir.deleteRecursively()
    }

    @Test
    fun hashMismatchDeletesPartAndDoesNotReplaceDestination() {
        val dir = tempDir()
        val destination = File(dir, "python.deb").apply { writeText("previous-good-file") }
        val opener = SecureHttp.ConnectionOpener { url, _, _ ->
            FakeConnection(url, 200, "tampered".toByteArray())
        }

        expectFailure {
            SecureHttp.downloadToFile(
                "https://download.example/python.deb",
                destination,
                NEXUS_SHA,
                opener = opener
            )
        }

        assertEquals("previous-good-file", destination.readText())
        assertNoPartFiles(dir)
        dir.deleteRecursively()
    }

    @Test
    fun streamErrorDeletesPartAndLeavesNoDestination() {
        val dir = tempDir()
        val destination = File(dir, "python.deb")
        val opener = SecureHttp.ConnectionOpener { url, _, _ ->
            FakeConnection(url, 200, inputFailure = IOException("connection reset"))
        }

        expectFailure {
            SecureHttp.downloadToFile(
                "https://download.example/python.deb",
                destination,
                NEXUS_SHA,
                opener = opener
            )
        }

        assertFalse(destination.exists())
        assertNoPartFiles(dir)
        dir.deleteRecursively()
    }

    @Test
    fun malformedExpectedHashFailsBeforeNetwork() {
        var opened = 0
        val opener = SecureHttp.ConnectionOpener { url, _, _ ->
            opened++
            FakeConnection(url, 200, "nexus".toByteArray())
        }
        val dir = tempDir()

        expectFailure {
            SecureHttp.downloadToFile(
                "https://download.example/python.deb",
                File(dir, "python.deb"),
                "not-a-sha256",
                opener = opener
            )
        }
        assertEquals(0, opened)
        assertNoPartFiles(dir)
        dir.deleteRecursively()
    }
}
