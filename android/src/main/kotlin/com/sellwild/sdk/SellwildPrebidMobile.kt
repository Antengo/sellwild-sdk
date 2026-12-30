// SellwildPrebidMobile.kt — Prebid Mobile SDK bridge (required, not optional).
//
// In 1.3.0+, Prebid Mobile (3.x) and the Google Mobile Ads SDK (24.x) are
// REQUIRED dependencies of SellwildSDK. SellwildAdView runs a native Prebid
// auction and renders into an `AdManagerAdView` — there is no WebView in the
// banner ad path.
//
// This file is the single point of contact between the SDK and Prebid Mobile.
// It reads its parameters off `SellwildConfig.prebidServer` /
// `config.remoteJson["S2S_CONFIG"]` so partners do not have to wire Prebid
// by hand.

package com.sellwild.sdk

import android.content.Context
import android.os.Bundle
import android.view.View
import com.boltive.api.AdViewConfiguration
import com.boltive.api.BoltiveConfiguration
import com.boltive.api.BoltiveListener
import com.boltive.api.BoltiveMonitor
import com.google.android.gms.ads.MobileAds
import com.google.android.gms.ads.admanager.AdManagerAdRequest
import com.google.android.gms.ads.admanager.AdManagerAdView
import com.sellwild.prebid.BannerAdUnit
import com.sellwild.prebid.BannerParameters
import com.sellwild.prebid.ExternalUserId
import com.sellwild.prebid.NativeAdUnit
import com.sellwild.prebid.OnCompleteListener
import com.sellwild.prebid.PrebidNativeAd
import com.sellwild.prebid.ResultCode
import com.sellwild.prebid.SellwildPrebid
import com.sellwild.prebid.Signals
import com.sellwild.prebid.TargetingParams
import com.sellwild.prebid.api.data.InitializationStatus
import com.sellwild.sdk.core.PrebidSetup
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.failures.SellwildLog
import org.json.JSONObject
import com.sellwild.prebid.api.rendering.BannerView as PrebidBannerView

/**
 * The GMA and Prebid fork calls that need a device or the network. Everything around them
 * (building ad units and requests, reading results, deciding what is a failure) is SDK code
 * that runs in unit tests; only these calls are swapped for a fake there
 * ([SellwildPrebidMobile.network]). [LiveAdNetwork] is the real one.
 */
internal interface SellwildAdNetwork {
    /** MobileAds.initialize. */
    fun initializeGma(context: Context)

    /** SellwildPrebid.initializeSdk; [onStatus] gets how it finished. */
    fun initializePrebid(context: Context, hostUrl: String, onStatus: (InitializationStatus?) -> Unit)

    /** AdManagerAdView.loadAd: a GAM ad request. */
    fun loadGam(view: AdManagerAdView, request: AdManagerAdRequest)

    /** BannerAdUnit.fetchDemand: the .both Prebid auction, which puts its targeting on [request]. */
    fun fetchBannerDemand(unit: BannerAdUnit, request: AdManagerAdRequest, onResult: (ResultCode) -> Unit)

    /** BannerView.loadAd: a Prebid-rendered (.prebidOnly) auction and render. */
    fun loadRendering(view: PrebidBannerView)

    /** NativeAdUnit.fetchDemand: the native auction, which writes the winning cache id into [adObject]. */
    fun fetchNativeDemand(unit: NativeAdUnit, adObject: Bundle, onResult: (ResultCode) -> Unit)

    /** PrebidNativeAd.create: the won native ad for [cacheId], or null. */
    fun nativeAd(cacheId: String): NativeAdContent?

    /** new BoltiveMonitor(configuration): one Boltive ad-quality monitor for one render. */
    fun boltiveMonitor(configuration: BoltiveConfiguration): BoltiveSession
}

/**
 * The real [SellwildAdNetwork]: one call each into GMA, the Prebid fork or Boltive. Excluded from the
 * coverage gate (A10: third-party SDK calls that need a device or the network), so it holds
 * nothing but those calls.
 */
internal object LiveAdNetwork : SellwildAdNetwork {
    override fun initializeGma(context: Context) {
        // Nothing waits on GMA's completion: its ad requests queue until it is up.
        MobileAds.initialize(context) { }
    }

