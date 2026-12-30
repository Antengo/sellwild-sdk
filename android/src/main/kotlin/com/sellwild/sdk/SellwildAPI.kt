package com.sellwild.sdk

import android.content.Context
import android.content.SharedPreferences
import com.sellwild.sdk.core.Fetch
import com.sellwild.sdk.core.ListingsParser
import com.sellwild.sdk.failures.FailuresCore
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.timing.SellwildTiming
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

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
    val locationText: String?,
) {
    /**
     * A listing with no [locationText]: the constructor of 1.15 and older, kept so that
     * Java callers still compile and apps built against those versions still run.
     */
    @Suppress("LongParameterList") // one per field, as they were
    constructor(
        id: String,
        status: String,
        title: String,
        text: String? = null,
        url: String? = null,
        categoryId: String? = null,
        currency: String? = null,
        price: String? = null,
        strikePrice: String? = null,
        hasPhoto: Boolean = false,
        photos: List<SellwildPhoto> = emptyList(),
        createdDate: String? = null,
        shippable: String? = null,
        dataSourceId: String? = null,
        user: SellwildUser? = null,
        distance: Double? = null,
        remoteUrl: String? = null,
    ) : this(
        id, status, title, text, url, categoryId, currency, price, strikePrice, hasPhoto, photos,
        createdDate, shippable, dataSourceId, user, distance, remoteUrl, locationText = null,
    )

    /** The `copy` of 1.15 and older, for code already built against it. New code gets the full one. */
    @Suppress("LongParameterList") // one per field, as they were
    @Deprecated("Binary compatibility only", level = DeprecationLevel.HIDDEN)
    fun copy(
        id: String = this.id,
        status: String = this.status,
        title: String = this.title,
        text: String? = this.text,
        url: String? = this.url,
        categoryId: String? = this.categoryId,
        currency: String? = this.currency,
        price: String? = this.price,
        strikePrice: String? = this.strikePrice,
        hasPhoto: Boolean = this.hasPhoto,
        photos: List<SellwildPhoto> = this.photos,
        createdDate: String? = this.createdDate,
        shippable: String? = this.shippable,
        dataSourceId: String? = this.dataSourceId,
        user: SellwildUser? = this.user,
        distance: Double? = this.distance,
        remoteUrl: String? = this.remoteUrl,
    ): SellwildListing = SellwildListing(
        id, status, title, text, url, categoryId, currency, price, strikePrice, hasPhoto, photos,
        createdDate, shippable, dataSourceId, user, distance, remoteUrl, locationText,
    )

    /**
     * The price as a whole number ("19315"), or null when it is not a positive, finite number. ASCII
     * digits in every locale, as iOS `String(format:)` gives: the device locale would print
     * Arabic-Indic digits under ar or fa.
     */
    val displayPrice: String?
        get() {
            val value = price?.toDoubleOrNull() ?: return null
            return if (value > 0 && value.isFinite()) String.format(Locale.ROOT, "%.0f", value) else null
        }

    val primaryPhotoUrl: String?
        get() = photos.firstOrNull()?.url

    /**
     * The URL a listing card should open when tapped, with no link rules: see the
     * longer [tapUrl]. For the exact link of a feed on screen use [SellwildFeedView.urlFor].
     */
    fun tapUrl(partnerCode: String?, bhTag: String? = null): String? = tapUrl(partnerCode, bhTag, remoteJson = null)

    /**
     * The URL a listing card should open when tapped, the same as the web
     * widget's `listingUrl()` + `withWidgetUid()` (spec/FEED-PARITY.md
     * section 5) for a feed with no test, under the link rules of
     * [remoteJson] (the app config's `linkRules`; [SellwildConfig.remoteJson]):
     *
     * 1. [url]: a dealer link tagged with [partnerCode], a shop link through
     *    the click tracker, any other link with `?tag={bhTag}` when [bhTag]
     *    is set
     * 2. [remoteUrl] for a listing of the dealer data source
     * 3. `https://sellwild.com/product/{id}?p={partner}&utm_source={partner}&sw=...` fallback
     *
     * With no link rules (no [remoteJson], or none in it) a link opens as it
     * is. With no dealer rule, so does the [remoteUrl] of a listing of data source
     * 31, the dealer feed. A link that is not absolute http(s) gives the product page
     * instead, and is reported (listings.item_url.invalid). Null only for a listing with no
     * id and no link that can open.
     * [SellwildFeedView] adds the feed's own tag; see [SellwildFeedView.urlFor].
     *
     * An https sellwild.com result also carries [readerId] as `sw_wuid`, so sellwild.com can
     * match this reader to their visit. It defaults to the SDK's stored reader id (`_sw_uid`)
     * once any SDK view has made the event queue; before that, for an empty id, and for a user
     * who refused tracking (the phone's ad settings or your consent tool), the link has no
     * `sw_wuid`.
     */
    fun tapUrl(
        partnerCode: String?,
        bhTag: String? = null,
        readerId: String? = SellwildEventQueue.sharedLinkIdOrNull(),
        remoteJson: String?,
    ): String? = tapUrl(partnerCode, bhTag, readerId, SellwildLinkRules.of(remoteJson))

    /** [tapUrl] under already-read link [rules]. */
    internal fun tapUrl(partnerCode: String?, bhTag: String?, readerId: String?, rules: SellwildLinkRules): String? {
        if (!canOpen(rules)) return null
        val partner = if (!partnerCode.isNullOrEmpty()) partnerCode else "sellwild"
        val link = SellwildListingLinks.listingUrl(SellwildListingLinks.inputOf(this), null, partner, bhTag, rules)
        for ((code, why) in link.failures) logFeedWarning(code, SellwildFailureComponent.LISTINGS, why)
        return SellwildListingLinks.withWidgetUid(link.url, readerId)
    }

    /** False for a listing with no id and no link that can open: a tap has nothing to open. */
    internal fun canOpen(rules: SellwildLinkRules): Boolean =
        SellwildListingLinks.canOpen(SellwildListingLinks.inputOf(this), rules)
}

