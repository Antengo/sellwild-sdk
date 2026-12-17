package com.sellwild.sdk

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

// MARK: - Data Models

data class SellwildPhoto(
    val url: String,
    val thumbUrl: String,
    val background: String? = null,
)

data class SellwildUser(
    val id: String,
    val firstName: String,
    val lastName: String,
    val username: String,
    val membershipType: String,
    val trustLevel: String,
)

data class SellwildListing(
    val id: String,
    val status: String,
    val title: String,
    val text: String? = null,
    val url: String? = null,
    val categoryId: String? = null,
    val currency: String? = null,
    val price: String? = null,
    val strikePrice: String? = null,
    val hasPhoto: Boolean = false,
    val photos: List<SellwildPhoto> = emptyList(),
    val createdDate: String? = null,
    val shippable: String? = null,
    val dataSourceId: String? = null,
    val user: SellwildUser? = null,
    val distance: Double? = null,
    /** Off-platform destination ("remote_url" on the cache payload). */
    val remoteUrl: String? = null,
    /**
     * A place as "City, ST" (`locationText` on local car and slice files).
     * Feed cards show it on the price line for local cars.
     */
    val locationText: String? = null,
) {
    val displayPrice: String?
        get() {
            val value = price?.toDoubleOrNull() ?: return null
            return if (value > 0) String.format("%.0f", value) else null
        }

    val primaryPhotoUrl: String?
        get() = photos.firstOrNull()?.url

    /**
     * The URL a listing card should open when tapped, the same as the web
     * widget's `listingUrl()` (spec/FEED-PARITY.md section 5) for a feed with
     * no test:
     *
     * 1. [url]: a car dealer link tagged with [partnerCode], a sports shop
     *    link through the click tracker, any other link with `?tag={bhTag}`
     *    when [bhTag] is set
     * 2. [remoteUrl] when `dataSourceId == "31"` (off-platform partner link)
     * 3. `https://sellwild.com/product/{id}?p={partner}&utm_source={partner}&sw=...` fallback
     *
     * A link that is not http(s) gives the product page instead. Null only
     * for a listing with no id and no link. [SellwildFeedView] adds the
     * feed's own tag and the reader id; see [SellwildFeedView.urlFor].
     */
    fun tapUrl(partnerCode: String?, bhTag: String? = null): String? {
        if (id.isEmpty() && url.isNullOrEmpty() && !(dataSourceId == "31" && !remoteUrl.isNullOrEmpty())) return null
        val partner = if (!partnerCode.isNullOrEmpty()) partnerCode else "sellwild"
        return SellwildListingLinks.listingUrl(SellwildListingLinks.inputOf(this), null, partner, bhTag, null).url
    }
}

data class SellwildListingsResponse(
    val listings: List<SellwildListing>,
    val config: Map<String, Any>,
    val widgetCacheVersionId: String?,
)

// MARK: - API Client

class SellwildAPIClient(private val context: Context) {

    private val listingCache = java.util.concurrent.ConcurrentHashMap<String, SellwildListingsResponse>()

    /**
     * GET the listings feed. A failed fetch (no answer, a non-2xx status, or
     * a body that is not JSON) is tried once more after 1 s, asking every
     * cache for a fresh copy (spec/FEED-PARITY.md section 8).
     */
    suspend fun fetchListings(config: SellwildConfig): Result<SellwildListingsResponse> {
        val listingsUrl = config.effectiveListingsUrl
        listingCache[listingsUrl]?.let { return Result.success(it) }
        return fetchPrimaryListings(SellwildHttpFetcher, listingsUrl, ::seedGeoFromHeaders).onSuccess {
            listingCache[listingsUrl] = it
        }
    }

    /**
     * GET a state-keyed secondary listings cache and reuse the primary listing
     * parser. The payload shape is identical to the primary feed (`result.rs`),
     * so the same parser applies. A non-200 (e.g. a 404 for a state with no
     * data) resolves to [Result.failure] — the caller treats that as a skip and
     * renders the primary feed unchanged.
     */
    suspend fun fetchCacheListings(url: String): Result<List<SellwildListing>> =
        when (val fetched = SellwildHttpFetcher.fetch(url, CACHE_TIMEOUT_MS, false)) {
            is SellwildFetch.Body -> SellwildListingParser.parse(fetched.text)?.let { Result.success(it.listings) }
                ?: Result.failure(SellwildException("Listings from $url are not JSON"))
            is SellwildFetch.Http -> Result.failure(SellwildException("HTTP ${fetched.status} from $url"))
            else -> Result.failure(SellwildException("No answer from $url"))
        }