    override fun initializePrebid(context: Context, hostUrl: String, onStatus: (InitializationStatus?) -> Unit) {
        SellwildPrebid.initializeSdk(context, hostUrl) { status -> onStatus(status) }
    }

    override fun loadGam(view: AdManagerAdView, request: AdManagerAdRequest) {
        view.loadAd(request)
    }

    override fun fetchBannerDemand(unit: BannerAdUnit, request: AdManagerAdRequest, onResult: (ResultCode) -> Unit) {
        unit.fetchDemand(request, OnCompleteListener { result -> onResult(result) })
    }

    override fun loadRendering(view: PrebidBannerView) {
        view.loadAd()
    }

    override fun fetchNativeDemand(unit: NativeAdUnit, adObject: Bundle, onResult: (ResultCode) -> Unit) {
        unit.fetchDemand(adObject, OnCompleteListener { result -> onResult(result) })
    }

    override fun nativeAd(cacheId: String): NativeAdContent? = PrebidNativeAd.create(
        cacheId
    )?.let(::PrebidNativeContent)

    override fun boltiveMonitor(configuration: BoltiveConfiguration): BoltiveSession {
        val monitor = BoltiveMonitor(configuration)
        return object : BoltiveSession {
            override fun capture(view: View, configuration: AdViewConfiguration, listener: BoltiveListener) =
                monitor.capture(view, configuration, listener)

            override fun terminate() = monitor.terminate()
        }
    }
}

/**
 * Bootstrap + auction bridge for Prebid Mobile + GMA.
 *
 * Public surface:
 *  - [bootstrap] is idempotent. Safe to call from every `SellwildSDK.configure`
 *    result and from every `SellwildAdView.load()`. Only the first call
 *    actually initializes the underlying SDKs.
 *  - [runBannerAuction] runs a Prebid auction for an [AdManagerAdView] and
 *    triggers `loadAd()` after the auction completes. GAM still serves on
 *    no-bid, so ad fill is always attempted.
 */
object SellwildPrebidMobile {

    private const val DEFAULT_PREBID_ENDPOINT = "https://prebid.sellwild.com/openrtb2/auction"
    private const val DEFAULT_TIMEOUT_MS = 1500

    // Bounds for MOBILE_CREATIVE_TIMEOUT_MS: below 1 s nearly every creative would
    // fail; above 30 s a stuck creative holds the slot blank too long.
    internal const val MIN_CREATIVE_TIMEOUT_MS = 1000
    internal const val MAX_CREATIVE_TIMEOUT_MS = 30000

    private val lock = Any()

    @Volatile private var didBootstrap = false

    // Whether PrebidMobile.initializeSdk reached SUCCEEDED. If not, callers
    // should skip the auction and load GAM directly so ads still serve when
    // Prebid Server is unreachable.
    @Volatile private var prebidReady = false

    // Publisher id resolved at bootstrap + partner-supplied geo, retained so
    // applyGlobalOrtb() re-emits both in one combined config (setGeo updates geo).
    @Volatile private var resolvedPublisherId: String? = null

    @Volatile private var resolvedCats: List<String>? = null

    /** Where the GMA and Prebid calls that need a device or the network go. Tests install a fake. */
    @Volatile
    internal var network: SellwildAdNetwork = LiveAdNetwork

    // Last per-config fields applied by bootstrap (guarded by `lock`), so a later
    // bootstrap with a different effective config can re-apply them.
    private var appliedFields: PerConfigFields? = null

    /** True once Prebid Mobile has reported a successful init. */
    @JvmStatic
    fun isReady(): Boolean = prebidReady

