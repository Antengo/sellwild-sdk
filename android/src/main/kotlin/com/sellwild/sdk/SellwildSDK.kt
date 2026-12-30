package com.sellwild.sdk

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.sellwild.sdk.core.ConfigFields
import com.sellwild.sdk.core.Fetch
import com.sellwild.sdk.core.RemoteValues
import com.sellwild.sdk.core.Resolved
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.timing.SellwildTiming
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * First-class entry point for configuring the Sellwild SDK.
 *
 * In 1.2.0+, partners can integrate the SDK with just a `partnerCode` and
 * `slug`. Everything else — listings URL, ad zones, app identity, refresh
 * intervals, waterfall partners, compliance flags — is fetched from the
 * Sellwild CDN.
 *
 * ```kotlin
 * val config = SellwildSDK.configure(
 *     partnerCode = "acme",
 *     slug = "acme-main"
 * )
 * ```
 *
 * Call it as often as you like: a config downloaded in the last 5 minutes is
 * returned from memory, and calls made together share one download. See
 * [SellwildConfigLoader].
 *
 * Every successful fetch is also saved to the app's private storage (one file
 * per `partnerCode` + `slug`, no expiry). When a later fetch fails — network
 * error, timeout, server error, or a body that isn't a JSON object — the call
 * applies that last good config instead, so ad zones and the ad stack survive
 * an offline or flaky launch.
 *
 * A 404 or 410 is different: the config was removed. That is authoritative —
 * the saved copy is deleted and defaults are returned.
 *
 * A 403 is ambiguous. The CDN answers 403 for a missing file, but a network
 * filter or a short CDN fault can answer 403 too. One 403 therefore keeps the
 * saved copy; only [DENIED_ANSWERS_BEFORE_GONE] of them in a row, across
 * launches, count as removed. Removing the CDN file still works as a kill
 * switch, a few launches later.
 *
 * Only when the fetch fails AND nothing was ever cached (e.g. the very first
 * launch is offline) does the call return a bare
 * `SellwildConfig(partnerCode = ...)` with deterministic defaults (the
 * listings endpoint is derived from `partnerCode`). Those defaults carry no ad
 * zones: listings can still load, but [SellwildFeedView] has no ad rows to
 * render and a [SellwildAdView] without a `zoneId` loads nothing until a later
 * [configure] succeeds. A failed fetch is reported once through logFailure
 * (config.fetch.*), whether or not a cached config stands in for it.
 */
@Suppress("TooManyFunctions") // configure() and its steps, each tested on its own
object SellwildSDK {

    /**
     * SDK version, stamped into analytics events (`attributes.sdkVersion`) and
     * the config-fetch User-Agent beacon. Keep in lockstep with the
     * `build.gradle.kts` version and the other platforms' version constants.
     */
    const val SDK_VERSION = "1.15.0"

    /** HTTP statuses that mean "this config was removed". */
    @Suppress("MagicNumber") // the HTTP statuses themselves, named by the doc above
    internal val GONE_STATUS_CODES = setOf(404, 410)

    /** The CDN's answer for a missing file, which other things can produce too. */
    internal const val DENIED_STATUS_CODE = 403

    /**
     * How many 403 answers in a row, counted across launches, mean the config
     * was removed. Fewer keep the saved copy.
     */
    internal const val DENIED_ANSWERS_BEFORE_GONE = 3

    /** Whether [count] 403 answers in a row mean the config was removed. */
    internal fun deniedMeansGone(count: Int): Boolean = count >= DENIED_ANSWERS_BEFORE_GONE

    /** Application Context, captured at app start by [SellwildInitProvider]. */
    @Volatile
    internal var appContext: Context? = null