data class SellwildListingsResponse(
    val listings: List<SellwildListing>,
    val config: Map<String, Any>,
    val widgetCacheVersionId: String?,
)

// MARK: - API Client

/**
 * Fetches the listings cache and the per-state localized caches.
 *
 * @param dispatcher where the fetches run: [Dispatchers.IO]; tests inject their own.
 * @param setGeo applies the geo a listings response seeds ([SellwildPrebidMobile.setGeo]).
 */
class SellwildAPIClient internal constructor(
    private val context: Context,
    internal val dispatcher: CoroutineDispatcher,
    private val setGeo: (SellwildGeo) -> Unit,
) {

    constructor(context: Context) : this(context, Dispatchers.IO, SellwildPrebidMobile::setGeo)

    /** Waits before the one retry of the listings feed (spec/FEED-PARITY.md section 8). Tests skip it. */
    @Volatile
    internal var delayMs: suspend (Long) -> Unit = { delay(it) }

    private val listingCache = java.util.concurrent.ConcurrentHashMap<String, SellwildListingsResponse>()

    /** One GET with its own deadline, run on [dispatcher]. The feed loader reads through it too. Tests swap it. */
    @Volatile
    internal var fetcher: SellwildFetcher = SellwildWebpFiles.fetcher(SellwildHttpFetcher.on(dispatcher))

    /**
     * A feed-only app never builds an ad view or calls prewarm, so this client may be
     * the first Context the SDK sees: attach logFailure here, so failures held since
     * configure() (and this client's own) go out. Run it on [dispatcher] (IO) because
     * attaching reads the queue uid from SharedPreferences. Idempotent, never throws.
     */
    internal fun attachFailures(config: SellwildConfig? = null) {
        config?.claimFailurePartner()
        SellwildFailures.attach(context)
    }

    /** Seeds the geo store from a listings answer's CloudFront viewer headers ([seedGeoFromHeaders]). */
    internal fun seedGeo(headers: Map<String, String>) = seedGeoFromHeaders(headers, setGeo)

    /**
     * GETs and parses the listings cache ([SellwildConfig.effectiveListingsUrl]), cached per
     * URL for this client. A failed fetch (no answer, a 5xx, or a body that is not JSON) is
     * tried once more after 1 s, asking every cache for a fresh copy (spec/FEED-PARITY.md
     * section 8). A failure is reported once, as listings.url.invalid or listings.fetch.*,
     * and returned: callers show it and must not report it again.
     */
    suspend fun fetchListings(config: SellwildConfig): Result<SellwildListingsResponse> =
        withContext(dispatcher) {
            attachFailures(config)
            val listingsUrl = config.effectiveListingsUrl
            listingCache[listingsUrl]?.let { return@withContext Result.success(it) }
            fetchPrimaryListings(fetcher, listingsUrl, ::seedGeo, delayMs).onSuccess { listingCache[listingsUrl] = it }
        }

    /**
     * GET a state-keyed secondary listings cache and reuse the primary listing
     * parser. The payload shape is identical to the primary feed (`result.rs`),
     * so the same parser applies. A non-200 resolves to [Result.failure]; the caller
     * treats that as a skip and renders the primary feed unchanged. A 403 or 404 (a
     * state with no cache) is that normal skip; any other failure is reported once
     * here as localized.url.invalid or localized.fetch.*.
     */
    suspend fun fetchCacheListings(url: String): Result<List<SellwildListing>> =
        withContext(dispatcher) {
            attachFailures()
            Fetch.httpUrl(url).getOrElse { e ->
                logLocalized(SellwildFailureCode.LOCALIZED_URL_INVALID, error = e)
                return@withContext Result.failure(e)
            }
            when (val fetched = fetcher.fetch(url, CACHE_TIMEOUT_MS, false)) {
                is SellwildFetch.Body -> runCatching { ListingsParser.parse(fetched.text).listings }
                    .onFailure { e -> logLocalized(SellwildFailureCode.LOCALIZED_FETCH_PARSE, error = e, url = url) }
                is SellwildFetch.Http -> {
                    if (!Fetch.isMissingStateCache(fetched.status)) {
                        logLocalized(
                            SellwildFailureCode.LOCALIZED_FETCH_HTTP,
                            message = "HTTP ${fetched.status}",
                            httpStatus = fetched.status,
                            url = url,
                        )
                    }
                    Result.failure(SellwildException("HTTP ${fetched.status} from $url"))
                }
                is SellwildFetch.Network -> {
                    logLocalized(SellwildFailureCode.LOCALIZED_FETCH_NETWORK, error = fetched.error, url = url)
                    Result.failure(SellwildException("No answer from $url", fetched.error))
                }
                is SellwildFetch.Timeout -> {
                    logLocalized(
                        SellwildFailureCode.LOCALIZED_FETCH_TIMEOUT,
                        message = "no answer in ${CACHE_TIMEOUT_MS} ms",
                        url = url
                    )
                    Result.failure(SellwildException("Timed out loading $url"))
                }
            }
        }

    fun clearCache() = listingCache.clear()

    private fun logLocalized(
        code: String,
        error: Throwable? = null,
        message: String? = null,
        httpStatus: Int? = null,
        url: String? = null,
    ) = SellwildFailures.log(
        code = code,
        component = SellwildFailureComponent.LOCALIZED,
        severity = SellwildFailureSeverity.WARN,
        error = error,
        message = message,
        httpStatus = httpStatus,
        url = url,
        context = url?.let { mapOf("file" to FailuresCore.urlFileName(it)) },
    )

    internal companion object {
        const val PRIMARY_TIMEOUT_MS = 15_000L
        const val CACHE_TIMEOUT_MS = 10_000L
        const val RETRY_DELAY_MS = 1_000L

        /**
         * The primary feed fetch with its one retry (spec/FEED-PARITY.md section 8). Pure
         * apart from [fetcher] and [delayMs], so it is unit-tested. [onHeaders] gets the
         * answered fetch's headers (the CloudFront viewer geo). The listings.fetch and
         * listings.decode steps are timed. A failure is reported once, after the retry, as
         * listings.url.invalid (no request) or listings.fetch.*, and returned. [onFirstMiss]
         * runs when the first try missed and the retry is still to come.
         */
        @Suppress("ReturnCount") // a bad URL, a listings body, else the miss after the retry
        suspend fun fetchPrimaryListings(
            fetcher: SellwildFetcher,
            url: String,
            onHeaders: (Map<String, String>) -> Unit,
            delayMs: suspend (Long) -> Unit,
            onFirstMiss: suspend () -> Unit = {},
        ): Result<SellwildListingsResponse> {
            Fetch.httpUrl(url).getOrElse { e ->
                logListings(SellwildFailureCode.LISTINGS_URL_INVALID, error = e)
                return Result.failure(e)
            }
            val fetchTimer = SellwildTiming.start("listings.fetch")
            var miss: Miss = Miss(SellwildFailureCode.LISTINGS_FETCH_NETWORK, "No answer from $url")
            for (attempt in 0..1) {
                if (attempt == 1) {
                    onFirstMiss()
                    delayMs(RETRY_DELAY_MS)
                }
                val answer = fetcher.fetch(url, PRIMARY_TIMEOUT_MS, attempt == 1)
                // A load that was dropped meanwhile seeds, times and reports nothing.
                currentCoroutineContext().ensureActive()
                miss = when (val fetched = answer) {
                    is SellwildFetch.Body -> {
                        fetchTimer()
                        onHeaders(fetched.headers)
                        val decodeTimer = SellwildTiming.start("listings.decode")
                        val parsed = runCatching { ListingsParser.parse(fetched.text) }
                        parsed.getOrNull()?.let {
                            decodeTimer()
                            return Result.success(it)
                        }
                        Miss(
                            SellwildFailureCode.LISTINGS_FETCH_PARSE,
                            "Listings from $url are not JSON",
                            error = parsed.exceptionOrNull(),
                        )
                    }
                    is SellwildFetch.Http -> Miss(
                        SellwildFailureCode.LISTINGS_FETCH_HTTP,
                        "HTTP ${fetched.status} from $url",
                        status = fetched.status,
                    )
                    is SellwildFetch.Timeout -> Miss(
                        SellwildFailureCode.LISTINGS_FETCH_TIMEOUT,
                        "Timed out loading $url",
                    )
                    is SellwildFetch.Network -> Miss(
                        SellwildFailureCode.LISTINGS_FETCH_NETWORK,
                        "No answer from $url",
                        error = fetched.error,
                    )
                }
                // A 4xx is a settled answer: the web retries only no answer, a 5xx or a body that is not JSON.
                val status = miss.status
                if (status != null && !isRetryableStatus(status)) break
            }
            logListings(
                miss.code,
                error = miss.error,
                message = miss.status?.let { "HTTP $it" },
                httpStatus = miss.status,
                url = url,
            )
            return Result.failure(SellwildException(miss.message, miss.error))
        }

        /** Why the primary fetch failed: its registry code, the returned message, and what it saw. */
        private class Miss(val code: String, val message: String, val status: Int? = null, val error: Throwable? = null)

        /** Whether an HTTP error is worth the one retry (spec 8.1, web isServerTrouble): a 5xx only. */
        fun isRetryableStatus(status: Int): Boolean = status in SERVER_ERRORS

        private val SERVER_ERRORS = 500..599

        /** Whether a fetch is worth the one retry (spec 8.1, web isRetryableFeedMiss). */
        fun isRetryable(fetched: SellwildFetch): Boolean = when (fetched) {
            is SellwildFetch.Body -> ListingsParser.parseOrNull(fetched.text) == null
            is SellwildFetch.Http -> isRetryableStatus(fetched.status)
            is SellwildFetch.Network, is SellwildFetch.Timeout -> true
        }

        /**
         * Seed the geo state from CloudFront's viewer-country-region header when the
         * partner hasn't supplied one, so the localized-listings path can key a
         * per-state cache. Mirrors the web widget's appendViewerHeaders seeding
         * userLocation.state. [setGeo] persists AND re-emits, so device.geo reaches the
         * auction (applyGlobalOrtb runs only at bootstrap and on setGeo). Never overwrites a
         * partner-supplied or previously-seeded value; country is restricted to a North
         * America alpha-2 → alpha-3 map. A seed that throws (the Prebid fork refusing the
         * global ORTB config) is reported and costs only the geo: the listings still load.
         */
        fun seedGeoFromHeaders(
            headers: Map<String, String>,
            setGeo: (SellwildGeo) -> Unit,
        ) {
            val geo = Fetch.seededGeo(
                SellwildGeoStore.current,
                headers["cloudfront-viewer-country-region"],
                headers["cloudfront-viewer-country"],
            ) ?: return
            runCatching { setGeo(geo) }.onFailure { e ->
                SellwildFailures.log(
                    code = SellwildFailureCode.GEO_SEED_EXCEPTION,
                    component = SellwildFailureComponent.GEO,
                    severity = SellwildFailureSeverity.WARN,
                    error = e,
                )
            }
        }

        private fun logListings(
            code: String,
            error: Throwable?,
            message: String? = null,
            httpStatus: Int? = null,
            url: String? = null,
        ) = SellwildFailures.log(
            code = code,
            component = SellwildFailureComponent.LISTINGS,
            severity = SellwildFailureSeverity.ERROR,
            error = error,
            message = message,
            httpStatus = httpStatus,
            url = url,
            context = url?.let { mapOf("file" to FailuresCore.urlFileName(it)) },
        )
    }
}