    /**
     * Initialize Prebid Mobile + GMA from a [SellwildConfig]. Idempotent —
     * only the first call initializes the SDKs. Later calls with the same
     * effective config are no-ops; a later call with a DIFFERENT config
     * re-applies the per-config Prebid fields (account id, server host/timeout,
     * bundle / store URL, publisher id, app categories) without re-running
     * SDK initialization.
     *
     * Resolution order for the Prebid Server URL + account id + timeout:
     *   1. Typed [SellwildConfig.prebidServer] (set by SDK code or a partner override).
     *   2. CDN `config.remoteJson["S2S_CONFIG"]` (usually a JS object-literal
     *      string — see [SellwildS2SConfig]).
     *   3. Sellwild's hosted Prebid Server (so the SDK does *something* on
     *      partial CMS configuration).
     */
    @JvmStatic
    fun bootstrap(context: Context, config: SellwildConfig): Boolean {
        synchronized(lock) {
            // Parse remoteJson ONCE per bootstrap — the S2S_CONFIG and top-level
            // PUBLISHER_ID/SELLER_ID lookups share it, and each parse allocates a
            // fresh JSONObject tree over what can be a multi-KB blob. Text that does
            // not parse is reported once (config.remote_values.parse) and every
            // resolver falls back.
            val remoteRoot = remoteObject(config.remoteJson)
            val specified = perConfigFields(config, remoteRoot)
            if (didBootstrap) {
                // Only fields this config actually specifies overwrite; absent
                // ones keep their last value, so a bare SellwildConfig(partnerCode)
                // (or an RN-rebuilt config without remoteJson) can't wipe a
                // CDN-resolved account / publisher id.
                val merged = specified.overlaying(appliedFields)
                // Only swap the shared host when the URL itself changed (it's read by
                // in-flight bid requests).
                if (merged != appliedFields) {
                    applyPerConfigFields(merged, updateHost = merged.serverUrl != appliedFields?.serverUrl)
                }
                return true
            }
            config.claimFailurePartner()
            val appContext = context.applicationContext

            // GMA first — Prebid hands off to GAM, GAM must be live before any
            // ad request runs. start() is idempotent on the GMA side too.
            try {
                network.initializeGma(appContext)
            } catch (e: Throwable) {
                logInit(SellwildFailureCode.AD_GMA_INIT_EXCEPTION, e)
            }

            val fields = specified.overlaying(
                PerConfigFields(
                    serverUrl = DEFAULT_PREBID_ENDPOINT,
                    accountId = config.partnerCode,
                    timeout = DEFAULT_TIMEOUT_MS,
                ),
            )
            SellwildPrebid.setShareGeoLocation(true)
            if (config.debug) {
                SellwildPrebid.setLogLevel(SellwildPrebid.LogLevel.DEBUG)
            }
            // Server-side auction debug — adds ext.prebid.debug=1 + returnallbidstatus
            // so the PBS response carries the full debug block. Separate from log level.
            SellwildPrebid.setPbsDebug(config.pbsDebug)

            if (SellwildGeoStore.current == null) SellwildGeoStore.current = config.geo
            // Account / timeout / app identity / publisher id / cats, then the
            // combined global ORTB emit. The host is set by initializeSdk below.
            applyPerConfigFields(fields, updateHost = false)

            val hostUrl = fields.serverUrl ?: DEFAULT_PREBID_ENDPOINT
            try {
                network.initializePrebid(appContext, hostUrl, ::onPrebidInitialized)
            } catch (e: Throwable) {
                logInit(SellwildFailureCode.AD_PREBID_INIT_EXCEPTION, e, url = hostUrl)
            }

            didBootstrap = true
            return true
        }
    }

    /**
     * Prebid init finished. Ready = the completion fired at all, NOT an exact status match:
     * matching "SUCCEEDED" was brittle (a renamed fork token would leave every .both auction
     * on GAM only, total Prebid-demand loss), and a genuinely failed init self-corrects: the
     * auction runs, misses, and GAM serves. A status other than SUCCEEDED is reported
     * (ad.prebid_init.invalid).
     */
    internal fun onPrebidInitialized(status: InitializationStatus?) {
        SellwildLog.debug { "SellwildPrebid.initializeSdk status: $status" }
        prebidReady = true
        PrebidSetup.initStatus(status?.name, status?.description)?.let { listOf(it).report() }
    }

    private fun logInit(code: String, error: Throwable, url: String? = null) {
        SellwildFailures.log(
            code = code,
            component = SellwildFailureComponent.BANNER,
            severity = SellwildFailureSeverity.FATAL,
            error = error,
            url = url,
        )
    }

    /**
     * Reports a Prebid auction result that is a failure other than no bids or a timeout
     * without bids (ad.prebid_auction.invalid). No-bid stays unreported: adError covers it.
     */
    internal fun reportAuction(result: ResultCode, component: String, zoneId: String?) {
        PrebidSetup.auctionResult(result.name, component, zoneId)?.let { listOf(it).report() }
    }