    /**
     * Build a [SellwildConfig] by fetching `partnerCode/slug.json` from the
     * Sellwild CDN and applying it onto SDK defaults.
     *
     * @param partnerCode The partner identifier provisioned by Sellwild.
     * @param slug The CMS slug for this app's config (e.g. `"acme-main"`).
     * @param timeoutMs Network timeout in milliseconds. Default `5000`.
     * @param useCachedConfigFirst Default `false`. When `true`, nothing was
     *   downloaded in the last 5 minutes and a config is saved from an earlier
     *   download, return that one at once and download the
     *   current one in the background. The download is saved and is what the
     *   next `configure` call returns, so a change made by Sellwild reaches the
     *   app one `configure` call later. With nothing saved yet, the call waits
     *   for the download as usual.
     * @param overrides Optional lambda to override fields after the remote
     *   config is applied. Use this for app-controlled values (e.g.
     *   `appBundleId = context.packageName`).
     */
    suspend fun configure(
        partnerCode: String,
        slug: String,
        timeoutMs: Int = 5000,
        useCachedConfigFirst: Boolean = false,
        overrides: ((SellwildConfig) -> SellwildConfig)? = null,
    ): SellwildConfig = withContext(Dispatchers.IO) {
        // Partner first, before any fetch, so a config failure carries it. The remote flags
        // are those saved for this partner and slug until this call's config is known
        // (FAILURES.md 3.2.4), so a second configure() is not gated by another config's.
        SellwildFailures.setContext { it.copy(partnerCode = partnerCode, slug = slug) }
        val cacheDir = configCacheDir()
        applyFailureFlags(savedFlags(partnerCode, slug, cacheDir))
        val loaded = loader.load(
            partnerCode,
            slug,
            timeoutMs,
            useCachedConfigFirst,
            cacheDir,
            "android",
        )
        val config = overrides?.invoke(loaded) ?: loaded
        applyRuntimeContext(config, loaded.remoteJson, loader.takeFetchMs(partnerCode, slug))

        // Pre-warm Prebid Mobile + GMA as soon as we have a config, matching iOS
        // configure(). Idempotent (the first bootstrap initializes; later ones are
        // cheap), so an explicit prewarm() or the first ad load is harmless. Posted
        // to the main thread: SDK init and Targeting mutations are main-sensitive.
        appContext?.let { ctx ->
            Handler(Looper.getMainLooper()).post { SellwildPrebidMobile.bootstrap(ctx, config) }
        }
        config
    }

    /** Decides whether [configure] downloads or reuses; holds the recent config. */
    private val loader = SellwildConfigLoader(fetch = ::fetch)

    /**
     * The last-good-config cache in the app's private files dir. No Context (the init
     * provider didn't run): nothing is saved. A files dir that cannot be read: the same, reported.
     */
    private fun configCacheDir(): File? = runCatching {
        appContext?.filesDir?.let { SellwildConfigCache.directory(it) }
    }.onFailure { e ->
        SellwildFailures.log(
            code = SellwildFailureCode.STORAGE_READ_EXCEPTION,
            component = SellwildFailureComponent.STORAGE,
            severity = SellwildFailureSeverity.WARN,
            error = e,
            context = mapOf("op" to "config_cache"),
        )
    }.getOrNull()

    /**
     * Make the next [configure] call download the config again instead of
     * reusing one from the last 5 minutes. Configs already returned, and the
     * copy saved on disk for offline launches, are not touched.
     */
    fun clearRemoteConfigCache() = loader.clear()

    /**
     * For the React Native bridge, which builds its config in JavaScript: the
     * raw config JSON, found by the same rules as [configure], or null when
     * there is none (never downloaded, or removed by Sellwild). A callback, on
     * a background thread, because the bridge does not depend on coroutines.
     *
     * A failed download is reported here, as in [configure]. The JavaScript core
     * reads the fields, so it reports the values it could not use.
     */
    fun remoteConfigJson(
        partnerCode: String,
        slug: String,
        timeoutMs: Int,
        useCachedConfigFirst: Boolean,
        onResult: (String?) -> Unit,
    ) {
        SellwildFailures.setContext { it.copy(partnerCode = partnerCode, slug = slug) }
        bridgeScope.launch {
            val cacheDir = configCacheDir()
            applyFailureFlags(savedFlags(partnerCode, slug, cacheDir))
            val config = loader.load(
                partnerCode,
                slug,
                timeoutMs,
                useCachedConfigFirst,
                cacheDir,
                "react-native",
            )
            // The JavaScript core cannot see the download, so its time is recorded here.
            val flags = RemoteValues.parse(config.remoteJson).value
            applyFailureFlags(flags)
            recordFetchTime(flags, loader.takeFetchMs(partnerCode, slug))
            onResult(config.remoteJson)
        }
    }