// MARK: - Event Analytics

data class SellwildEvent(
    val event: String,
    val action: String? = null,
    val label: String? = null,
    /** A price in USD. On `adRenderSucceeded` it is the winning bid's CPM, as on web. */
    val amount: Double? = null,
    /**
     * Free-form passthrough bag that lands in BigQuery. The queue stamps
     * `platform` + `sdkVersion` here at flush time; any caller-supplied keys are
     * preserved.
     */
    val attributes: Map<String, Any?>? = null,
    val uid: String,
    val createdTime: Long = System.currentTimeMillis(),
)

/**
 * POSTs one events batch and returns the HTTP status. Throws on a network failure.
 * [SellwildEventQueue] owns what that means: which batches are sent again
 * ([SellwildEventQueue.isRetryableStatus]), and that nothing is logged.
 */
internal fun interface SellwildEventSender {
    fun post(url: String, body: String): Int
}

/** The production sender: one HttpURLConnection POST per batch, on a kept-alive socket. */
internal object HttpEventSender : SellwildEventSender {
    override fun post(url: String, body: String): Int {
        val conn = URL(url).openConnection() as HttpURLConnection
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
        OutputStreamWriter(conn.outputStream).use { it.write(body) }
        // Fully drain + close the response stream. This is what actually
        // returns the socket to the keep-alive pool — reading only
        // `responseCode` leaves the body unread and the connection is dropped
        // (no reuse). Never call disconnect(): that evicts the pooled socket
        // and defeats the whole point.
        val code = conn.responseCode
        (if (code in 200..299) conn.inputStream else conn.errorStream)
            ?.use { it.readBytes() }
        return code
    }
}