    fun clearCache() = listingCache.clear()

    internal companion object {
        const val PRIMARY_TIMEOUT_MS = 15_000L
        const val CACHE_TIMEOUT_MS = 10_000L
        const val RETRY_DELAY_MS = 1_000L

        /**
         * The primary feed fetch with its one retry. Pure apart from [fetcher]
         * and [delayMs], so it is unit-tested. [onHeaders] gets the answered
         * fetch's headers (the CloudFront viewer geo).
         */
        suspend fun fetchPrimaryListings(
            fetcher: SellwildFetcher,
            url: String,
            onHeaders: (Map<String, String>) -> Unit = {},
            delayMs: suspend (Long) -> Unit = { kotlinx.coroutines.delay(it) },
        ): Result<SellwildListingsResponse> {
            var failure = "No answer from $url"
            for (attempt in 0..1) {
                if (attempt == 1) delayMs(RETRY_DELAY_MS)
                when (val fetched = fetcher.fetch(url, PRIMARY_TIMEOUT_MS, attempt == 1)) {
                    is SellwildFetch.Body -> {
                        runCatching { onHeaders(fetched.headers) }
                        SellwildListingParser.parse(fetched.text)?.let { return Result.success(it) }
                        failure = "Listings from $url are not JSON"
                    }
                    is SellwildFetch.Http -> {
                        failure = "HTTP ${fetched.status} from $url"
                        // A 4xx is a settled answer: the web retries only no answer, a 5xx or a body that is not JSON.
                        if (!isRetryableStatus(fetched.status)) break
                    }
                    is SellwildFetch.Timeout -> failure = "Timed out loading $url"
                    is SellwildFetch.Network -> failure = "No answer from $url"
                }
            }
            return Result.failure(SellwildException(failure))
        }

        /** Whether an HTTP error is worth the one retry (spec 8.1, web isServerTrouble): a 5xx only. */
        fun isRetryableStatus(status: Int): Boolean = status in 500..599

        /** Whether a fetch is worth the one retry (spec 8.1, web isRetryableFeedMiss). */
        fun isRetryable(fetched: SellwildFetch): Boolean = when (fetched) {
            is SellwildFetch.Body -> SellwildListingParser.parse(fetched.text) == null
            is SellwildFetch.Http -> isRetryableStatus(fetched.status)
            SellwildFetch.Network, SellwildFetch.Timeout -> true
        }

        /** Seed the geo store from the CloudFront viewer headers of a listings answer. */
        fun seedGeoFromHeaders(headers: Map<String, String>) {
            seedGeoFromCloudFrontIfEmpty(
                headers["cloudfront-viewer-country-region"],
                headers["cloudfront-viewer-country"],
            )
        }

        /**
         * Seed [SellwildGeoStore] region + country from the CloudFront viewer
         * headers when not already set, then re-emit so `device.geo` reaches the
         * auction. `applyGlobalOrtb()` runs only at bootstrap + [SellwildPrebidMobile.setGeo]
         * (not per-auction), so a bare store write would never make it into a
         * request — setGeo persists AND re-emits. Never overwrites a partner-supplied
         * or previously-seeded value. Country is restricted to a North America
         * alpha-2 → alpha-3 map (oRTB wants alpha-3); anything outside NA is skipped.
         */
        private fun seedGeoFromCloudFrontIfEmpty(region: String?, countryAlpha2: String?) {
            var geo = SellwildGeoStore.current ?: SellwildGeo()
            var changed = false

            val r = region?.trim()?.takeIf { it.isNotEmpty() }
            if (geo.state.isNullOrEmpty() && r != null) {
                geo = geo.copy(state = r)
                changed = true
            }

            val alpha3 = countryAlpha2?.trim()?.takeIf { it.isNotEmpty() }
                ?.let { SellwildGeo.northAmericaAlpha3(it) }
            if (geo.country.isNullOrEmpty() && alpha3 != null) {
                geo = geo.copy(country = alpha3)
                changed = true
            }

            if (!changed) return
            SellwildPrebidMobile.setGeo(geo)
        }
    }
}