    private val bridgeScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /**
     * What one request for the config file returned.
     *
     * @property fetchMs how long the answered download took, for the config.fetch timing;
     *   null when there was no usable answer.
     */
    internal class Fetched(
        val body: String?,
        val gone: Boolean,
        val denied: Boolean,
        val fetchMs: Long? = null,
    )

    /**
     * One request for the config file. The body is null on ANY failure (network error,
     * timeout or non-2xx), each reported here, once per download: calls that share a
     * download share its report.
     *
     * 404/410 = this config was removed (see [GONE_STATUS_CODES]). 403 may be that or a
     * passing refusal (see [DENIED_ANSWERS_BEFORE_GONE]).
     */
    private fun fetch(partnerCode: String, slug: String, timeoutMs: Int, platform: String): Fetched {
        val url = configUrl(partnerCode, slug)
        val started = SellwildTiming.monotonic()
        return runCatching {
            val connection = URL(url).openConnection() as HttpURLConnection
            connection.requestMethod = "GET"
            connection.connectTimeout = timeoutMs
            connection.readTimeout = timeoutMs
            // Version beacon: fires on every config download (independent of the
            // events kill switch) and lands in CloudFront cs(User-Agent) logs for
            // an installed-base census.
            connection.setRequestProperty("User-Agent", "SellwildSDK/$SDK_VERSION ($platform)")
            val status = connection.responseCode
            if (status in 200..299) {
                val body = connection.inputStream.use { String(it.readBytes(), Charsets.UTF_8) }
                Fetched(body, gone = false, denied = false, fetchMs = SellwildTiming.monotonic() - started)
            } else {
                // A missing config is a 403 from S3, not a 404.
                SellwildFailures.log(
                    code = SellwildFailureCode.CONFIG_FETCH_HTTP,
                    component = SellwildFailureComponent.REMOTE_CONFIG,
                    message = "HTTP $status",
                    httpStatus = status,
                    url = url,
                    context = mapOf("slug" to slug, "status" to status),
                )
                Fetched(null, gone = status in GONE_STATUS_CODES, denied = status == DENIED_STATUS_CODE)
            }
        }.getOrElse { e ->
            SellwildFailures.log(
                code = configFailureCode(e),
                component = SellwildFailureComponent.REMOTE_CONFIG,
                error = e,
                url = url,
                context = mapOf("slug" to slug, "timeoutMs" to timeoutMs),
            )
            Fetched(null, gone = false, denied = false)
        }
    }

    /**
     * The config saved by the last good download for this partner + slug,
     * applied as a fresh one would be, or null when nothing usable is saved.
     * Free of network and Context so it is unit-testable.
     */
    internal fun savedConfig(partnerCode: String, slug: String, cacheDir: File?): SellwildConfig? =
        cacheDir?.let { SellwildConfigCache.read(it, partnerCode, slug) }
            ?.let { applyBody(it, SellwildConfig(partnerCode = partnerCode)).getOrNull() }

    /**
     * The "fetched body or cached body" decision behind [configure], free of
     * network and Context so it is unit-testable: [resolveRemote]'s config. A fetched body
     * that could not be applied is reported here; the saved copy or the defaults that stand
     * in for it are not a second failure.
     */
    @Suppress("LongParameterList") // the key, the answer's three parts, and where the copy is kept
    internal fun resolveConfig(
        partnerCode: String,
        slug: String,
        fetchedBody: String?,
        cacheDir: File?,
        gone: Boolean = false,
        denied: Boolean = false,
    ): SellwildConfig {
        val resolved = resolveRemote(partnerCode, slug, fetchedBody, cacheDir, gone, denied)
        resolved.freshError?.let { e ->
            SellwildFailures.log(
                code = configFailureCode(e),
                component = SellwildFailureComponent.REMOTE_CONFIG,
                error = e,
                url = configUrl(partnerCode, slug),
                context = mapOf("slug" to slug),
            )
        }
        return resolved.config
    }

    /**
     * What [resolveRemote] decided: the [config] to use, and [freshError], why a fetched
     * body could not be applied ([resolveConfig] reports it; the cache is not a failure).
     */
    internal class RemoteResolution(val config: SellwildConfig, val freshError: Throwable? = null)

