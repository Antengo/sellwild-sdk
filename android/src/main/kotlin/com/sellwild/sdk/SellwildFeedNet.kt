package com.sellwild.sdk

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.atomic.AtomicReference

/** What one GET gave: a 2xx body, another status, no answer, or no answer in time. */
internal sealed class SellwildFetch {
    /** A 2xx body. [headers] holds the response headers the feed reads (lower-case names). */
    data class Body(val text: String, val headers: Map<String, String> = emptyMap()) : SellwildFetch()
    data class Http(val status: Int) : SellwildFetch()

    /** No answer: [error] says why (DNS, offline, TLS, a URL that is not http(s), ...). */
    data class Network(val error: Throwable? = null) : SellwildFetch()
    object Timeout : SellwildFetch()
}

/** One GET with its own deadline. [noCache] asks every cache on the way for a fresh copy. Never throws. */
internal fun interface SellwildFetcher {
    suspend fun fetch(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch
}

/**
 * The real [SellwildFetcher]: HttpURLConnection on an IO thread. The deadline
 * is the caller's: past it the call returns [SellwildFetch.Timeout] at once.
 * A call that is over before its answer (that, or a load that was replaced)
 * drops its connection, so nothing more is downloaded for it.
 */
@Suppress("InjectDispatcher") // the default; tests and the API client pass their own through on()
internal object SellwildHttpFetcher : HttpFetcher(Dispatchers.IO) {
    /** The same fetcher running its GETs on [dispatcher] (tests run them in place). */
    fun on(dispatcher: CoroutineDispatcher): SellwildFetcher = HttpFetcher(dispatcher)
}

/** [SellwildHttpFetcher] on any dispatcher. */
internal open class HttpFetcher(dispatcher: CoroutineDispatcher) : SellwildFetcher {

    private val io = CoroutineScope(SupervisorJob() + dispatcher)

    override suspend fun fetch(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch {
        val open = AtomicReference<HttpURLConnection>()
        val call = io.async { blockingGet(url, timeoutMs, noCache, open) }
        try {
            return withTimeoutOrNull(timeoutMs) { call.await() } ?: SellwildFetch.Timeout
        } finally {
            if (!call.isCompleted) {
                call.cancel()
                io.launch { drop(open.get()) }
            }
        }
    }

    /** Ends a GET nobody waits for. It has no answer left to give, so one that does not close well changes nothing. */
    private fun drop(connection: HttpURLConnection?) {
        runCatching { connection?.disconnect() }
    }

    @Suppress("SwallowedException") // a socket timeout is the Timeout answer, which the caller reports
    private fun blockingGet(
        url: String,
        timeoutMs: Long,
        noCache: Boolean,
        open: AtomicReference<HttpURLConnection>,
    ): SellwildFetch = try {
        val connection = URL(url).openConnection() as HttpURLConnection
        open.set(connection)
        connection.requestMethod = "GET"
        connection.connectTimeout = timeoutMs.toInt()
        connection.readTimeout = timeoutMs.toInt()
        connection.setRequestProperty("Accept", "application/json")
        if (noCache) {
            connection.useCaches = false
            connection.setRequestProperty("Cache-Control", "no-cache")
        }
        val status = connection.responseCode
        if (status in HTTP_OK) {
            val stream = connection.inputStream
            // try/finally, not use(): the same close, with no branch that a read failure alone reaches.
            val text = try {
                String(stream.readBytes(), Charsets.UTF_8)
            } finally {
                stream.close()
            }
            SellwildFetch.Body(text, headersOf(connection))
        } else {
            // Drain the error body so the socket goes back to the pool. The answer is the
            // status either way, and the caller reports it; a drain that fails changes nothing.
            runCatching { connection.errorStream?.use { it.readBytes() } }
            SellwildFetch.Http(status)
        }
    } catch (_: java.net.SocketTimeoutException) {
        // The deadline passed: a Timeout carries no error.
        SellwildFetch.Timeout
    } catch (e: Exception) {
        // Handed to the caller, which reports it with its own code (listings.fetch.network, ...).
        SellwildFetch.Network(e)
    } catch (e: OutOfMemoryError) {
        // The whole body is read into memory. One that does not fit is a fetch with no answer,
        // not a crash: an Error thrown here would reach the main thread.
        SellwildFetch.Network(e)
    }

    /** The response headers the feed reads, by lower-case name. */
    private fun headersOf(connection: HttpURLConnection): Map<String, String> =
        HEADERS.mapNotNull { name -> connection.getHeaderField(name)?.let { name.lowercase() to it } }.toMap()

    private companion object {
        @JvmField
        val HTTP_OK = 200..299

        /** The response headers the feed reads (the CloudFront viewer geo). */
        @JvmField
        val HEADERS = listOf("CloudFront-Viewer-Country-Region", "CloudFront-Viewer-Country")
    }
}