/** The listings feed's JSON (`{result: {rs, config}}`, or `{rs}`) as listings. Pure. */
internal object SellwildListingParser {

    /** The response, or null when [json] is not a JSON object. A listing that is not an object is skipped. */
    fun parse(json: String): SellwildListingsResponse? {
        val root = runCatching { JSONObject(json) }.getOrNull() ?: return null
        return parse(root)
    }

    fun parse(root: JSONObject): SellwildListingsResponse {
        val result = root.optJSONObject("result") ?: root
        val rs = result.optJSONArray("rs") ?: JSONArray()
        val config = result.optJSONObject("config")?.toMap() ?: emptyMap()
        val versionId = result.optString("widgetCacheVersionId").ifEmpty { null }
        return SellwildListingsResponse(listings(rs), config, versionId)
    }

    fun listings(rs: JSONArray): List<SellwildListing> =
        (0 until rs.length()).mapNotNull { i -> rs.optJSONObject(i)?.let { parseListing(it) } }

    fun parseListing(json: JSONObject): SellwildListing {
        val photosArray = json.optJSONArray("photos") ?: JSONArray()
        val photos = (0 until photosArray.length()).mapNotNull { i ->
            val p = photosArray.optJSONObject(i) ?: return@mapNotNull null
            SellwildPhoto(
                url = p.optString("url"),
                thumbUrl = p.optString("thumbUrl"),
                background = p.optString("background").ifEmpty { null },
            )
        }

        val userJson = json.optJSONObject("user")
        val user = userJson?.let {
            SellwildUser(
                id = it.optString("id"),
                firstName = it.optString("firstName"),
                lastName = it.optString("lastName"),
                username = it.optString("username"),
                membershipType = it.optString("membershipType"),
                trustLevel = it.optString("trustLevel"),
            )
        }

        return SellwildListing(
            id = json.optString("id"),
            status = json.optString("status"),
            title = json.optString("title"),
            text = json.optString("text").ifEmpty { null },
            url = json.optString("url").ifEmpty { null },
            categoryId = json.optString("categoryId").ifEmpty { null },
            currency = json.optString("currency").ifEmpty { null },
            price = json.optString("price").ifEmpty { null },
            strikePrice = json.optString("strikePrice").ifEmpty { null },
            hasPhoto = json.optBoolean("has_photo"),
            photos = photos,
            createdDate = json.optString("createdDate").ifEmpty { null },
            shippable = json.optString("shippable").ifEmpty { null },
            dataSourceId = json.optString("dataSourceId").ifEmpty { null },
            user = user,
            remoteUrl = json.optString("remote_url").ifEmpty { null },
            locationText = (json.opt("locationText") as? String)?.trim()?.ifEmpty { null },
        )
    }

    private fun JSONObject.toMap(): Map<String, Any> {
        val map = mutableMapOf<String, Any>()
        keys().forEach { key -> map[key] = get(key) }
        return map
    }
}

// MARK: - Event Analytics

data class SellwildEvent(
    val event: String,
    val action: String? = null,
    val label: String? = null,
    /**
     * Free-form passthrough bag that lands in BigQuery. The queue stamps
     * `platform` + `sdkVersion` here at flush time; any caller-supplied keys are
     * preserved.
     */
    val attributes: Map<String, Any?>? = null,
    val uid: String,
    val createdTime: Long = System.currentTimeMillis(),
)

class SellwildEventQueue(context: Context) {

    private val prefs: SharedPreferences = context.getSharedPreferences("sellwild_sdk", Context.MODE_PRIVATE)
    private val eventsUrl = "https://events.sellwild.com/events/queue"
    private val queue = mutableListOf<SellwildEvent>()
    // Pending delayed re-flush after a failed POST (guarded by `queue`).
    private var retryJob: Job? = null

    /**
     * Analytics kill switch. Defaults on; [SellwildAdView] sets this from the
     * resolved remote config (EVENTS_ENABLED) so events can be stopped via CMS
     * without an app release. When off, [track] is a no-op.
     */
    @Volatile
    var enabled: Boolean = true

    /**
     * Partner attribution. Set from the resolved config (CODE / partnerCode) so
     * every event carries `attributes.code` — the events pipeline keys the
     * partner off that field. When absent, the server stamps the partner as
     * "Invalid", so this must be populated before any emit.
     */
    @Volatile
    var partnerCode: String? = null