    /**
     * The "fetched body or cached body" decision:
     *
     *  - [fetchedBody] parses as a JSON object → apply it, and save it to
     *    [cacheDir] as the last good config for this [partnerCode] + [slug].
     *  - otherwise ([fetchedBody] is null — the fetch failed — or isn't a JSON
     *    object) → apply the cached body exactly as a fresh one would be.
     *  - no usable cache either → `SellwildConfig(partnerCode)` defaults.
     *  - [gone] (404/410): the CDN says the config was removed. Authoritative:
     *    the saved copy is deleted and defaults returned, so removing the CDN file
     *    works as a kill switch even for devices holding a saved copy.
     *  - [denied] (403): keep the saved copy, unless this is one of
     *    [DENIED_ANSWERS_BEFORE_GONE] in a row, which means removed.
     *
     * [cacheDir] null disables caching (no application Context). Never throws.
     */
    // One return per answer the doc lists; the same inputs as resolveConfig.
    @Suppress("ReturnCount", "LongParameterList")
    internal fun resolveRemote(
        partnerCode: String,
        slug: String,
        fetchedBody: String?,
        cacheDir: File?,
        gone: Boolean,
        denied: Boolean,
    ): RemoteResolution {
        val base = SellwildConfig(partnerCode = partnerCode)
        val deniedCount =
            if (denied && cacheDir != null) SellwildConfigCache.recordDenied(cacheDir, partnerCode, slug) else 0
        if (gone || deniedMeansGone(deniedCount)) {
            if (cacheDir != null) SellwildConfigCache.delete(cacheDir, partnerCode, slug)
            return RemoteResolution(base)
        }
        var freshError: Throwable? = null
        if (fetchedBody != null) {
            val fresh = applyBody(fetchedBody, base)
            fresh.getOrNull()?.let { config ->
                if (cacheDir != null) {
                    SellwildConfigCache.write(cacheDir, partnerCode, slug, fetchedBody)
                    SellwildConfigCache.clearDenied(cacheDir, partnerCode, slug)
                }
                return RemoteResolution(config)
            }
            freshError = fresh.exceptionOrNull()
        }
        return RemoteResolution(savedConfig(partnerCode, slug, cacheDir) ?: base, freshError)
    }

    /**
     * Apply a raw CDN payload onto [base]; a failure when [body] isn't a JSON object (or
     * apply threw). Stashes the raw payload so unmapped CDN keys (new bidders,
     * forward-compatible settings) stay readable via remoteJson without an SDK release.
     */
    private fun applyBody(body: String, base: SellwildConfig): Result<SellwildConfig> =
        runCatching { apply(JSONObject(body), base).copy(remoteJson = body) }

    /**
     * Once configure() has its config: the remote kill switches and debug, then the CMS values
     * it had to ignore or coerce (under those switches, and once per config text, so a config
     * reused from memory is not reported again), the partner, and the config fetch's timing
     * under this config's own TIMING_* values. [remoteJson] is the config as downloaded or
     * saved, before configure()'s overrides; [fetchMs] is null when nothing was downloaded.
     */
    private fun applyRuntimeContext(config: SellwildConfig, remoteJson: String?, fetchMs: Long?) {
        val flags = RemoteValues.parse(remoteJson).value
        SellwildFailures.setContext { it.copy(debug = config.debug) }
        applyFailureFlags(flags)
        // Only now, under the fetched config's own kill switches and sample rate, so a config
        // that turns events or failures off sends no report about itself (FAILURES.md 10.1;
        // core's configure() does the same). It still carries the partner configure() got.
        flags?.let { Resolved(Unit, ConfigFields.issues(it)).reportedOncePer(remoteJson) }
        SellwildFailures.setContext { it.copy(partnerCode = config.partnerCode) }
        recordFetchTime(flags, fetchMs)
    }

    /**
     * The values of the config the last good download saved, or null without one. A kill
     * switch in it holds before this run's config is in: the download can fail first.
     */
    private fun savedFlags(partnerCode: String, slug: String, cacheDir: File?): JSONObject? =
        cacheDir?.let { SellwildConfigCache.read(it, partnerCode, slug) }?.let { RemoteValues.parse(it).value }

