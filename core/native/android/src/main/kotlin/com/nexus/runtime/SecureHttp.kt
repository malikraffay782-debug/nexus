package com.nexus.runtime

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URISyntaxException
import java.net.URL
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Small, fail-closed HTTP transport for runtime downloads.
 *
 * HttpURLConnection's automatic redirect handling is deliberately not used:
 * it can follow a redirect without giving the caller a chance to reject an
 * HTTPS-to-HTTP downgrade. Every request is instead validated and redirects
 * are resolved here, with a fixed bound on the number of hops.
 */
internal object SecureHttp {
    const val MAX_REDIRECTS = 5

    private val REDIRECT_STATUSES = setOf(301, 302, 303, 307, 308)

    /** A test seam; production uses [defaultOpener]. No network is needed for policy tests. */
    internal fun interface ConnectionOpener {
        fun open(url: URL, connectTimeoutMs: Int, readTimeoutMs: Int): HttpURLConnection
    }

    private val defaultOpener = ConnectionOpener { url, connectTimeoutMs, readTimeoutMs ->
        val connection = url.openConnection() as? HttpURLConnection
            ?: throw IOException("Refusing non-HTTP connection for $url")
        connection.connectTimeout = connectTimeoutMs
        connection.readTimeout = readTimeoutMs
        connection.instanceFollowRedirects = false
        connection.requestMethod = "GET"
        connection.setRequestProperty("User-Agent", "NexusStudio/1.0")
        connection.useCaches = false
        connection
    }

    /**
     * Parse and validate an absolute HTTPS URL before any connection is made.
     * User-info is rejected so URL confusion cannot hide credentials or a
     * different authority from the caller.
     */
    internal fun requireHttps(url: String): URL {
        return try {
            parseHttps(url).toURL()
        } catch (e: SecurityException) {
            throw e
        } catch (e: Exception) {
            throw SecurityException("Invalid HTTPS URL: $url", e)
        }
    }

    private fun parseHttps(url: String): URI {
        val uri = try {
            URI(url)
        } catch (e: URISyntaxException) {
            throw SecurityException("Invalid HTTPS URL: $url", e)
        }
        if (uri.scheme == null || !uri.scheme.equals("https", ignoreCase = true)) {
            throw SecurityException("Refusing non-HTTPS URL: $url")
        }
        if (uri.host.isNullOrBlank()) {
            throw SecurityException("HTTPS URL has no valid host: $url")
        }
        if (uri.userInfo != null) {
            throw SecurityException("HTTPS URL must not contain user-info: $url")
        }
        // toURL also rejects malformed authorities/ports before a connection.
        try {
            uri.toURL()
        } catch (e: Exception) {
            throw SecurityException("Invalid HTTPS URL: $url", e)
        }
        return uri
    }

    /** Resolve one Location header and validate the resulting URL as HTTPS. */
    internal fun resolveRedirect(currentUrl: String, location: String?): String {
        if (location.isNullOrBlank()) {
            throw IOException("Redirect from $currentUrl has no Location header")
        }
        val current = parseHttps(currentUrl)
        val next = try {
            current.resolve(location.trim())
        } catch (e: IllegalArgumentException) {
            throw SecurityException("Invalid redirect from $currentUrl: $location", e)
        }
        // This is intentionally repeated for every hop, including relative
        // redirects whose resolved scheme is still HTTPS.
        parseHttps(next.toString())
        return next.toString()
    }

    /**
     * Execute a GET with manual, bounded redirects. The callback runs only for
     * a final 2xx response and while that response's connection is open.
     */
    internal fun <T> request(
        url: String,
        connectTimeoutMs: Int,
        readTimeoutMs: Int,
        opener: ConnectionOpener? = null,
        block: (HttpURLConnection) -> T
    ): T {
        var currentUrl = requireHttps(url).toString()
        var redirectCount = 0
        val connectionOpener = opener ?: defaultOpener

        while (true) {
            // Validate again at the top of every iteration; this is the final
            // URL check as well as the initial-URL check.
            currentUrl = requireHttps(currentUrl).toString()
            val connection = connectionOpener.open(
                requireHttps(currentUrl),
                connectTimeoutMs,
                readTimeoutMs
            )
            // Do not rely on the opener or the global default to disable this.
            connection.instanceFollowRedirects = false
            // Also validate the URL attached to the actual connection, not
            // just the string used to create it.
            requireHttps(connection.url.toString())
            try {
                val status = connection.responseCode
                if (status in REDIRECT_STATUSES) {
                    if (redirectCount >= MAX_REDIRECTS) {
                        throw IOException("Too many HTTPS redirects for $url (cap $MAX_REDIRECTS)")
                    }
                    val nextUrl = resolveRedirect(currentUrl, connection.getHeaderField("Location"))
                    redirectCount++
                    currentUrl = nextUrl
                    continue
                }
                if (status !in 200..299) {
                    connection.errorStream?.close()
                    throw IOException("HTTP $status for $currentUrl")
                }
                return block(connection)
            } finally {
                connection.disconnect()
            }
        }
    }

    /**
     * Download to a sibling `.part` file, verify its SHA-256, and only then
     * atomically replace [destination]. A failed download never exposes a
     * partially written or hash-mismatching file at [destination].
     */
    internal fun downloadToFile(
        url: String,
        destination: File,
        expectedSha256: String,
        connectTimeoutMs: Int = 30_000,
        readTimeoutMs: Int = 180_000,
        opener: ConnectionOpener? = null
    ) {
        val expected = PackageIntegrity.normalizeSha256(expectedSha256)
            ?: throw SecurityException("Refusing download without a valid SHA-256: ${destination.name}")
        val parent = destination.absoluteFile.parentFile
            ?: throw IOException("Download destination has no parent: $destination")
        if (!parent.isDirectory && !parent.mkdirs() && !parent.isDirectory) {
            throw IOException("Could not create download directory: $parent")
        }
        val temp = File.createTempFile("nexus-download-", ".part", parent)
        var failure: Throwable? = null
        try {
            request(url, connectTimeoutMs, readTimeoutMs, opener) { connection ->
                connection.inputStream.use { input ->
                    FileOutputStream(temp).use { output ->
                        input.copyTo(output)
                        output.fd.sync()
                    }
                }
            }

            val problem = PackageIntegrity.verify(temp, expected)
            if (problem != null) throw SecurityException(problem)

            try {
                Files.move(
                    temp.toPath(),
                    destination.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE
                )
            } catch (e: AtomicMoveNotSupportedException) {
                // Never silently fall back to a non-atomic copy/rename.
                throw IOException("Atomic download replacement is unsupported: $destination", e)
            }
        } catch (t: Throwable) {
            failure = t
            throw t
        } finally {
            try {
                Files.deleteIfExists(temp.toPath())
            } catch (cleanup: Throwable) {
                if (failure == null) throw cleanup
                failure.addSuppressed(cleanup)
            }
        }
    }
}