    /**
     * The reader id (`_sw_uid`): a lower-case UUID v4 kept in app storage for
     * good. An id stored upper-case by an older SDK is lower-cased and written
     * back, so the feed's slice picks and the web widget hash the same id
     * (spec/FEED-PARITY.md words 1). Storage that cannot be read or written
     * gives an id for this run only ([storedUid] is then null).
     */
    val uid: String by lazy { readUid() ?: UUID.randomUUID().toString() }

    /** [uid] when it is kept in storage, else null: the slices keep no place for a reader with none. */
    @Volatile
    internal var storedUid: String? = null
        private set

    private fun readUid(): String? = try {
        val stored = prefs.getString(UID_KEY, null)
        val id = normalizeUid(stored) ?: UUID.randomUUID().toString()
        if (id != stored) prefs.edit().putString(UID_KEY, id).apply()
        storedUid = id
        id
    } catch (_: Throwable) {
        null
    }

    fun push(event: String, action: String? = null, label: String? = null) =
        push(event, action, label, null)

    /** Queue one event with an attributes bag (string values; empty ones are left out). */
    fun push(event: String, action: String?, label: String?, attributes: Map<String, String>?) {
        val attrs = attributes?.filterValues { it.isNotEmpty() }?.takeIf { it.isNotEmpty() }
        // track() pushes on the caller (main) thread while flush() drains on an
        // IO coroutine — guard the shared list so concurrent ad callbacks can't
        // trigger a ConcurrentModificationException / drop events.
        synchronized(queue) {
            queue.add(SellwildEvent(event = event, action = action, label = label, attributes = attrs, uid = uid))
            trimLocked()
        }
    }

    /** Put a failed batch back at the head of the queue (oldest first). */
    private fun requeue(batch: List<SellwildEvent>) {
        synchronized(queue) {
            queue.addAll(0, batch)
            trimLocked()
        }
    }

    // Drop oldest so a persistently-failing endpoint can't grow unbounded
    // (in-memory only; matches the iOS / web cap). Caller holds `queue`.
    private fun trimLocked() {
        if (queue.size > MAX_QUEUE) queue.subList(0, queue.size - MAX_QUEUE).clear()
    }

    /** Re-flush after [RETRY_DELAY_MS] so an outage recovers without a new event. */
    private fun scheduleRetry() {
        synchronized(queue) {
            if (retryJob?.isActive == true) return
            retryJob = scope.launch {
                delay(RETRY_DELAY_MS)
                // Clear first so a failure of THIS flush can schedule the next retry.
                synchronized(queue) { retryJob = null }
                flush()
            }
        }
    }