    /** A config's own switches and sample rate for failure reports; the app's own override stays. */
    private fun applyFailureFlags(flags: JSONObject?) = SellwildFailures.setContext {
        it.copy(
            eventsEnabled = flags?.remoteValue("EVENTS_ENABLED"),
            failuresEnabled = flags?.remoteValue("FAILURES_ENABLED"),
            failuresSampleRate = flags?.remoteValue("FAILURES_SAMPLE_RATE"),
        )
    }

    /** Records how long a config download took, under that config's own TIMING values. */
    private fun recordFetchTime(flags: JSONObject?, fetchMs: Long?) {
        SellwildTiming.remote = flags
        fetchMs?.let { SellwildTiming.record("config.fetch", it) }
    }

    internal fun configUrl(partnerCode: String, slug: String) =
        "https://widget.sellwild.com/app/$partnerCode/$slug.json"

    /** The registry code for a config fetch that threw (FAILURES.md 4.1 reasons). */
    internal fun configFailureCode(e: Throwable): String = Fetch.codeFor(e, Fetch.CONFIG)

    /**
     * Pre-initialize the Prebid Mobile + Google Mobile Ads stack, so the first
     * `SellwildAdView.load()` doesn't absorb SDK init latency during its
     * readiness wait (recovering the first impression's header-bidding demand
     * on a slow cold start).
     *
     * Since 1.8.0 [configure] does this automatically (like iOS), so most apps
     * never need to call it. It's for configs built without [configure], or for
     * warming the stack even earlier. Idempotent: the first call initializes;
     * later calls are a cheap no-op.
     *
     * @param context Any Context; the application context is used internally.
     * @param config The config returned by [configure].
     * @return true if the ad stack is initialized (now or already), else false.
     */
    fun prewarm(context: Context, config: SellwildConfig): Boolean {
        // The first Context the SDK sees: failures held since configure() go out now.
        SellwildFailures.attach(context)
        return SellwildPrebidMobile.bootstrap(context, config)
    }

    /**
     * Whether sellwild.com links may carry the install ID: false for a user who refused tracking.
     * Asks Play Services, then calls [onResult] on a background thread. For the React Native
     * bridge, whose links are made in JavaScript; native links follow this by themselves.
     */
    fun mayLinkInstallId(context: Context, onResult: (Boolean) -> Unit) {
        val app = context.applicationContext
        CoroutineScope(Dispatchers.IO).launch { onResult(SellwildLinkId.ask(app)) }
    }

