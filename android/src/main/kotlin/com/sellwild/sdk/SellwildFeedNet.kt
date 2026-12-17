package com.sellwild.sdk

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.withTimeoutOrNull
import java.net.HttpURLConnection
import java.net.URL

/** What one GET gave: a 2xx body, another status, no answer, or no answer in time. */
internal sealed class SellwildFetch {
    /** A 2xx body. [headers] holds the response headers the feed reads (lower-case names). */
    data class Body(val text: String, val headers: Map<String, String> = emptyMap()) : SellwildFetch()
    data class Http(val status: Int) : SellwildFetch()
    object Network : SellwildFetch()
    object Timeout : SellwildFetch()
}

/** One GET with its own deadline. [noCache] asks every cache on the way for a fresh copy. Never throws. */
internal fun interface SellwildFetcher {
    suspend fun fetch(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch
}

/**
 * The real [SellwildFetcher]: HttpURLConnection on an IO thread. The deadline
 * is the caller's: past it the call returns [SellwildFetch.Timeout] at once,
 * and the connection's own timeouts end the blocked thread soon after.
 */
internal object SellwildHttpFetcher : SellwildFetcher {

    /** The response headers the feed reads (the CloudFront viewer geo). */
    private val HEADERS = listOf("CloudFront-Viewer-Country-Region", "CloudFront-Viewer-Country")

    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override suspend fun fetch(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch {
        val call = io.async { blockingGet(url, timeoutMs, noCache) }
        val result = withTimeoutOrNull(timeoutMs) { call.await() }
        if (result == null) call.cancel()
        return result ?: SellwildFetch.Timeout
    }

    private fun blockingGet(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch = try {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.requestMethod = "GET"
        connection.connectTimeout = timeoutMs.toInt()
        connection.readTimeout = timeoutMs.toInt()
        connection.setRequestProperty("Accept", "application/json")
        if (noCache) {
            connection.useCaches = false
            connection.setRequestProperty("Cache-Control", "no-cache")
        }
        val status = connection.responseCode
        if (status !in 200..299) {
            runCatching { connection.errorStream?.use { it.readBytes() } }
            SellwildFetch.Http(status)
        } else {
            val headers = HashMap<String, String>()
            for (name in HEADERS) connection.getHeaderField(name)?.let { headers[name.lowercase()] = it }
            SellwildFetch.Body(connection.inputStream.bufferedReader().use { it.readText() }, headers)
        }
    } catch (_: java.net.SocketTimeoutException) {
        SellwildFetch.Timeout
    } catch (_: Throwable) {
        SellwildFetch.Network
    }
}