/**
 * The events POST body: a JSON array of [batch], each element with the analytics
 * attributes bag stamped ONCE. The events pipeline reads `attributes.code` for
 * partner attribution (absent ⇒ the row lands as "Invalid") and `attributes.type`
 * for the ios/android discriminator (the events view does
 * JSON_EXTRACT(attributes,'type') → the `type` column); `sdkVersion` rides along
 * for an installed-base census. Caller-supplied keys are preserved, except that
 * these three are stamped over them. A clientFailure keeps the `code` logFailure set.
 */
internal fun buildBatchJson(batch: List<SellwildEvent>, partnerCode: String?, sdkVersion: String): String =
    JSONArray().apply {
        batch.forEach { e ->
            put(
                JSONObject().apply {
                    put("event", e.event)
                    e.action?.let { put("action", it) }
                    e.label?.let { put("label", it) }
                    e.amount?.takeIf { it.isFinite() }?.let { put("amount", it) }
                    put("uid", e.uid)
                    put("createdTime", e.createdTime)
                    put(
                        "attributes",
                        JSONObject().apply {
                            e.attributes?.forEach { (k, v) -> put(k, v) }
                            put("type", "android")
                            put("sdkVersion", sdkVersion)
                            // logFailure sets a clientFailure's code itself, cleaned and cut to 64:
                            // never stamp over it (FAILURES.md 6.1 item 4).
                            val ownCode = e.event == FailuresCore.EVENT_NAME && has("code")
                            if (!ownCode) partnerCode?.takeIf { it.isNotEmpty() }?.let { put("code", it) }
                        },
                    )
                }
            )
        }
    }.toString()