    suspend fun flush(): Unit = withContext(Dispatchers.IO) {
        // At most MAX_BATCH per POST: after an outage the queue can hold up to
        // MAX_QUEUE re-queued events, and one oversized body rejected with a 4xx
        // would drop them all. The rest go out in follow-up POSTs below.
        val batch = synchronized(queue) {
            val head = queue.subList(0, minOf(queue.size, MAX_BATCH))
            val snapshot = head.toList()
            head.clear()
            snapshot
        }
        if (batch.isEmpty()) return@withContext

        // Retry on transport failure or a retryable status (see [isRetryableStatus]).
        // Stays false for a failure BEFORE the POST (e.g. JSON build) so a poison
        // batch is dropped instead of retried forever.
        var retry = false
        runCatching {
            val json = JSONArray().apply {
                batch.forEach { e ->
                    put(JSONObject().apply {
                        put("event", e.event)
                        e.action?.let { put("action", it) }
                        e.label?.let { put("label", it) }
                        put("uid", e.uid)
                        put("createdTime", e.createdTime)
                        // Stamp the analytics attributes bag ONCE. The events
                        // pipeline reads `attributes.code` for partner attribution
                        // (absent ⇒ the row lands as "Invalid") and `attributes.type`
                        // for the ios/android discriminator (the events view does
                        // JSON_EXTRACT(attributes,'type') → the `type` column);
                        // `sdkVersion` rides along for an installed-base census.
                        // Caller-supplied keys are preserved.
                        put(
                            "attributes",
                            JSONObject().apply {
                                e.attributes?.forEach { (k, v) -> put(k, v) }
                                put("type", "android")
                                put("sdkVersion", SellwildSDK.SDK_VERSION)
                                partnerCode?.takeIf { it.isNotEmpty() }?.let { put("code", it) }
                            },
                        )
                    })
                }
            }

            val conn = URL(eventsUrl).openConnection() as HttpURLConnection
            conn.requestMethod = "POST"
            conn.setRequestProperty("Content-Type", "application/json")
            // Persistent connection: keep the socket alive so HttpURLConnection's
            // pool can reuse it for the next flush instead of a fresh TCP+TLS
            // handshake per batch. events.sellwild.com is fronted by an ALB whose
            // cost scales with NewConnectionCount — one connection per POST was
            // ~1 new connection per request. Reuse drops that toward ~0.
            conn.setRequestProperty("Connection", "keep-alive")
            conn.connectTimeout = 10_000
            conn.readTimeout = 15_000
            conn.doOutput = true
            retry = true  // from here on a throw is a network failure
            OutputStreamWriter(conn.outputStream).use { it.write(json.toString()) }
            // Fully drain + close the response stream. This is what actually
            // returns the socket to the keep-alive pool — reading only
            // `responseCode` leaves the body unread and the connection is dropped
            // (no reuse). Never call disconnect(): that evicts the pooled socket
            // and defeats the whole point.
            val code = conn.responseCode
            retry = isRetryableStatus(code)
            (if (code in 200..299) conn.inputStream else conn.errorStream)
                ?.use { it.readBytes() }
        }
        if (retry) {
            requeue(batch)
            scheduleRetry()
        } else if (synchronized(queue) { queue.isNotEmpty() }) {
            flush() // drain the remainder, one bounded batch at a time
        }
    }

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    /**
     * Fire-and-forget: queue one event and flush immediately. Mirrors iOS
     * `SellwildAPIClient.sendEvent` — call sites don't need their own scope.
     */
    fun track(event: String, action: String? = null, label: String? = null) =
        track(event, action, label, null)

    /**
     * [track] with an attributes bag: string values, sent under `attributes`
     * next to the `type` / `sdkVersion` / `code` the queue stamps (empty
     * values are left out).
     */
    fun track(event: String, action: String?, label: String?, attributes: Map<String, String>?) {
        if (!enabled) return
        push(event, action, label, attributes)
        scope.launch { flush() }
    }

    companion object {
        private const val UID_KEY = "_sw_uid"
        private const val MAX_QUEUE = 1000
        private const val MAX_BATCH = 100 // matches iOS maxEventBatch
        private const val RETRY_DELAY_MS = 10_000L

        /**
         * Whether a batch that got HTTP [code] should be re-queued: any non-2xx
         * except 4xx, which is a permanent rejection (dropped) — other than
         * 408 Request Timeout / 429 Too Many Requests, which are transient.
         */
        internal fun isRetryableStatus(code: Int): Boolean =
            code !in 200..299 && (code !in 400..499 || code == 408 || code == 429)

        /** A stored reader id as kept: trimmed and lower-cased, or null when there is none. */
        internal fun normalizeUid(stored: String?): String? =
            stored?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }

        @Volatile private var instance: SellwildEventQueue? = null

        /** Process-wide queue, keyed to the application context. */
        fun shared(context: Context): SellwildEventQueue =
            instance ?: synchronized(this) {
                instance ?: SellwildEventQueue(context.applicationContext).also { instance = it }
            }
    }
}

// MARK: - Analytics kill switch

/**
 * Resolves the analytics kill switch from remote config. Events are enabled
 * unless the CMS explicitly disables them (EVENTS_ENABLED = false / "false" /
 * 0). An absent key leaves events ON so analytics are never silently dropped.
 */
object SellwildEvents {
    fun isEnabled(remoteJson: String?): Boolean {
        val obj = remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return true
        if (!obj.has("EVENTS_ENABLED")) return true
        return when (val v = obj.opt("EVENTS_ENABLED")) {
            is Boolean -> v
            is Number -> v.toInt() != 0
            is String -> v.trim().lowercase() !in setOf("false", "0", "no", "off")
            else -> true
        }
    }
}

// MARK: - Exceptions

class SellwildException(message: String, cause: Throwable? = null) : Exception(message, cause)