    /**
     * Maps CONSTANT_CASE CDN keys onto the corresponding [SellwildConfig]
     * fields. Public so the React Native bridge (separate Gradle module)
     * can rebuild a feed-ready config from the JS-resolved `remote` JSON
     * without re-fetching the CDN payload.
     */
    fun apply(raw: JSONObject, base: SellwildConfig): SellwildConfig {
        return base.copy(
            // Identity
            partnerCode = raw.optStringOrNull("CODE") ?: base.partnerCode,
            slug = raw.optStringOrNull("SLUG") ?: base.slug,
            name = raw.optStringOrNull("NAME") ?: base.name,
            // '' is how the CMS writes "unset": keep the base URL, as core does.
            listingsUrl = raw.optStringNonEmptyOrNull("LISTINGS") ?: base.listingsUrl,

            // Display
            title = raw.optStringOrNull("TITLE") ?: base.title,
            partnerUrl = raw.optStringOrNull("PARTNER_URL") ?: base.partnerUrl,
            col1 = raw.optStringOrNull("COL1") ?: base.col1,
            bhTag = raw.optStringOrNull("BH_TAG") ?: base.bhTag,
            linkText = raw.optStringOrNull("LINK_TEXT") ?: base.linkText,
            buyNowText = raw.optStringOrNull("BUY_NOW_TEXT") ?: base.buyNowText,
            titleColor = raw.optStringOrNull("TITLE_COLOR") ?: base.titleColor,
            linkColor = raw.optStringOrNull("LINK_COLOR") ?: base.linkColor,
            fontColor = raw.optStringOrNull("FONT_COLOR") ?: base.fontColor,
            priceColor = raw.optStringOrNull("PRICE_COLOR") ?: base.priceColor,
            priceFontColor = raw.optStringOrNull("PRICE_FONT_COLOR") ?: base.priceFontColor,
            marginBottom = raw.optIntOrNull("MARGIN_BOTTOM") ?: base.marginBottom,
            colors = raw.optStringListOrNull("COLORS") ?: base.colors,
            overlayTitle = raw.optBooleanOrNull("OVERLAY_TITLE") ?: base.overlayTitle,
            watermark = raw.optBooleanOrNull("WATERMARK") ?: base.watermark,
            watermarkTitle = raw.optStringOrNull("WATERMARK_TITLE") ?: base.watermarkTitle,

            // Ad zones
            bannerZid = raw.optStringOrNull("BANNER_ZID") ?: base.bannerZid,
            bottomBannerZid = raw.optStringOrNull("BOTTOM_BANNER_ZID") ?: base.bottomBannerZid,
            // Per-platform placement resolution (this mapper only ever runs on
            // Android — the Kotlin SDK — so RN hosts on Android resolve here
            // too). Three tiers, most specific first, per placement:
            //   1. per-placement per-platform (MOBILE_ZID_ANDROID / MOBILE_BANNER_ZID_ANDROID)
            //   2. platform-wide "ALL" (MOBILE_ZID_ALL_ANDROID — one value every
            //      mobile placement on this OS falls back to)
            //   3. shared base (MOBILE_ZID / MOBILE_BANNER_ZID)
            // Backward compatible: no suffixed key = today's behavior unchanged.
            mobileBannerZid = raw.optStringNonEmptyOrNull("MOBILE_BANNER_ZID_ANDROID")
                ?: raw.optStringNonEmptyOrNull("MOBILE_ZID_ALL_ANDROID")
                ?: raw.optStringOrNull("MOBILE_BANNER_ZID") ?: base.mobileBannerZid,
            mobileZids = raw.optStringListNonEmptyOrNull("MOBILE_ZID_ANDROID")
                ?: raw.optStringNonEmptyOrNull("MOBILE_ZID_ALL_ANDROID")?.let { listOf(it) }
                ?: raw.optStringListOrNull("MOBILE_ZID") ?: base.mobileZids,
            hideBannerTop = raw.optBooleanOrNull("HIDE_BANNER_TOP") ?: base.hideBannerTop,
            hideBannerBottom = raw.optBooleanOrNull("HIDE_BANNER_BOTTOM") ?: base.hideBannerBottom,
            gamTag = raw.optStringOrNull("GAM") ?: base.gamTag,
            disableGpt = raw.optBooleanOrNull("DISABLE_GPT") ?: base.disableGpt,
            adDisableDisplay = raw.optBooleanOrNull("AD_DISABLE_DISPLAY") ?: base.adDisableDisplay,

            // Refresh
            adRefreshMax = raw.optIntOrNull("AD_REFRESH_MAX") ?: base.adRefreshMax,
            adRefreshMaxMobile = raw.optIntOrNull("AD_REFRESH_MAX_MOBILE") ?: base.adRefreshMaxMobile,
            // AD_REFRESH_INTERVAL is milliseconds (matches web + TS core), and
            // `adRefreshIntervalMs` is milliseconds — store as-is (was ×1000).
            adRefreshIntervalMs = raw.optDoubleOrNull("AD_REFRESH_INTERVAL")
                ?.let { it.toLong() } ?: base.adRefreshIntervalMs,
            maxFailedAuctions = raw.optIntOrNull("MAX_FAILED_AUCTIONS") ?: base.maxFailedAuctions,

            // Compliance
            gppEnabled = raw.optBooleanOrNull("GPP_ENABLED") ?: base.gppEnabled,
            tcfVersion = raw.optIntOrNull("TCF_VERSION") ?: base.tcfVersion,
            iabCats = raw.optCsvStringListOrNull("IAB_CATS") ?: base.iabCats,

            // Mobile ad controls
            enableInterstitial = raw.optBooleanOrNull("ENABLE_INTERSTITIAL")
                ?: base.enableInterstitial,
            enableFullscreenVideo = raw.optBooleanOrNull("ENABLE_FULLSCREEN_VIDEO")
                ?: base.enableFullscreenVideo,
            interstitialsPerSession = raw.optIntOrNull("INTERSTITIALS_PER_SESSION")
                ?: base.interstitialsPerSession,
            videoTakeoversPerSession = raw.optIntOrNull("VIDEO_TAKEOVERS_PER_SESSION")
                ?: base.videoTakeoversPerSession,

            // App identity — per-platform override wins (APP_*_ANDROID), else shared, else base.
            // app.bundle must be the real Play package (com.acme.app), not the reverse-DNS
            // bundle, or demand can't match it; app.storeurl must be the Play link.
            appBundleId = raw.optStringOrNull("APP_BUNDLE_ID_ANDROID") ?: raw.optStringOrNull("APP_BUNDLE_ID") ?: base.appBundleId,
            appStoreUrl = raw.optStringOrNull("APP_STORE_URL_ANDROID") ?: raw.optStringOrNull("APP_STORE_URL") ?: base.appStoreUrl,

            // Third-party
            boltive = raw.optBooleanOrNull("BOLTIVE") ?: base.boltive,
            boltiveClientId = raw.optStringOrNull("BOLTIVE_CLIENT_ID") ?: base.boltiveClientId,
            lotame = raw.optBooleanOrNull("LOTAME") ?: base.lotame,

            // Debug
            debug = raw.optBooleanOrNull("DEBUG") ?: base.debug,
            pbsDebug = raw.optBooleanOrNull("PBS_DEBUG") ?: base.pbsDebug,
        )
    }
}