class SellwildEventQueue internal constructor(
    private val uidProvider: () -> String,
    private val sender: SellwildEventSender,
    private val clock: () -> Long,
    private val dispatcher: CoroutineDispatcher,
) {

    constructor(context: Context) : this(
        uidProvider = PrefsUid(context.getSharedPreferences("sellwild_sdk", Context.MODE_PRIVATE)),
        sender = HttpEventSender,
        clock = System::currentTimeMillis,
        dispatcher = Dispatchers.IO,
    )

    private val scope = CoroutineScope(dispatcher + SupervisorJob())
    private val batcher = SellwildEventBatcher(scope, ::post)

    /**
     * Sends what is queued when the app leaves the screen, and later events at once while it
     * is away. Held here because [SellwildAppState] keeps only a weak reference.
     */
    internal val appStateListener = object : SellwildAppState.Listener {
        override fun onAppBackgrounded() = batcher.onAppBackgrounded()
        override fun onAppForegrounded() {
            batcher.onAppForegrounded()
            // The reader may have been in the phone's privacy settings.
            scope.launch { SellwildLinkId.ask() }
        }
    }

    /**
     * Whether events are sent: the app's own switch, on by default, and the remote config's
     * (EVENTS_ENABLED), which stops them without an app release. Setting this sets the app's
     * switch, which no remote config turns back on. When off, [track] is a no-op.
     */
    @Volatile
    var enabled: Boolean = true
        get() = field && remoteEnabled

    /** EVENTS_ENABLED of the resolved remote config. */
    @Volatile
    internal var remoteEnabled: Boolean = true

    /**
     * Whether this install sends the per-slot events of `MOBILE_EVENTS_DETAIL`.
     * Off by default; set with [remoteEnabled]. See [SellwildEventDetail].
     */
    @Volatile
    internal var detail: Boolean = false

    /**
     * Partner attribution. Set from the resolved config (CODE / partnerCode) so
     * every event carries `attributes.code` — the events pipeline keys the
     * partner off that field. When absent, the server stamps the partner as
     * "Invalid", so this must be populated before any emit.
     */
    @Volatile
    var partnerCode: String? = null

    private val readUid = lazy(uidProvider)
    val uid: String by readUid

    /**
     * [uid] when it is kept in storage, else null: the slices keep no place for a reader with
     * none. A queue built with its own uid provider (tests, Java callers) counts it as kept.
     */
    internal val storedUid: String?
        get() {
            val id = uid
            return if (uidProvider is PrefsUid) uidProvider.stored else id
        }

    /**
     * POSTs that threw or were answered with a non-2xx status. The batcher keeps the batch
     * when that is retryable, and the transport never reports itself through logFailure
     * (FAILURES.md 8.4): an outage must not feed more events into the queue.
     */
    internal val failedPosts = AtomicInteger()

    /** Queues one event without sending it; [track] is the usual way in. */
    fun push(event: String, action: String? = null, label: String? = null) = push(event, action, label, null)

    /**
     * [push] with [attributes], which ride in the event's attributes bag. A function of its own:
     * one more optional parameter would have dropped the signature older builds call.
     */
    fun push(event: String, action: String?, label: String?, attributes: Map<String, Any?>?) {
        batcher.add(newEvent(event, action, label, null, attributes))
    }

    private fun newEvent(
        event: String,
        action: String?,
        label: String?,
        amount: Double?,
        attributes: Map<String, Any?>?,
    ) = SellwildEvent(
        event = event,
        action = action,
        label = label,
        amount = amount,
        attributes = attributes,
        // Not read yet: [post] fills it in, so no caller (the main thread) waits for storage.
        uid = if (uidProvider is PrefsUid && !readUid.isInitialized()) "" else uid,
        createdTime = clock(),
    )

    /**
     * Send everything queued now, without waiting for the next batch. Never throws and never
     * calls logFailure.
     */
    suspend fun flush(): Unit = withContext(dispatcher) { batcher.flush() }

    /** [flush] without a coroutine scope of the caller's own. */
    internal fun flushNow() {
        scope.launch { batcher.flush() }
    }

    /** POST one batch. Returns whether it failed in a way worth retrying ([isRetryableStatus]). */
    private suspend fun post(batch: List<SellwildEvent>): Boolean = withContext(dispatcher) {
        // Stays false for a failure BEFORE the POST (e.g. JSON build) so a poison
        // batch is dropped instead of retried forever.
        var retry = false
        runCatching {
            val events = batch.map { if (it.uid.isEmpty()) it.copy(uid = uid) else it }
            val body = buildBatchJson(events, partnerCode, SellwildSDK.SDK_VERSION)
            retry = true // from here on a throw is a network failure
            val status = sender.post(EVENTS_URL, body)
            retry = isRetryableStatus(status)
            if (status !in 200..299) failedPosts.incrementAndGet()
        }.onFailure { failedPosts.incrementAndGet() }
        retry
    }

    /**
     * Fire-and-forget: queue one event for the next batch (see [SellwildEventBatcher]).
     * Mirrors iOS `SellwildAPIClient.sendEvent` — call sites don't need their own scope.
     */
    @JvmOverloads
    fun track(
        event: String,
        action: String? = null,
        label: String? = null,
        amount: Double? = null,
        attributes: Map<String, Any?>? = null,
    ) {
        if (!enabled) return
        batcher.track(newEvent(event, action, label, amount, attributes))
    }

    /** [track] for an event built elsewhere (logFailure), keeping its uid and createdTime. */
    internal fun track(e: SellwildEvent) {
        if (!enabled) return
        batcher.track(e)
    }

    /** Send what's queued when the app goes to the background. App state is main thread only. */
    private fun watchAppState() {
        scope.launch(Dispatchers.Main) {
            SellwildAppState.shared.add(appStateListener)
            if (SellwildAppState.shared.isBackground) appStateListener.onAppBackgrounded()
        }
    }

    companion object {
        internal const val EVENTS_URL = "https://events.sellwild.com/events/queue"

        /**
         * Whether a batch that got HTTP [code] should be re-queued: any non-2xx
         * except 4xx, which is a permanent rejection (dropped) — other than
         * 408 Request Timeout / 429 Too Many Requests, which are transient.
         */
        internal fun isRetryableStatus(code: Int): Boolean =
            code !in 200..299 && (code !in 400..499 || code == 408 || code == 429)

        @Volatile private var instance: SellwildEventQueue? = null

        /**
         * Process-wide queue, keyed to the application context. Creating it also
         * attaches logFailure, which sends through this queue from then on.
         */
        fun shared(context: Context): SellwildEventQueue {
            val (queue, created) = synchronized(this) {
                val existing = instance
                if (existing != null) {
                    existing to false
                } else {
                    SellwildEventQueue(context.applicationContext).also { instance = it } to true
                }
            }
            // On the queue's thread: attaching reads the uid from prefs, and the caller is
            // often the main thread. Failures are held until then.
            if (created) {
                queue.watchAppState()
                queue.scope.launch { SellwildFailures.attachQueue(queue) }
                queue.scope.launch { SellwildLinkId.ask(context) }
            }
            return queue
        }

        /**
         * The process-wide queue's reader id (`_sw_uid`) for a link, or null before any SDK view
         * made the queue and when links may not carry it ([SellwildLinkId]).
         * [SellwildListing.tapUrl]'s default, since it has no Context.
         */
        internal fun sharedLinkIdOrNull(): String? = SellwildLinkId.of(instance?.uid)

        /** Forgets the process-wide queue. Tests only. */
        internal fun resetSharedForTests() {
            instance = null
        }

        /** Makes [queue] the process-wide queue, so a test sees what the SDK sends. Tests only. */
        internal fun setSharedForTests(queue: SellwildEventQueue) {
            instance = queue
        }

        /** A stored reader id as kept: trimmed and lower-cased, or null when there is none. */
        internal fun normalizeUid(stored: String?): String? =
            stored?.let { s -> s.trim().lowercase().takeIf { it.isNotEmpty() } }
    }
}