    /**
     * Run a Prebid auction for an already-constructed [AdManagerAdView] and
     * trigger `loadAd()` once the auction completes. GAM serves on no-bid.
     *
     * @param adView         A configured [AdManagerAdView] (ad unit id, ad
     *                       sizes, ad listener already set by the caller).
     * @param configId       Prebid Server stored impression id.
     * @param widthDp        Banner width in dp.
     * @param heightDp       Banner height in dp.
     * @param bidderParams   Optional CDN bidder params (raw CONSTANT_CASE
     *                       passthrough). Forwarded to Prebid Server as
     *                       `imp.ext.prebid.bidder` JSON.
     * @param gpid           Optional Global Placement ID. When set, emitted as
     *                       both `imp.ext.gpid` and `imp.ext.data.pbadslot`.
     * @param completion     Called with the Prebid [ResultCode] after the
     *                       auction completes (and after `loadAd()` is fired).
     */
    @JvmStatic
    @JvmOverloads
    fun runBannerAuction(
        adView: AdManagerAdView,
        configId: String,
        widthDp: Int,
        heightDp: Int,
        bidderParams: Map<String, Any?> = emptyMap(),
        video: Boolean = false,
        adSizes: List<SellwildAdSizes.Size> = emptyList(),
        gpid: String? = null,
        completion: ((ResultCode) -> Unit)? = null,
    ) {
        startBannerAuction(adView, configId, widthDp, heightDp, bidderParams, video, adSizes, gpid, completion)
    }

    /**
     * [runBannerAuction], returning the Prebid ad unit. The unit watches
     * [adView] and fires the winning bid's billing notice (`burl`) once its
     * creative is on screen, so the caller must keep the unit for as long as
     * the ad is shown and call `destroy()` on it when the ad is replaced.
     */
    @Suppress("LongParameterList") // runBannerAuction's own parameters
    internal fun startBannerAuction(
        adView: AdManagerAdView,
        configId: String,
        widthDp: Int,
        heightDp: Int,
        bidderParams: Map<String, Any?> = emptyMap(),
        video: Boolean,
        adSizes: List<SellwildAdSizes.Size>,
        gpid: String?,
        completion: ((ResultCode) -> Unit)? = null,
    ): BannerAdUnit {
        val unit = if (video) {
            // Multiformat: request banner AND outstream video. GAM renders the
            // winning creative (video fill needs a GAM outstream line item).
            BannerAdUnit(configId, widthDp, heightDp, SellwildVideo.bannerVideoFormats()).apply {
                videoParameters = SellwildVideo.outstreamParameters()
            }
        } else {
            BannerAdUnit(configId, widthDp, heightDp)
        }
        // Additional banner sizes for the Prebid bid — `adSizes` is primary-first
        // (matching the ctor size), so applyPrebid drops the primary.
        if (adSizes.isNotEmpty()) SellwildAdSizes.applyPrebid(adSizes, unit)
        unit.bannerParameters = BannerParameters().apply {
            api = listOf(Signals.Api.MRAID_3, Signals.Api.OMID_1)
        }

        // Build imp-ext once: gpid (+ pbadslot) and bidder params together. Set
        // even when there are no bidder params, as long as a gpid is present.
        ortbExtJson(bidderParams, gpid)?.let { unit.setImpOrtbConfig(it) }

        // GAM draws the creative here, so Prebid cannot see it render. Without
        // this the winning bid's billing notice (`burl`) is never sent.
        unit.activatePrebidImpressionTracker(adView)

        val request = AdManagerAdRequest.Builder().build()
        val net = network
        net.fetchBannerDemand(unit, request) { result ->
            // Whether or not Prebid won, always trigger GAM load so GAM's own
            // demand can fill on no-bid.
            net.loadGam(adView, request)
            reportAuction(result, SellwildFailureComponent.BANNER, configId)
            completion?.invoke(result)
        }
        return unit
    }