/**
 * A remote value as logFailure's pure core expects it: JSON null reads as absent.
 * Other values pass through raw (Boolean, Number, String, JSONObject ...); the
 * core coerces them (FAILURES.md 5.3, 5.4).
 */
private fun JSONObject.remoteValue(key: String): Any? = opt(key)?.takeIf { it != JSONObject.NULL }

// Only return a genuine JSON string. org.json's `optString` COERCES a JSONArray /
// JSONObject value to its literal `toString` ("[]" / "{}"), which then reads as a
// NON-empty scalar (e.g. a zone id) and gets forwarded to Prebid Server as a bogus
// stored-impression id. This bit MOBILE_BANNER_ZID: the CDN serializes an empty
// scalar zid as `[]`, `optString` turned it into the string "[]", and the banner
// auction 400'd with `No stored impression found for id: []`. Treat any non-string
// value as absent so an empty/array-typed field falls through to the null path
// (auction skipped) instead of requesting a garbage id.
private fun JSONObject.optStringOrNull(key: String): String? {
    if (!has(key) || isNull(key)) return null
    val v = opt(key)
    if (v is JSONArray || v is JSONObject) return null
    return optString(key)
}

/** The number at [key], 0 when it is not one ([ConfigFields] reports that), or null when it is absent. */
private fun JSONObject.optDoubleOrNull(key: String): Double? =
    if (has(key) && !isNull(key)) RemoteValues.number(opt(key)) ?: 0.0 else null

/** [optDoubleOrNull] as an Int; one too big is the biggest Int (optInt would keep its low bits). */
private fun JSONObject.optIntOrNull(key: String): Int? = optDoubleOrNull(key)?.toInt()

private fun JSONObject.optBooleanOrNull(key: String): Boolean? =
    if (has(key) && !isNull(key)) optBoolean(key) else null

private fun JSONObject.optStringListOrNull(key: String): List<String>? {
    if (!has(key) || isNull(key)) return null
    val arr = optJSONArray(key) ?: return null
    return List(arr.length()) { i -> arr.optString(i) }
}

/**
 * A string list that the CDN may ship as a JSON array OR a scalar string — a
 * single value ("IAB15") or comma-separated ("IAB15,IAB19"). Entries are
 * trimmed and blanks dropped. Used for IAB_CATS, whose live value is a string.
 */
private fun JSONObject.optCsvStringListOrNull(key: String): List<String>? {
    if (!has(key) || isNull(key)) return null
    val items = when (val v = opt(key)) {
        is JSONArray -> List(v.length()) { i -> v.optString(i) }
        is String -> v.split(",")
        else -> return null
    }
    return items.map { it.trim() }.filter { it.isNotEmpty() }
}

/** Like [optStringOrNull] but also treats an empty string as absent. */
private fun JSONObject.optStringNonEmptyOrNull(key: String): String? =
    optStringOrNull(key)?.ifEmpty { null }

/** Like [optStringListOrNull] but also treats an empty list as absent. */
private fun JSONObject.optStringListNonEmptyOrNull(key: String): List<String>? =
    optStringListOrNull(key)?.ifEmpty { null }