/**
 * The reader id (`_sw_uid`): a lower-case UUID v4 kept in app storage for good. An id
 * stored upper-case by an older SDK is lower-cased and written back, so the feed's slice
 * picks and the web widget hash the same id (spec/FEED-PARITY.md words 1). Storage that
 * cannot be read or written gives an id for this run only ([stored] is then null) and is
 * reported as storage.read.exception / storage.write.exception.
 */
internal class PrefsUid(private val prefs: SharedPreferences) : () -> String {
    /** The id when it is kept in storage; set by the first call. */
    @Volatile
    var stored: String? = null
        private set

    @Suppress("ReturnCount") // a read that fails, a write that fails, else the kept id
    override fun invoke(): String {
        val kept = try {
            prefs.getString(UID_KEY, null)
        } catch (e: RuntimeException) {
            report(SellwildFailureCode.STORAGE_READ_EXCEPTION, e)
            return UUID.randomUUID().toString()
        }
        val id = SellwildEventQueue.normalizeUid(kept) ?: UUID.randomUUID().toString()
        if (id != kept) {
            try {
                prefs.edit().putString(UID_KEY, id).apply()
            } catch (e: RuntimeException) {
                report(SellwildFailureCode.STORAGE_WRITE_EXCEPTION, e)
                return id
            }
        }
        stored = id
        return id
    }