    /**
     * Set partner-supplied external/extended user IDs, emitted as OpenRTB
     * `user.ext.eids` on every native Prebid auction.
     *
     * - Call once per user session, after [bootstrap] and before/at the first
     *   [SellwildAdView] load.
     * - Prebid Mobile does NOT persist eids across app restarts — re-set on launch.
     * - Delivery to each bidder is additionally governed by eid permissions in the
     *   Prebid Server stored request; by default Prebid Server forwards eids.
     * - Pass an empty list to clear previously set eids (e.g. on logout).
     */
    @JvmStatic
    fun setExternalUserIds(eids: List<SellwildEid>) {
        SellwildEidRegistry.setConsumer(eids)
    }

    /** Map SDK eids → Prebid [ExternalUserId] and push to global targeting. */
    internal fun applyEids(eids: List<SellwildEid>) {
        val mapped = eids.map { eid ->
            val uids = eid.uids.map { u ->
                ExternalUserId.UniqueId(u.id, u.atype).apply {
                    u.ext?.let { setExt(HashMap<String, Any>(it)) }
                }
            }
            ExternalUserId(eid.source, uids)
        }
        TargetingParams.setExternalUserIds(mapped)
    }

    /**
     * Set or update partner-supplied geo at runtime, emitted as OpenRTB
     * `device.geo` on subsequent native Prebid auctions. Use when location is
     * resolved or changes after [bootstrap]. Re-emits the combined ORTB config so
     * `app.publisher.id` is preserved. Pass null to clear geo.
     *
     * The value is also stored in [SellwildGeoStore.current], so other SDK
     * surfaces (e.g. the listings feed) and host-app code can read the current
     * geo — it is not confined to the Prebid auction path.
     */
    @JvmStatic
    fun setGeo(geo: SellwildGeo?) {
        SellwildGeoStore.current = geo
        applyGlobalOrtb()
    }

    /**
     * Emit one combined global ORTB config carrying `app.publisher.id` and
     * `device.geo`. setGlobalOrtbConfig is last-write-wins, so both live in a
     * single object.
     */
    private fun applyGlobalOrtb() {
        PrebidSetup.globalOrtb(resolvedPublisherId, resolvedCats, SellwildGeoStore.current?.toOrtbGeo())
            ?.let { TargetingParams.setGlobalOrtbConfig(it) }
    }

    // ── Helpers ────────────────────────────────────────────────────────────

    internal data class PrebidServerResolution(
        val url: String,
        val accountId: String,
        val timeout: Int = DEFAULT_TIMEOUT_MS,
    )

    /**
     * Per-config Prebid fields [bootstrap] applies (and re-applies when a later
     * config differs). null = "this config doesn't specify it".
     */
    internal data class PerConfigFields(
        val serverUrl: String? = null,
        val accountId: String? = null,
        val timeout: Int? = null,
        val bundleName: String? = null,
        val storeUrl: String? = null,
        val publisherId: String? = null,
        val cats: List<String>? = null,
        val creativeTimeoutMs: Int? = null,
    ) {
        /** Fill fields this value leaves null from [base]. */
        fun overlaying(base: PerConfigFields?): PerConfigFields = if (base == null) {
            this
        } else {
            PerConfigFields(
                serverUrl = serverUrl ?: base.serverUrl,
                accountId = accountId ?: base.accountId,
                timeout = timeout ?: base.timeout,
                bundleName = bundleName ?: base.bundleName,
                storeUrl = storeUrl ?: base.storeUrl,
                publisherId = publisherId ?: base.publisherId,
                cats = cats ?: base.cats,
                creativeTimeoutMs = creativeTimeoutMs ?: base.creativeTimeoutMs,
            )
        }
    }

    internal fun perConfigFields(config: SellwildConfig, remoteRoot: JSONObject?): PerConfigFields {
        val server = specifiedPrebidServer(config, remoteRoot)
        return PerConfigFields(
            serverUrl = server?.endpoint,
            accountId = server?.accountId,
            timeout = server?.timeout,
            bundleName = config.appBundleId,
            storeUrl = config.appStoreUrl,
            publisherId = resolvePublisherId(remoteRoot),
            // IAB content categories (IAB_CATS) → ORTB app.cat (content taxonomy /
            // brand-safety context, not consent). Safe to attach when set.
            cats = config.iabCats.takeIf { it.isNotEmpty() },
            creativeTimeoutMs = resolveCreativeTimeoutMs(remoteRoot),
        )
    }