    private fun report(code: String, e: Throwable) = SellwildFailures.log(
        code = code,
        component = SellwildFailureComponent.STORAGE,
        severity = SellwildFailureSeverity.WARN,
        error = e,
        context = mapOf("op" to "reader_id"),
    )

    private companion object {
        const val UID_KEY = "_sw_uid"
    }
}

// MARK: - Analytics kill switch

/**
 * Resolves the analytics kill switch from remote config. Events are enabled
 * unless the CMS explicitly disables them (EVENTS_ENABLED = false / "false" /
 * 0). An absent key leaves events ON so analytics are never silently dropped.
 * Remote JSON that does not parse also leaves them on, and is reported
 * (config.remote_values.parse).
 */
object SellwildEvents {
    /**
     * FailuresCore.coerceFlag of EVENTS_ENABLED, the coercion FAILURES.md 5.3 gives both
     * kill switches: a boolean as is, a number when it is not 0, text unless it is
     * false/0/no/off after ASCII trim and lower case, anything else (and no config) on.
     */
    fun isEnabled(remoteJson: String?): Boolean =
        FailuresCore.coerceFlag(remoteObject(remoteJson)?.opt("EVENTS_ENABLED"))
}

// MARK: - Exceptions

class SellwildException(message: String, cause: Throwable? = null) : Exception(message, cause)