    /**
     * How long a won banner creative may take to load before Prebid gives up on it
     * ("Creative factory Timeout"), from `MOBILE_CREATIVE_TIMEOUT_MS_ANDROID`, else
     * `MOBILE_CREATIVE_TIMEOUT_MS`. Prebid's own default (6000 ms) applies when
     * neither is set. On Android the clock runs until every asset on the ad's page
     * has loaded, so slower phones can miss it.
     *
     * Accepts a number or a numeric string, clamped to
     * [MIN_CREATIVE_TIMEOUT_MS, MAX_CREATIVE_TIMEOUT_MS]. Blank or invalid = unset.
     */
    internal fun resolveCreativeTimeoutMs(remoteRoot: JSONObject?): Int? =
        sequenceOf("MOBILE_CREATIVE_TIMEOUT_MS_ANDROID", "MOBILE_CREATIVE_TIMEOUT_MS")
            .mapNotNull { key ->
                when (val v = remoteRoot?.opt(key)) {
                    is Number -> v.toDouble()
                    is String -> v.trim().toDoubleOrNull()
                    else -> null // absent, JSON null or another type
                }
            }
            .firstOrNull { it > 0 } // NaN is not above 0
            ?.coerceIn(MIN_CREATIVE_TIMEOUT_MS.toDouble(), MAX_CREATIVE_TIMEOUT_MS.toDouble())
            ?.toInt()

    /**
     * Push [f] into Prebid targeting and re-emit the global ORTB config.
     * Caller holds [lock]. Null fields are left untouched.
     */
    private fun applyPerConfigFields(f: PerConfigFields, updateHost: Boolean) {
        f.accountId?.let { SellwildPrebid.setPrebidServerAccountId(it) }
        f.timeout?.let { SellwildPrebid.setTimeoutMillis(it) }
        f.creativeTimeoutMs?.let { SellwildPrebid.setCreativeFactoryTimeout(it) }
        // Host is otherwise only set by initializeSdk (one-time); the shaded
        // fork's CUSTOM host is a mutable singleton, so update it in place.
        if (updateHost) f.serverUrl?.let { com.sellwild.prebid.Host.createCustomHost(it) }

        // Populate ortb2.app so DSPs see in-app traffic, not web traffic.
        f.bundleName?.let { TargetingParams.setBundleName(it) }
        f.storeUrl?.let { TargetingParams.setStoreUrl(it) }

        // app.publisher.id must equal the sellers.json seller id (== schain
        // sid) for supply-chain coherence. No dedicated setter maps to
        // app.publisher.id, so inject it via the global ORTB config.
        // Capture the resolved publisher id + cats + declared geo, then emit ONE
        // combined global ORTB config (app.publisher.id + app.cat + device.geo).
        // setGlobalOrtbConfig is last-write-wins, so all live in a single
        // object; a later setGeo(...) re-emits it with updated geo.
        resolvedPublisherId = f.publisherId
        resolvedCats = f.cats
        appliedFields = f
        applyGlobalOrtb()
    }

    /**
     * Pull the OpenRTB app.publisher.id (== sellers.json seller id / schain sid)
     * from the raw CDN payload's top-level `PUBLISHER_ID` (fallback `SELLER_ID`).
     *
     * Reads the top-level key directly rather than the old `S2S_CONFIG` object
     * lookup: S2S_CONFIG ships as a raw String (a JS object-literal), so
     * `optJSONObject("S2S_CONFIG")` always returned null and the publisher id was
     * never set. Returns null when absent/empty, preserving today's behavior (no
     * app.publisher.id emitted) for partners without the key.
     *
     * Takes the already-parsed remoteJson root so bootstrap() and its siblings
     * don't each re-parse the same string.
     */
    internal fun resolvePublisherId(remoteRoot: JSONObject?): String? {
        val root = remoteRoot ?: return null
        val id = root.optString("PUBLISHER_ID", "").ifEmpty { root.optString("SELLER_ID", "") }
        return id.ifEmpty { null }
    }

    /**
     * Resolve the Prebid Server URL + account id + timeout, with Sellwild
     * defaults for anything the config doesn't specify. [remoteRoot] is the
     * already-parsed [SellwildConfig.remoteJson]; callers should parse once and
     * share it across resolvers to avoid duplicate work.
     */
    internal fun resolvePrebidServer(
        config: SellwildConfig,
        remoteRoot: JSONObject?,
    ): PrebidServerResolution {
        val s = specifiedPrebidServer(config, remoteRoot)
        return PrebidServerResolution(
            url = s?.endpoint ?: DEFAULT_PREBID_ENDPOINT,
            accountId = s?.accountId ?: config.partnerCode,
            timeout = s?.timeout ?: DEFAULT_TIMEOUT_MS,
        )
    }

    /**
     * Prebid Server fields the config actually specifies: typed
     * [SellwildConfig.prebidServer] wins, else the CDN `S2S_CONFIG` (string,
     * object or array — see [SellwildS2SConfig]). Null when neither is usable.
     */
    private fun specifiedPrebidServer(config: SellwildConfig, remoteRoot: JSONObject?): SellwildS2SConfig? {
        config.prebidServer?.let {
            return SellwildS2SConfig(accountId = it.accountId, endpoint = it.endpoint, timeout = it.timeout)
        }
        return SellwildS2SConfig.parse(remoteRoot?.opt("S2S_CONFIG"))
    }

    /**
     * Wrap CDN bidder params as `imp.ext.prebid.bidder` JSON, optionally with a
     * [gpid] (emitted as `imp.ext.gpid` + `imp.ext.data.pbadslot`). Delegates to
     * [SellwildGpid.impExtJson] so the `.both` and `.prebidOnly` paths build the
     * imp-ext through one construction point. Returns null when there is nothing
     * to set (no bidder params AND no gpid).
     */
    internal fun ortbExtJson(params: Map<String, Any?>, gpid: String? = null): String? =
        SellwildGpid.impExtJson(gpid, params)

    /** Resets the bootstrap latch, readiness, what bootstrap resolved and [network]. Tests only. */
    internal fun resetForTesting() {
        synchronized(lock) {
            didBootstrap = false
            prebidReady = false
            resolvedPublisherId = null
            resolvedCats = null
            appliedFields = null
            network = LiveAdNetwork
        }
    }
}

/**
 * Merges the two eid sources the SDK can carry — partner-supplied ("consumer")
 * eids from [SellwildPrebidMobile.setExternalUserIds], and SDK-resolved eids
 * (GrowthCode) — and pushes the union to Prebid's global targeting on every
 * change.
 *
 * Prebid's `TargetingParams.setExternalUserIds` is last-write-wins (it REPLACES
 * the whole set), so neither source can call it directly without clobbering the
 * other. This registry holds both buckets and re-emits the merge, with the
 * consumer bucket winning on a source conflict (a source present in `consumer`
 * fully suppresses GrowthCode's entry for that same source).
 */
internal object SellwildEidRegistry {
    private val lock = Any()
    private var consumer: List<SellwildEid> = emptyList()
    private var growthCode: List<SellwildEid> = emptyList()

    /** Partner-supplied eids (from the public setExternalUserIds). */
    fun setConsumer(eids: List<SellwildEid>) {
        synchronized(lock) { consumer = eids }
        push()
    }

    /** SDK-resolved eids (GrowthCode). Set by [SellwildGrowthCode]. */
    fun setGrowthCode(eids: List<SellwildEid>) {
        synchronized(lock) { growthCode = eids }
        push()
    }

    private fun push() {
        val merged = synchronized(lock) {
            val consumerSources = consumer.map { it.source }.toSet()
            consumer + growthCode.filter { it.source !in consumerSources }
        }
        SellwildPrebidMobile.applyEids(merged)
    }
}

/** One id value within a [SellwildEid] source. */
data class SellwildEidUid(
    /** The raw ID token from the provider. */
    val id: String,
    /** OpenRTB agent type: 1 = cookie/web, 2 = in-app device id, 3 = person-based. */
    val atype: Int,
    /** Optional provider-specific extension, e.g. mapOf("rtiPartner" to "TDID"). */
    val ext: Map<String, Any>? = null,
)

/** One identity source for user.ext.eids (e.g. "uidapi.com", "id5-sync.com"). */
data class SellwildEid(
    val source: String,
    val uids: List<SellwildEidUid>,
)
