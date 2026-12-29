package com.sellwild.sdk

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.AttributeSet
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.browser.customtabs.CustomTabsIntent
import com.google.android.gms.ads.AdListener
import com.google.android.gms.ads.AdSize as GmaAdSize
import com.google.android.gms.ads.LoadAdError
import com.google.android.gms.ads.admanager.AdManagerAdRequest
import com.google.android.gms.ads.admanager.AdManagerAdView
import org.json.JSONObject
import com.sellwild.prebid.AdSize as PrebidAdSize
import com.sellwild.prebid.api.exceptions.AdException
import com.sellwild.prebid.api.rendering.BannerView as PrebidBannerView
import com.sellwild.prebid.api.rendering.VideoView as PrebidVideoView
import com.sellwild.prebid.api.rendering.listeners.BannerViewListener

/**
 * Native banner ad view. As of 1.3.0 this view runs a Prebid Mobile auction
 * and renders into an [AdManagerAdView]. There is **no WebView** in the ad
 * path.
 *
 * As of 1.4.0 the view can be segmented by ad stack (see [SellwildAdStack]),
 * toggled remotely via `AD_STACK` / `AD_STACK_BY_ZONE`:
 *   - [SellwildAdStack.BOTH]        Prebid auction → GAM renders (only when the
 *                                   CMS sets it explicitly).
 *   - [SellwildAdStack.GAM_ONLY]    Plain GAM request, no Prebid auction.
 *   - [SellwildAdStack.PREBID_ONLY] Prebid's own rendering [PrebidBannerView],
 *                                   NO GAM request (and so no GAM request fees).
 *                                   The default when the stack is unknown; it
 *                                   needs a `zoneId` — without one [load]
 *                                   reports `onAdFailed` and requests nothing.
 *
 * Marketplace listings render natively too, via [SellwildFeedView] — the SDK
 * ships no WebView-based surfaces.
 *
 * Usage:
 * ```kotlin
 * val config = SellwildSDK.configure(context, "acme", "acme-acme")
 * val ad = SellwildAdView(context).apply {
 *     setup(config, AdSize.BANNER_320x50, zoneId = "43")
 * }
 * parent.addView(ad)
 * ad.load()
 * ```
 */
open class SellwildAdView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : FrameLayout(context, attrs, defStyleAttr) {

    interface Listener {
        fun onAdLoaded(adView: SellwildAdView) {}
        fun onAdImpression(adView: SellwildAdView, zoneId: String) {}
        fun onAdClicked(adView: SellwildAdView) {}
        fun onAdFailed(adView: SellwildAdView, message: String) {}
        /**
         * The ad rendered at [width]x[height] (dp). Fires on every render so a
         * host can resize its slot to the actual creative — the winning
         * multi-size banner, an outstream video, or the capped native template.
         * Enables dynamic sizing where the slot isn't a fixed banner (React
         * Native especially).
         */
        fun onAdResize(adView: SellwildAdView, width: Int, height: Int) {}

        /**
         * A house ad backfilled an empty slot (no-fill). NOT a paid impression —
         * report it separately. Fires only when the house backdrop is actually
         * visible. See [SellwildHouseAd].
         */
        fun onHouseAdImpression(adView: SellwildAdView, zoneId: String) {}

        /**
         * Boltive flagged and blanked the rendered creative (only when
         * `MOBILE_BOLTIVE_ENABLED` is on). The SDK shows the house backdrop and
         * re-auctions if the refresh cap allows; no host action is required.
         */
        fun onAdBlocked(adView: SellwildAdView, zoneId: String) {}
    }

    var listener: Listener? = null

    /**
     * Opt in to defensive layout self-healing for hosts that don't lay out this
     * view's children — React Native (esp. the New Architecture / Fabric interop)
     * and custom native wrappers that host this view. Those hosts size the view
     * they manage but skip the measure pass on natively-added children, so the
     * ad ends up 0-sized and fails the viewability check (width>0 + on-screen
     * rect) — no viewable impression, no burl. When enabled, if this view is
     * 0-sized while its parent has real bounds, it re-measures + lays itself out
     * to fill the parent. Guarded to that broken case, so a correctly-laid-out
     * host never triggers it. Also enabled remotely via
     * `MOBILE_LAYOUT_SELF_HEAL`; either source turns it on.
     */
    var layoutSelfHeal: Boolean = false

    /**
     * Per-surface guard for the once-only `view` and `firstAdViewed` events. A
     * standalone view keeps its own (surface = the view); [SellwildFeedView]
     * injects a single shared guard across all its ad rows (surface = the feed)
     * so exactly one of each fires per surface mount. See [SellwildFirstAdViewedGuard].
     */
    var firstAdViewedGuard = SellwildFirstAdViewedGuard()

    /**
     * Optional code-level ad-stack override. When set, wins over the remote
     * `AD_STACK` / `AD_STACK_BY_ZONE` config — intended for QA / testing.
     */
    var adStackOverride: SellwildAdStack? = null

    /**
     * Effective GPID override for this placement. When set, wins over the
     * remotely-resolved [SellwildGpid.resolveBase] base — the feed sets it to
     * inject the per-slot occurrence suffix (`base#n`). Standalone views leave
     * it null and auto-resolve the bare base. Internal — not a public RN-facing
     * prop; set before [setup]/[load] so the prebidOnly imp-ext picks it up.
     */
    var gpidOverride: String? = null

    /**
     * OpenRTB `banner.pos` for this placement (1 above the fold, 3 below), or
     * null to send none. The feed sets it per row when `MOBILE_BANNER_POS` is
     * on; set before [setup]. Only the Prebid-rendered stack sends it.
     */
    internal var bannerPosition: Int? = null

    /**
     * A listing the feed supplies as house-ad backfill when no CMS house image
     * (`HOUSE_AD_IMAGE`) is configured. Rendered only in the MREC slot — a
     * 320x50 banner is too small for a card. See [SellwildHouseAd].
     */
    var houseFallbackListing: SellwildListing? = null

    private lateinit var config: SellwildConfig
    private lateinit var adSize: AdSize
    private var zoneId: String? = null

    private var bannerView: AdManagerAdView? = null
    // The Prebid ad unit of the latest `.both` auction. Kept because it watches
    // the GAM banner and fires the winning bid's billing notice (`burl`).
    private var gamAuctionUnit: com.sellwild.prebid.AdUnit? = null
    // House-ad backdrop. Sits behind the paid creative and shows through only
    // when the slot is empty (no-fill, or the transient PREBID_ONLY refresh gap).
    private var houseView: SellwildHouseAdView? = null
    // The listing the backdrop shows, null for the CMS house image.
    private var houseListingId: String? = null
    /** The feed row this ad is in, sent with the detailed events. Null on its own. */
    internal var feedRow: Int? = null
    // Tells the slots of one surface apart in the detailed events.
    private val slotId = java.util.UUID.randomUUID().toString().take(8)
    // When the last request we started went out, until its result (elapsedRealtime).
    private var adRequestedAtMs: Long? = null
    private val viewSeenWatch = SellwildSeenWatch(this)
    private val adSeenWatch = SellwildSeenWatch(this)
    private var prebidBanner: PrebidBannerView? = null
    private var nativeAdView: SellwildNativeAdView? = null
    private var refreshHandler: Handler? = null
    private var refreshCount = 0
    // prebidOnly renders (initial + auto-refreshes). Caps Prebid's internal
    // auto-refresh at effectiveRefreshMax, which it otherwise ignores.
    private var prebidRefreshCount = 0
    // True once the prebidOnly BannerView has rendered a creative at least once.
    // Gates the reattach behavior: if we already have a rendered creative, a
    // reattach should keep it (so its viewability tracker can fire the
    // impression/burl) rather than discard it with a fresh auction.
    private var prebidHasRenderedCreative = false

    // When this slot last rendered an ad (SystemClock.elapsedRealtime). An old
    // one restarts the refresh cap: see restartRefreshBudgetIfStale.
    private var lastRenderAtMs: Long? = null
    // MOBILE_RENDER_RETRY: the one new request after a render failure.
    private var renderRetryHandler: Handler? = null
    private var renderRetryInFlight = false
    // Bidder of the creative on screen, sent with its click.
    private var renderedBidder: String? = null
    // MOBILE_LAZY_FIRST_LOAD: the first request waits for the slot to come near
    // the screen.
    private var firstLoadStarted = false
    private var lazyLoadPending = false
    private var lazyWatching = false
    private val lazyScrollListener = android.view.ViewTreeObserver.OnScrollChangedListener { checkLazyLoad() }
    private val lazyLayoutListener = android.view.ViewTreeObserver.OnGlobalLayoutListener { checkLazyLoad() }

    // The SellwildAdRules switches of the current config, parsed once per config.
    private var switchesSource: String? = null
    private var cachedSwitches: SellwildAdRules.Switches? = null
    private val switches: SellwildAdRules.Switches
        get() {
            val source = config.remoteJson
            cachedSwitches?.takeIf { switchesSource == source }?.let { return it }
            return SellwildAdRules.switches(source).also {
                cachedSwitches = it
                switchesSource = source
            }
        }

    // Boltive ad-quality monitor (remote-gated, default off). See SellwildBoltive.
    private val boltive = SellwildBoltiveController()
    // What the monitored creative was (bidder, or "gam") — the adBlocked action.
    private var boltiveSource = ""

    /**
     * Effective mobile refresh cap: the mobile-specific `AD_REFRESH_MAX_MOBILE`
     * when set, else the shared `AD_REFRESH_MAX` (matches iOS + web). Used to
     * gate both the GAM refresh timer and the prebidOnly auto-refresh so a
     * partner who sets only `AD_REFRESH_MAX` still gets refresh on both paths.
     */
    private val effectiveRefreshMax: Int
        get() = if (config.adRefreshMaxMobile > 0) config.adRefreshMaxMobile else config.adRefreshMax

    /**
     * Whether another prebidOnly auction fits the refresh cap. The budget is the
     * first render + up to [effectiveRefreshMax] refreshes; [prebidRefreshCount]
     * counts renders, so it's spent once the count exceeds the max (the same
     * point the render listener calls stopRefresh()).
     */
    private val hasPrebidRefreshBudget: Boolean
        get() = effectiveRefreshMax > 0 && prebidRefreshCount <= effectiveRefreshMax

    /**
     * Failed prebidOnly auctions in a row (no bids, offline, request timeout).
     * Prebid re-arms its refresh timer after every failure and the refresh cap
     * counts only renders, so without this a slot that keeps failing re-auctions
     * every interval for as long as it stays attached. Reset by a render, a
     * fresh load() and a reattach.
     */
    private var prebidFailedAuctions = 0

    // Cold-start guard: Prebid Mobile init is async and races the first load().
    // Wait up to ~1.2s (8 × 150ms) for init before falling back to GAM-only, so
    // the first impression isn't silently downgraded and loses Prebid demand.
    private var prebidWaitHandler: Handler? = null
    private var prebidWaitAttempts = 0
    private val maxPrebidWaitAttempts = 8
    private val prebidWaitIntervalMs = 150L

    /** The ad stack this view resolves to, given the current config + override. */
    val resolvedAdStack: SellwildAdStack
        get() = SellwildAdStack.resolve(config.remoteJson, zoneId, adStackOverride)

    /**
     * Native reuses the slot on PREBID_ONLY only: Prebid fetches demand and we
     * render the assets. On BOTH/GAM_ONLY a native creative would need GAM
     * native line items + a GADNativeAd renderer (ad-ops), so we fall through to
     * the banner path there.
     */
    private val nativeEnabled: Boolean
        get() = resolvedAdStack == SellwildAdStack.PREBID_ONLY &&
            SellwildNative.isEnabled(config.remoteJson, zoneId)

    /**
     * The banner size set for this placement — the [adSize] primary plus any
     * remote `BANNER_SIZES` / `BANNER_SIZES_BY_ZONE` fallbacks (primary first),
     * or `BANNER_SIZES_TABLET` on a tablet when set.
     */
    private val resolvedAdSizes: List<SellwildAdSizes.Size>
        get() = SellwildAdSizes.resolve(
            config.remoteJson,
            zoneId,
            SellwildAdSizes.Size(adSize.width, adSize.height),
            SellwildAdSizes.isTablet(resources.configuration.smallestScreenWidthDp),
        )

    /**
     * The GPID value applied to this placement's Prebid imp — [gpidOverride]
     * when the feed injected a suffixed value, else the remotely-resolved base.
     * Null → no gpid/pbadslot is set on the imp.
     */
    private val effectiveGpid: String?
        get() = gpidOverride ?: SellwildGpid.resolveBase(config.remoteJson, zoneId)

    fun setup(config: SellwildConfig, adSize: AdSize, zoneId: String? = null) {
        this.config = config
        this.adSize = adSize
        this.zoneId = zoneId
        SellwildAppState.install(context) // no-op unless the host removed our init provider
        SellwildAppState.shared.add(appStateListener)

        // Honor the CMS analytics kill switch (EVENTS_ENABLED) and stamp the
        // partner (attributes.code) so events attribute correctly — both before
        // any emit.
        SellwildEventQueue.shared(context).applySettings(config)

        when {
            nativeEnabled -> ensureNativeAdView()
            resolvedAdStack == SellwildAdStack.PREBID_ONLY -> ensurePrebidBanner()
            else -> ensureGamBanner()
        }
    }

    /**
     * Replace the config of a view that is already set up, without asking for
     * an ad: the one on screen stays and the refresh cadence carries on. The
     * new settings apply from the next request. For a different zone or size,
     * call [setup] and [load] instead. Does nothing before [setup].
     */
    fun updateConfig(config: SellwildConfig) {
        if (!::config.isInitialized) return
        this.config = config
        SellwildEventQueue.shared(context).applySettings(config)
        // Cheap after the first call; applies changed app-wide values (location).
        SellwildPrebidMobile.bootstrap(context, config)
    }

    /**
     * Run the ad path for the resolved stack and load an ad. Safe to call
     * multiple times; each call triggers a fresh load.
     */
    fun load() {
        if (!::config.isInitialized) {
            Log.w(TAG, "load() called before setup(); ignoring.")
            return
        }
        isPaused = false
        // Before anything that can hold the request back. Does nothing in a
        // feed, which has already sent its own.
        firstAdViewedGuard.viewEvent(SellwildFirstAdViewedGuard.Surface.AD)?.let {
            SellwildEventQueue.shared(context).track(it)
            viewSeenWatch.start { SellwildEventQueue.shared(context).track(firstAdViewedGuard.seenEvent()) }
        }
        if (isInBackground) {
            onForeground = OnForeground.LOAD
            return
        }
        onForeground = null
        if (defersFirstLoad()) return
        // Idempotent — first call wins, the rest are cheap.
        SellwildPrebidMobile.bootstrap(context, config)

        // Resolve GrowthCode identity (once per launch, throttled, off-main). No-op
        // unless enabled with a partner id; injects/merges eids into the auction.
        SellwildGrowthCode.resolveIfNeeded(context, config, zoneId)

        // Put the house-ad backdrop behind the slot before the paid creative
        // loads, so an empty slot (no-fill, or the PREBID_ONLY refresh teardown
        // gap) shows house inventory instead of a blank. The paid creative renders
        // on top and covers it, so the slot auto-reverts when fill returns.
        installHouseBackdrop()

        if (nativeEnabled) {
            loadPrebidNative()
            return
        }

        when (resolvedAdStack) {
            SellwildAdStack.PREBID_ONLY -> loadPrebidOnly()
            SellwildAdStack.GAM_ONLY -> loadGam(runAuction = false)
            SellwildAdStack.BOTH -> loadGam(runAuction = true)
        }
    }

    /**
     * The feed moved this view to another row of the same zone (a reused
     * holder). The refresh cap is per placement, so the new row starts with a
     * full one, its own GPID on the wire, and a clean failure streak. The ad on
     * screen stays and the refresh cadence carries on: nothing new is requested
     * unless this view had stopped (cap spent, or too many failed auctions), in
     * which case the new row would otherwise never get an ad of its own. With
     * refresh off (cap 0) nothing changes. Same as iOS `beginNewPlacement`.
     */
    internal fun beginNewPlacement(gpid: String?) {
        gpidOverride = gpid
        if (!::config.isInitialized || effectiveRefreshMax <= 0 || nativeEnabled) return
        when (resolvedAdStack) {
            SellwildAdStack.PREBID_ONLY -> {
                val banner = prebidBanner ?: return
                SellwildGpid.impExtJson(effectiveGpid)?.let { banner.setImpOrtbConfig(it) }
                applyBannerPosition(banner)
                val hadStopped = !hasPrebidRefreshBudget ||
                    reachedFailedAuctionCap(prebidFailedAuctions, config.maxFailedAuctions)
                prebidRefreshCount = 0
                prebidFailedAuctions = 0
                // Paused (detached, or by the host): resume() asks when it is back.
                val waiting = isPaused || isPausedForDetach || needsReloadOnResume || lazyLoadPending
                if (SellwildAdRules.asksAgainOnNewPlacement(hadStopped, waiting)) requestPrebidRefresh(SellwildAdRequestReason.NEW_ROW)
            }
            SellwildAdStack.BOTH, SellwildAdStack.GAM_ONLY -> {
                val hadStopped = refreshCount >= effectiveRefreshMax
                refreshCount = 0
                if (SellwildAdRules.asksAgainOnNewPlacement(hadStopped, isPaused || isPausedForDetach)) {
                    scheduleRefresh()
                }
            }
        }
    }

    // ── Lazy first load (MOBILE_LAZY_FIRST_LOAD, default OFF) ────────────────
    // Hold the first request until the slot is within about one screen of the
    // visible area, so a slot far down a long page does not ask for an ad the
    // reader may never reach. Off: load() asks at once, as before.

    /** True when load() must wait: the switch is on and the slot is far away. */
    private fun defersFirstLoad(): Boolean {
        if (firstLoadStarted) return false
        if (!switches.lazyFirstLoad || isNearScreen()) {
            firstLoadStarted = true
            lazyLoadPending = false
            stopLazyWatch()
            return false
        }
        lazyLoadPending = true
        startLazyWatch()
        return true
    }

    /** Laid out and within one screen of the visible area. */
    private fun isNearScreen(): Boolean {
        if (!isAttachedToWindow || !isLaidOut) return false
        val location = IntArray(2)
        getLocationOnScreen(location)
        return SellwildAdRules.isNearViewport(
            top = location[1],
            bottom = location[1] + height,
            screenHeight = resources.displayMetrics.heightPixels,
        )
    }

    private fun startLazyWatch() {
        if (lazyWatching || !isAttachedToWindow) return
        lazyWatching = true
        viewTreeObserver.addOnScrollChangedListener(lazyScrollListener)
        viewTreeObserver.addOnGlobalLayoutListener(lazyLayoutListener)
    }

    private fun stopLazyWatch() {
        if (!lazyWatching) return
        lazyWatching = false
        viewTreeObserver.removeOnScrollChangedListener(lazyScrollListener)
        viewTreeObserver.removeOnGlobalLayoutListener(lazyLayoutListener)
    }

    private fun checkLazyLoad() {
        if (!lazyLoadPending || isPaused) return
        if (isNearScreen()) load()
    }

    fun pause() {
        // Paused mid cold-start wait → the pending first auction is cancelled;
        // flag it so resume() re-issues load() instead of only restarting refresh.
        if (prebidWaitAttempts > 0 || onForeground == OnForeground.LOAD) needsReloadOnResume = true
        isPaused = true
        onForeground = null
        refreshHandler?.removeCallbacksAndMessages(null)
        refreshHandler = null
        prebidWaitHandler?.removeCallbacksAndMessages(null)
        prebidWaitHandler = null
        prebidWaitAttempts = 0
        renderRetryHandler?.removeCallbacksAndMessages(null)
        bannerView?.pause()
        prebidBanner?.stopRefresh()
    }

    fun resume() {
        if (!::config.isInitialized) {
            Log.w(TAG, "resume() called before setup(); ignoring.")
            return
        }
        isPaused = false
        if (isInBackground) {
            if (onForeground != OnForeground.LOAD) onForeground = OnForeground.RESUME
            return
        }
        onForeground = null
        if (needsReloadOnResume) {
            needsReloadOnResume = false
            load() // the first auction never completed (paused mid cold-start)
            return
        }
        if (lazyLoadPending) {
            // The first request has not been made yet: keep waiting for the slot
            // to come near the screen.
            startLazyWatch()
            checkLazyLoad()
            return
        }
        // The resume below asks again when the cap has room, so only reset it.
        restartRefreshBudgetIfStale(requestIfStopped = false)
        bannerView?.resume()
        // Restart the refresh cadence paused by pause(): our timer on the GAM
        // path. On prebidOnly, setting the delay alone doesn't re-arm — pause()'s
        // stopRefresh() latched the banner (the fork clears that only on a new bid
        // request), so re-issue loadAd() to actually resume the auto-refresh
        // cadence (parity with iOS resume()).
        when (resolvedAdStack) {
            SellwildAdStack.BOTH, SellwildAdStack.GAM_ONLY -> scheduleRefresh()
            SellwildAdStack.PREBID_ONLY ->
                // Only while the refresh cap has budget: once it is spent, a reattach
                // starts no new auction (with either flag) — the last creative stays.
                if (hasPrebidRefreshBudget && !nativeEnabled) {
                    // Default (flag off): re-issue loadAd() to un-latch the fork's
                    // refresh cadence — but this discards the current creative
                    // before its viewability tracker fires, so burl (the viewable
                    // impression) almost never fires on a scrolling feed.
                    // Flag on: keep the already-rendered creative so its tracker
                    // fires the impression/burl now that we're back on screen, and
                    // resume the cadence on a DELAYED refresh instead of an
                    // immediate re-auction. See MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH.
                    // Order matters: the cheap flag short-circuits before
                    // keepsPrebidCreativeOnReattach, which parses remoteJson — so a
                    // reattach with no rendered creative (common on fast scroll)
                    // skips the parse entirely.
                    // A reattach is a new chance to fill: clear the failure streak.
                    prebidFailedAuctions = 0
                    if (prebidHasRenderedCreative && keepsPrebidCreativeOnReattach) {
                        schedulePrebidRefresh()
                    } else {
                        requestPrebidAd(SellwildAdRequestReason.REATTACH)
                    }
                } else {
                    retryNoFillOnReattach()
                }
        }
    }

    /**
     * MOBILE_RETRY_NOFILL_ON_REATTACH (default OFF): with refresh off, a slot
     * whose request left it without an ad asks once more each time it comes
     * back on screen. No timer: one request per reattach.
     */
    private fun retryNoFillOnReattach() {
        if (!::config.isInitialized || nativeEnabled || resolvedAdStack != SellwildAdStack.PREBID_ONLY) return
        val enabled = switches.retryNoFillOnReattach
        if (!SellwildAdRules.retriesNoFillOnReattach(enabled, effectiveRefreshMax, prebidSlotFailed)) return
        prebidSlotFailed = false
        requestPrebidRefresh(SellwildAdRequestReason.REATTACH)
    }

    /**
     * MOBILE_REFRESH_BUDGET_RESET_MINUTES (default 0 = off): when this slot's
     * last render is older than that, its refresh cap starts again. Called when
     * the slot comes back on screen and when the app returns to the front.
     * [requestIfStopped]: also ask for an ad now if the cap had been spent.
     */
    private fun restartRefreshBudgetIfStale(requestIfStopped: Boolean) {
        if (!::config.isInitialized || effectiveRefreshMax <= 0 || nativeEnabled) return
        val resetMs = switches.refreshBudgetResetMs
        if (!SellwildAdRules.budgetResets(resetMs, lastRenderAtMs, android.os.SystemClock.elapsedRealtime())) return
        lastRenderAtMs = null // once per render
        when (resolvedAdStack) {
            SellwildAdStack.PREBID_ONLY -> {
                val hadStopped = !hasPrebidRefreshBudget
                prebidRefreshCount = 0
                if (hadStopped && requestIfStopped) requestPrebidRefresh(SellwildAdRequestReason.REATTACH)
            }
            SellwildAdStack.BOTH, SellwildAdStack.GAM_ONLY -> {
                val hadStopped = refreshCount >= effectiveRefreshMax
                refreshCount = 0
                if (hadStopped && requestIfStopped) scheduleRefresh()
            }
        }
    }

    /**
     * Whether a prebidOnly reattach should keep the already-rendered creative
     * (letting its viewability tracker fire the impression/burl) and resume the
     * refresh cadence on a delayed timer, instead of immediately re-auctioning
     * (which discards the creative before it can be counted).
     *
     * Remote-config gated; defaults to `false` (today's behavior) so it ships
     * dormant and can be validated per-partner from the CDN with no release.
     * Set `MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH: true` to enable.
     */
    private val keepsPrebidCreativeOnReattach: Boolean
        get() {
            if (!::config.isInitialized) return false
            val obj = config.remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return false
            if (!obj.has("MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH") ||
                obj.isNull("MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH")
            ) {
                return false
            }
            return when (val v = obj.get("MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH")) {
                is Boolean -> v
                is Number -> v.toInt() != 0
                is String -> v.lowercase() in setOf("1", "true", "yes", "on")
                else -> false
            }
        }

    /**
     * Resume the prebidOnly refresh cadence WITHOUT discarding the current
     * creative: wait one refresh interval, then re-auction. During the wait the
     * already-rendered creative stays on screen, so its viewability tracker can
     * fire the impression/burl. Only re-auctions if still attached and under the
     * refresh cap. Reuses the shared [refreshHandler]; never stacks callbacks.
     */
    private fun schedulePrebidRefresh() {
        if (!hasPrebidRefreshBudget) return
        val handler = refreshHandler ?: Handler(Looper.getMainLooper()).also { refreshHandler = it }
        handler.removeCallbacksAndMessages(null)
        val interval = config.adRefreshIntervalMs.coerceAtLeast(MIN_REFRESH_INTERVAL_MS)
        handler.postDelayed({
            if (isAttachedToWindow) requestPrebidRefresh(SellwildAdRequestReason.REFRESH)
        }, interval)
    }

    // ── Background pause (default ON) ────────────────────────────────────────
    // No ad requests while the app is in the background. Prebid already holds the
    // refresh of a slot that shows an ad until the slot is visible, but it skips
    // that check after a failed auction, so an empty slot kept asking every
    // interval. Such a slot stops here and asks again as soon as the app returns.
    // A slot with an ad is left alone: its creative stays, so it can still be
    // seen and counted. Set MOBILE_PAUSE_IN_BACKGROUND = false to opt out.

    /** What to do when the app returns, for a request held back in the background. */
    private enum class OnForeground { LOAD, RESUME, REFILL }

    private var onForeground: OnForeground? = null
    /** Between pause() and the next resume() or load(). */
    private var isPaused = false
    /** The last prebidOnly auction or render failed, so the slot has no ad. */
    private var prebidSlotFailed = false

    // A field, because SellwildAppState holds its listeners weakly.
    private val appStateListener = object : SellwildAppState.Listener {
        override fun onAppBackgrounded() {
            if (!isInBackground) return
            if (prebidWaitAttempts > 0) {
                // The first request is still waiting for Prebid to start: hold it.
                prebidWaitHandler?.removeCallbacksAndMessages(null)
                prebidWaitAttempts = 0
                onForeground = OnForeground.LOAD
            } else if (prebidSlotFailed) {
                holdPrebidRefill()
            }
        }

        override fun onAppForegrounded() {
            // A held request below asks by itself; otherwise ask here, but only
            // for a slot that is on screen and running.
            restartRefreshBudgetIfStale(
                requestIfStopped = onForeground == null && isAttachedToWindow && !isPaused,
            )
            val action = onForeground ?: return
            onForeground = null
            when (action) {
                OnForeground.LOAD -> load()
                OnForeground.RESUME -> resume()
                OnForeground.REFILL -> if (hasPrebidRefreshBudget) {
                    prebidFailedAuctions = 0 // a new chance to fill, like a reattach
                    requestPrebidAd(SellwildAdRequestReason.REATTACH)
                }
            }
        }
    }

    private val isInBackground: Boolean
        get() = SellwildAppState.shared.isBackground && pausesInBackground

    private val pausesInBackground: Boolean
        get() {
            val obj = config.remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return true
            if (!obj.has("MOBILE_PAUSE_IN_BACKGROUND") || obj.isNull("MOBILE_PAUSE_IN_BACKGROUND")) return true
            return when (val v = obj.get("MOBILE_PAUSE_IN_BACKGROUND")) {
                is Boolean -> v
                is Number -> v.toInt() != 0
                is String -> v.lowercase() in setOf("1", "true", "yes", "on")
                else -> true
            }
        }

    /** Stop Prebid's retry timer, and ask again when the app returns. */
    private fun holdPrebidRefill() {
        prebidBanner?.stopRefresh()
        if (!isPaused && onForeground == null) onForeground = OnForeground.REFILL
    }

    /**
     * A reattach is a new chance to fill: if the failed-auction cap stopped this
     * slot, clear the streak and ask again. Does nothing for a slot that is
     * still refreshing, or whose refresh cap is spent.
     */
    private fun restartAfterFailedAuctionStop() {
        if (!::config.isInitialized || nativeEnabled) return
        val stopped = reachedFailedAuctionCap(prebidFailedAuctions, config.maxFailedAuctions)
        if (!restartsOnReattach(stopped, hasPrebidRefreshBudget)) return
        prebidFailedAuctions = 0
        requestPrebidRefresh(SellwildAdRequestReason.REATTACH)
    }

    private fun requestPrebidRefresh(reason: SellwildAdRequestReason) {
        if (isInBackground) holdPrebidRefill() else requestPrebidAd(reason)
    }

    // ── Detached-refresh pause (default ON) ──────────────────────────────────
    // Pause the refresh cadence while this view is fully detached from the window
    // (recycled / in the RecyclerView pool) and resume on re-attach. A detached
    // view that keeps posting refresh load()s leaks the view/Activity and burns
    // never-rendered auctions (invalid traffic). ON by default; set
    // MOBILE_PAUSE_REFRESH_DETACHED = false to opt out. Off-screen-but-ATTACHED
    // refreshes are unaffected — this only gates FULLY-detached views.

    private var isPausedForDetach = false
    // Set when pause() interrupts an in-flight first auction (cold-start wait);
    // resume() then re-issues load() so the first impression isn't lost.
    private var needsReloadOnResume = false

    private val pausesRefreshWhenDetached: Boolean
        get() {
            if (!::config.isInitialized) return false
            val obj = config.remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return true
            if (!obj.has("MOBILE_PAUSE_REFRESH_DETACHED") || obj.isNull("MOBILE_PAUSE_REFRESH_DETACHED")) return true
            return when (val v = obj.get("MOBILE_PAUSE_REFRESH_DETACHED")) {
                is Boolean -> v
                is Number -> v.toInt() != 0
                is String -> v.lowercase() in setOf("1", "true", "yes", "on")
                else -> true
            }
        }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        viewSeenWatch.attachChanged(false)
        adSeenWatch.attachChanged(false)
        stopLayoutSelfHeal()
        stopLazyWatch()
        if (pausesRefreshWhenDetached && !isPausedForDetach) {
            isPausedForDetach = true
            pause()
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        viewSeenWatch.attachChanged(true)
        adSeenWatch.attachChanged(true)
        startLayoutSelfHealIfEnabled()
        if (pausesRefreshWhenDetached && isPausedForDetach) {
            isPausedForDetach = false
            resume()
        } else if (lazyLoadPending) {
            startLazyWatch()
            post { checkLazyLoad() } // after this attach's layout pass
        } else if (!pausesRefreshWhenDetached) {
            // Refresh isn't paused while detached, so no resume() runs on the way
            // back. A slot the failed-auction cap stopped still starts again here.
            restartRefreshBudgetIfStale(requestIfStopped = true)
            restartAfterFailedAuctionStop()
            retryNoFillOnReattach()
        }
    }

    // ── Layout self-heal (default OFF; see [layoutSelfHeal]) ──────────────────
    private var selfHealListener: android.view.ViewTreeObserver.OnGlobalLayoutListener? = null

    /** True when self-heal is enabled by the host property or remote config. */
    private fun isLayoutSelfHealEnabled(): Boolean {
        if (layoutSelfHeal) return true
        if (!::config.isInitialized) return false
        val obj = config.remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return false
        if (!obj.has("MOBILE_LAYOUT_SELF_HEAL") || obj.isNull("MOBILE_LAYOUT_SELF_HEAL")) return false
        return when (val v = obj.get("MOBILE_LAYOUT_SELF_HEAL")) {
            is Boolean -> v
            is Number -> v.toInt() != 0
            is String -> v.lowercase() in setOf("1", "true", "yes", "on")
            else -> false
        }
    }

    private fun startLayoutSelfHealIfEnabled() {
        if (selfHealListener != null || !isLayoutSelfHealEnabled()) return
        val l = android.view.ViewTreeObserver.OnGlobalLayoutListener { healLayoutIfCollapsed() }
        selfHealListener = l
        viewTreeObserver.addOnGlobalLayoutListener(l)
    }

    private fun stopLayoutSelfHeal() {
        selfHealListener?.let { viewTreeObserver.removeOnGlobalLayoutListener(it) }
        selfHealListener = null
    }

    /**
     * If this view is 0-sized while its parent has real bounds (the RN /
     * custom-wrapper case where the host didn't measure our children), force a
     * measure + layout to fill the parent. Converges: once sized, the guard is
     * false, so it won't re-fire.
     */
    private fun healLayoutIfCollapsed() {
        if (width != 0 && height != 0) return
        val p = parent as? View ?: return
        val w = p.width
        val h = p.height
        if (w <= 0 || h <= 0) return
        measure(
            View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY),
        )
        layout(0, 0, w, h)
    }

    fun destroy() {
        SellwildAppState.shared.remove(appStateListener)
        stopLazyWatch()
        viewSeenWatch.stop()
        adSeenWatch.stop()
        lazyLoadPending = false
        pause()
        boltive.stop()
        bannerView?.destroy()
        bannerView = null
        releaseGamAuctionUnit()
        prebidBanner?.destroy()
        prebidBanner = null
        prebidHasRenderedCreative = false
        nativeAdView?.destroy()
        nativeAdView = null
    }

    private fun releaseGamAuctionUnit() {
        gamAuctionUnit?.destroy()
        gamAuctionUnit = null
    }

    // ── House ad backdrop ────────────────────────────────────────────────────

    /**
     * Create (once) and populate the house-ad backdrop for this slot. Content
     * precedence: CMS house image → feed-supplied listing (MREC only) → nothing.
     * Called on every [load]; content is refreshed but the view is reused.
     */
    private fun installHouseBackdrop() {
        val creative = SellwildHouseAd.resolve(config.remoteJson, zoneId, adSize.width, adSize.height)
        val listing = houseFallbackListing
        val isMrec = adSize.width >= 300 && adSize.height >= 250
        if (!SellwildHouseAd.isEnabled(config.remoteJson) ||
            (creative == null && !(listing != null && isMrec))
        ) {
            houseView?.visibility = GONE
            return
        }

        val view = houseView ?: SellwildHouseAdView(context).also {
            houseView = it
            addView(it, 0) // behind any paid creative
        }
        view.visibility = VISIBLE

        if (creative != null) {
            view.onTap = { openHouseUrl(creative.clickUrl) }
            view.showImage(creative)
            houseListingId = null
        } else if (listing != null) {
            view.onTap = {
                SellwildEventQueue.shared(context).track(SellwildSurfaceEvents.listingClick(listing))
                openHouseUrl(listing.tapUrl(config.partnerCode, config.bhTag))
            }
            view.showListing(listing, config)
            houseListingId = listing.id
        }
    }

    /**
     * Fire the house-impression callback when the backdrop is actually visible.
     * The callback fires on every no-fill; the `houseAdImpression` event goes
     * once per row and listing (or image), as on web, while detailed events are on.
     */
    private fun recordHouseImpressionIfShowing() {
        val v = houseView ?: return
        if (v.visibility != VISIBLE) return
        SellwildEventQueue.shared(context).trackDetail {
            firstAdViewedGuard.houseAdImpression(feedRow, zoneId.orEmpty(), adSize.width, adSize.height, houseListingId)
        }
        listener?.onHouseAdImpression(this, zoneId.orEmpty())
    }

    /** Show/hide the house backdrop. Kept as a class method so the inherited
     *  View VISIBLE/GONE constants resolve unqualified — the ad-listener
     *  callbacks that toggle it are anonymous objects, not View subclasses. */
    private fun setHouseVisible(visible: Boolean) {
        houseView?.visibility = if (visible) VISIBLE else GONE
    }

    /** Best-effort, SDK-surface mute of auto-playing creative audio in this
     *  slot's WebView(s). No Prebid-fork dependency. See [SellwildAdAudioGuard]. */
    private fun applyAudioGuard() {
        SellwildAdAudioGuard.apply(this, config.remoteJson)
    }

    /**
     * Defense-in-depth against outstream audio, run on EVERY prebidOnly render
     * regardless of whether this zone requested video (a video creative can win
     * either way):
     *  1. Placement validation — [PrebidBannerView.getBidResponse]'s
     *     `isVideo()` (type-checks `ext.prebid.type`, falls back to sniffing the
     *     raw `adm` for VAST) tells us whether the winning bid is ACTUALLY video
     *     regardless of what `imp.video` we requested. On a mismatch (video won
     *     a zone that never enabled video — a bidder/stored-imp ignoring the
     *     request), report it via analytics for visibility.
     *  2. Direct player enforcement — unlike iOS, the shaded fork exposes no
     *     client-side mute CONFIG on the rendering path (no
     *     `VideoControlsConfiguration` equivalent); the only enforcement point
     *     is [PrebidVideoView.mute], found by walking [bannerView]'s own child
     *     hierarchy (mirrors [SellwildAdAudioGuard]'s WebView walk). The
     *     request-side `AutoPlaySoundOff` playback-method signal
     *     ([SellwildVideo.outstreamParameters]) is advisory only — bidders can
     *     ignore it — so this call is the actual enforcement, not the request.
     */
    private fun enforceVideoMuteAndValidatePlacement(bannerView: PrebidBannerView) {
        val expectedVideo = SellwildVideo.isEnabled(config.remoteJson, zoneId)
        val looksLikeVideo = runCatching { bannerView.bidResponse?.isVideo() }.getOrNull() == true
        if (!looksLikeVideo) return

        if (!expectedVideo) {
            if (config.debug) {
                Log.d("SellwildAdView", "[prebidOnly] placement mismatch — video creative won a banner-only zone ${zoneId.orEmpty()}")
            }
            SellwildEventQueue.shared(context).track("placementMismatch", label = zoneId.orEmpty())
        }

        val wantsSound = expectedVideo && SellwildVideo.soundEnabled(config.remoteJson, zoneId)
        for (videoView in videoViews(bannerView)) {
            videoView.mute(!wantsSound)
        }
    }

    /** Depth-first collect every [PrebidVideoView] in the subtree rooted at
     *  [root] (mirrors [SellwildAdAudioGuard]'s WebView walk). */
    private fun videoViews(root: View): List<PrebidVideoView> {
        if (root is PrebidVideoView) return listOf(root)
        if (root !is ViewGroup) return emptyList()
        val found = mutableListOf<PrebidVideoView>()
        for (i in 0 until root.childCount) {
            found.addAll(videoViews(root.getChildAt(i)))
        }
        return found
    }

    private fun openHouseUrl(url: String?) {
        // http/https only — the click URL is remote CMS config; never hand an
        // arbitrary scheme (intent:/market:/deep link) to an ACTION_VIEW intent.
        val uri = SellwildSafeUrl.external(url) ?: return
        runCatching { CustomTabsIntent.Builder().build().launchUrl(context, uri) }
    }

    // ── GAM path (.both / .gamOnly) ──────────────────────────────────────────

    private fun ensureGamBanner(): AdManagerAdView {
        // Tear down a Prebid-only banner / native view if we previously
        // rendered one.
        prebidBanner?.let {
            it.destroy()
            removeView(it)
            prebidBanner = null
            boltive.stop()
        }
        nativeAdView?.let { it.destroy(); removeView(it); nativeAdView = null }
        bannerView?.let { return it }

        // Capture lateinit property to satisfy Kotlin's null-safety in lambdas.
        val size = adSize
        val banner = AdManagerAdView(context).apply {
            // Multi-size: primary + any BANNER_SIZES fallbacks.
            SellwildAdSizes.applyGam(resolvedAdSizes, this)
            adUnitId = resolveGAMAdUnitID()
            adListener = bannerAdListener()
        }
        bannerView = banner

        // Reserve the widest/tallest size the auction may return (primary + any
        // BANNER_SIZES fallbacks) so a wider/taller fallback creative doesn't clip.
        val bound = SellwildAdSizes.boundingSize(resolvedAdSizes)
        val dp = context.resources.displayMetrics.density
        val widthPx = (bound.width * dp).toInt()
        val heightPx = (bound.height * dp).toInt()
        addView(banner, LayoutParams(widthPx, heightPx))
        return banner
    }

    private fun loadGam(runAuction: Boolean) {
        val banner = ensureGamBanner()

        // GMA forbids reassigning adUnitId on an existing AdManagerAdView.
        // setup() already set it from the initial config; if the resolved unit
        // changes (e.g. config swap between loads), the caller needs a fresh
        // SellwildAdView. We just leave the unit alone here.

        val configId = zoneId
        // Plain GAM: .gamOnly, or no zone to bid against — no auction, no waiting.
        if (!runAuction || configId.isNullOrEmpty()) {
            prebidWaitAttempts = 0
            noteAdRequest(gamRequestReason)
            banner.loadAd(AdManagerAdRequest.Builder().build())
            return
        }

        // .both with a zone to bid against, but Prebid Mobile's async init may
        // not have finished on a cold start (it races the first load()). Wait
        // briefly so the first impression isn't silently downgraded to GAM-only
        // and loses Prebid demand; fall back to plain GAM only if init is too
        // slow or has failed.
        if (!SellwildPrebidMobile.isReady()) {
            if (prebidWaitAttempts < maxPrebidWaitAttempts) {
                prebidWaitAttempts++
                val h = prebidWaitHandler
                    ?: Handler(Looper.getMainLooper()).also { prebidWaitHandler = it }
                h.postDelayed({ loadGam(runAuction) }, prebidWaitIntervalMs)
                return
            }
            // Init never came up in time — serve GAM so fill is still attempted.
            prebidWaitAttempts = 0
            noteAdRequest(gamRequestReason)
            banner.loadAd(AdManagerAdRequest.Builder().build())
            return
        }

        prebidWaitAttempts = 0
        val size = adSize
        // Bidder params are configured server-side in the stored imp. Don't send
        // CMS config inline — it includes non-bidder keys that PBS rejects
        // (parity with iOS, which sends empty bidder params).
        noteAdRequest(gamRequestReason)
        gamAuctionUnit?.destroy() // the ad it watched is being replaced
        gamAuctionUnit = SellwildPrebidMobile.startBannerAuction(
            adView = banner,
            configId = configId,
            widthDp = size.width,
            heightDp = size.height,
            video = SellwildVideo.isEnabled(config.remoteJson, zoneId),
            adSizes = resolvedAdSizes,
            gpid = effectiveGpid,
        )
    }

    // ── Prebid-only path (.prebidOnly) ───────────────────────────────────────

    private fun ensurePrebidBanner(): PrebidBannerView? {
        val configId = zoneId
        if (configId.isNullOrEmpty()) {
            // Prebid rendering needs a configId. We deliberately do NOT build a
            // GAM banner here — that would incur the GAM request fees that
            // .prebidOnly exists to avoid.
            return null
        }

        // Tear down a GAM banner / native view if we previously rendered one.
        bannerView?.let {
            it.destroy()
            removeView(it)
            bannerView = null
            boltive.stop()
        }
        releaseGamAuctionUnit()
        nativeAdView?.let { it.destroy(); removeView(it); nativeAdView = null }
        prebidBanner?.let { return it }

        // Capture lateinit property to satisfy Kotlin's null-safety in lambdas.
        val size = adSize

        // BannerView(context, configId, adSize) uses Prebid's standalone
        // rendering — it makes a Prebid Server bid request and renders the
        // winning creative itself, with no ad-server (GAM) call.
        val prebid = PrebidBannerView(
            context,
            configId,
            PrebidAdSize(size.width, size.height),
        ).apply {
            setBannerListener(prebidBannerListener())
            // Prebid's rendering banner owns its own auto-refresh.
            if (effectiveRefreshMax > 0) {
                setAutoRefreshDelay((config.adRefreshIntervalMs.coerceAtLeast(MIN_REFRESH_INTERVAL_MS) / 1000L).toInt())
            }
            // Multiformat: request banner AND outstream video on one imp when
            // enabled. The shaded fork (3.3.2-sw1) exposes setAdUnitFormats on the
            // rendering BannerView; the render path (DisplayView -> PrebidRenderer
            // -> PrebidDisplayView) renders whichever creative wins (VideoView for
            // a VAST bid, banner otherwise). Mirrors the iOS prebidOnly path.
            if (SellwildVideo.isEnabled(config.remoteJson, zoneId)) {
                setAdUnitFormats(SellwildVideo.bannerVideoFormats())
                setVideoParameters(SellwildVideo.outstreamParameters())
            }
            // Multi-size fallback for the Prebid-rendered banner (primary above).
            SellwildAdSizes.applyRendering(resolvedAdSizes, this)
            // GPID: emit imp.ext.gpid + imp.ext.data.pbadslot. This path sets no
            // bidder params (that's the .both auction ext), so only the gpid is
            // carried; null gpid → nothing is set. Verified the rendering
            // BannerView exposes setImpOrtbConfig(String) in fork 3.3.2.
            SellwildGpid.impExtJson(effectiveGpid)?.let { setImpOrtbConfig(it) }
        }
        applyBannerPosition(prebid)
        prebidBanner = prebid

        // Reserve the widest/tallest size the auction may return so a wider/
        // taller multi-size winner doesn't clip before it renders. Once the
        // creative renders, the sw3 fork surfaces the won size and
        // prebidBannerListener tightens this box down to it.
        val bound = SellwildAdSizes.boundingSize(resolvedAdSizes)
        val dp = context.resources.displayMetrics.density
        val widthPx = (bound.width * dp).toInt()
        val heightPx = (bound.height * dp).toInt()
        addView(prebid, LayoutParams(widthPx, heightPx))
        return prebid
    }

    /** Send `banner.pos` when the feed supplied one (MOBILE_BANNER_POS); else leave it unset. */
    private fun applyBannerPosition(banner: PrebidBannerView) {
        when (bannerPosition) {
            SellwildAdRules.POS_ABOVE_THE_FOLD ->
                banner.setAdPosition(com.sellwild.prebid.rendering.models.AdPosition.ABOVE_THE_FOLD)
            SellwildAdRules.POS_BELOW_THE_FOLD ->
                banner.setAdPosition(com.sellwild.prebid.rendering.models.AdPosition.BELOW_THE_FOLD)
            else -> Unit
        }
    }

    /**
     * Shrink the reserved multi-size prebidOnly slot to the creative that won.
     * The slot is reserved at the bounding box of all requested sizes; once the
     * sw3 fork surfaces the won size we resize the rendering banner to it so a
     * smaller winner (e.g. 320x50 in a 300x250 + 320x50 slot) doesn't leave
     * whitespace. No-op on a missing view or non-positive size.
     */
    private fun tightenPrebidSlot(widthDp: Int, heightDp: Int) {
        if (widthDp <= 0 || heightDp <= 0) return
        val pb = prebidBanner ?: return
        val dp = context.resources.displayMetrics.density
        pb.layoutParams = LayoutParams((widthDp * dp).toInt(), (heightDp * dp).toInt())
        pb.requestLayout()
    }

    private fun loadPrebidOnly() {
        val prebid = ensurePrebidBanner()
        if (prebid == null) {
            listener?.onAdFailed(
                this,
                "SellwildAdView resolved to PREBID_ONLY but has no zoneId; " +
                    "Prebid rendering requires a configId.",
            )
            return
        }
        // Cold-start guard (mirrors loadGam): Prebid init is async and races the
        // first load(). Unlike GAM we can't fall back to a GAM request, so a
        // premature loadAd() no-fills and leaves the slot blank. Wait briefly for
        // readiness, then load regardless once the wait budget is spent.
        if (!SellwildPrebidMobile.isReady() && prebidWaitAttempts < maxPrebidWaitAttempts) {
            prebidWaitAttempts++
            val h = prebidWaitHandler ?: Handler(Looper.getMainLooper()).also { prebidWaitHandler = it }
            h.postDelayed({ loadPrebidOnly() }, prebidWaitIntervalMs)
            return
        }
        prebidWaitAttempts = 0
        prebidRefreshCount = 0
        prebidFailedAuctions = 0
        prebidHasRenderedCreative = false
        prebidSlotFailed = false
        renderRetryInFlight = false
        requestPrebidAd(SellwildAdRequestReason.LOAD)
    }

    // ── Prebid native path (.prebidOnly + NATIVE_ENABLED) ────────────────────

    private fun ensureNativeAdView(): SellwildNativeAdView? {
        val configId = zoneId
        if (configId.isNullOrEmpty()) {
            // Native rendering needs a configId, same as PREBID_ONLY banners.
            return null
        }

        // Tear down banner render paths if we previously rendered one.
        bannerView?.let { it.destroy(); removeView(it); bannerView = null }
        releaseGamAuctionUnit()
        prebidBanner?.let { it.destroy(); removeView(it); prebidBanner = null }
        // Native assets render in our own views — nothing for Boltive to watch.
        boltive.stop()
        nativeAdView?.let { return it }

        val cap = SellwildNative.maxHeight(config.remoteJson, zoneId, fallback = adSize.height)
        val native = SellwildNativeAdView(context, config, configId, cap).apply {
            onLoaded = {
                val self = this@SellwildAdView
                // Native creative filled — hide the house backdrop so it can't
                // bleed through the transparent native template (parity with the
                // GAM/prebid banner paths, whose opaque creatives cover it).
                self.setHouseVisible(false)
                self.applyAudioGuard()
                self.listener?.onAdLoaded(self)
                // Native fills to the (capped) height; report it so the host
                // slot resizes to the template rather than clipping.
                self.listener?.onAdResize(self, adSize.width, cap)
                self.listener?.onAdImpression(self, self.zoneId.orEmpty())
                self.emitAdRender()
            }
            onClick = {
                val self = this@SellwildAdView
                self.listener?.onAdClicked(self)
                SellwildEventQueue.shared(self.context).track(SellwildSurfaceEvents.adClick(self.zoneId))
            }
            onFailed = { message ->
                val self = this@SellwildAdView
                self.listener?.onAdFailed(self, message)
                self.emitAdError(message)
                // Native no-fill — the house backdrop (installed in load()) is
                // still showing, so record it as a house impression, matching the
                // banner no-fill callbacks. No-op unless the house view is visible.
                self.recordHouseImpressionIfShowing()
            }
        }
        nativeAdView = native
        addView(native, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        return native
    }

    private fun loadPrebidNative() {
        val native = ensureNativeAdView()
        if (native == null) {
            listener?.onAdFailed(
                this,
                "SellwildAdView resolved to native but has no zoneId; " +
                    "Prebid native rendering requires a configId.",
            )
            return
        }
        // Cold-start guard (mirrors loadPrebidOnly): native fetchDemand can race
        // Prebid init, and native is one-shot (no auto-refresh/retry) — a premature
        // no-fill strands the slot on house/blank for its lifetime. Wait briefly
        // for readiness, then load regardless once the wait budget is spent.
        if (!SellwildPrebidMobile.isReady() && prebidWaitAttempts < maxPrebidWaitAttempts) {
            prebidWaitAttempts++
            val h = prebidWaitHandler ?: Handler(Looper.getMainLooper()).also { prebidWaitHandler = it }
            h.postDelayed({ loadPrebidNative() }, prebidWaitIntervalMs)
            return
        }
        prebidWaitAttempts = 0
        noteAdRequest(SellwildAdRequestReason.LOAD)
        native.load()
    }

    // ── Internals ──────────────────────────────────────────────────────────

    /**
     * Every ad request the SDK starts comes through here, right before it goes
     * out. The surface's first one sends `firstAdViewed`, as the web widget does
     * when an auction starts: on GAM_ONLY the plain Google request stands in.
     */
    private fun noteAdRequest(reason: SellwildAdRequestReason) {
        val q = SellwildEventQueue.shared(context)
        firstAdViewedGuard.auctionStartEvents().forEach { q.track(it) }
        adRequestedAtMs = android.os.SystemClock.elapsedRealtime()
        q.trackDetail {
            SellwildEventFields(
                "adRequest", reason.key, zoneId.orEmpty(), slotAttributes() + ("stack" to resolvedAdStack.eventName),
            )
        }
    }

    private val gamRequestReason: SellwildAdRequestReason
        get() = if (refreshCount > 0) SellwildAdRequestReason.REFRESH else SellwildAdRequestReason.LOAD

    private fun requestPrebidAd(reason: SellwildAdRequestReason) {
        val prebid = prebidBanner ?: return
        noteAdRequest(reason)
        prebid.loadAd()
    }

    /** Which slot of which surface, for the detailed events. */
    private fun slotAttributes(): Map<String, Any?> = firstAdViewedGuard.attributes() + buildMap {
        put("slot", slotId)
        feedRow?.let { put("row", "$it") }
    }

    /**
     * Added to an ad result while `MOBILE_EVENTS_DETAIL` is on: the slot, and
     * `ms` since the request, unless Prebid started it.
     */
    private fun takeResultDetail(): Map<String, Any?> {
        val requestedAt = adRequestedAtMs
        adRequestedAtMs = null
        if (!SellwildEventQueue.shared(context).detail) return emptyMap()
        val ms = requestedAt?.let { mapOf("ms" to "${android.os.SystemClock.elapsedRealtime() - it}") }.orEmpty()
        return slotAttributes() + ms
    }

    private fun emitAdError(message: String?) {
        adSeenWatch.stop()
        SellwildEventQueue.shared(context).track(
            "adError", action = message, label = zoneId.orEmpty(), attributes = takeResultDetail().ifEmpty { null },
        )
    }

    /** Emit `adRenderSucceeded`: an ad was drawn, on every render and refresh. */
    private fun emitAdRender(bidder: String? = null, cpm: Double? = null, widthDp: Int = 0, heightDp: Int = 0) {
        val q = SellwildEventQueue.shared(context)
        // Bidder, bid CPM and size where Prebid drew the ad and so knows the
        // winner — the same fields the web widget sends.
        val size = if (widthDp > 0 && heightDp > 0) mapOf("size" to "${widthDp}x$heightDp") else emptyMap()
        q.track(
            "adRenderSucceeded",
            action = bidder,
            label = zoneId.orEmpty(),
            amount = cpm?.takeIf { it > 0 },
            attributes = (takeResultDetail() + size).ifEmpty { null },
        )
        if (!q.detail) return adSeenWatch.stop()
        adSeenWatch.start {
            q.trackDetail { SellwildEventFields("adSeen", bidder, zoneId.orEmpty(), slotAttributes()) }
        }
    }

    // ── Boltive (ad quality) ─────────────────────────────────────────────────

    /** Monitor this render with Boltive when the policy allows it. */
    private fun monitorWithBoltive(
        view: View,
        widthDp: Int,
        heightDp: Int,
        network: SellwildBoltive.Network,
        tag: SellwildBoltiveController.Tag,
        source: String,
    ) {
        val monitored = boltive.renderDidSucceed(
            bannerView = view,
            widthDp = widthDp,
            heightDp = heightDp,
            network = network,
            remoteJson = config.remoteJson,
            zoneId = zoneId,
            tag = tag,
            debug = config.debug,
        ) { blocked -> handleBoltiveBlock(blocked) }
        if (monitored) boltiveSource = source
    }

    /**
     * Boltive blanked a flagged creative. Hide it, show the house backdrop
     * instead of a blank slot, report it, then re-auction if the refresh cap
     * has budget (the reload counts against the cap). The next successful
     * render makes the banner visible again.
     */
    private fun handleBoltiveBlock(blocked: View) {
        // Ignore a late callback for a banner we've since torn down.
        if (blocked !== bannerView && blocked !== prebidBanner) return
        Log.w(TAG, "[Boltive] creative blocked — zone ${zoneId.orEmpty()}, source $boltiveSource")
        blocked.visibility = View.INVISIBLE
        adSeenWatch.stop()
        setHouseVisible(true)
        listener?.onAdBlocked(this, zoneId.orEmpty())
        SellwildEventQueue.shared(context).track("adBlocked", action = boltiveSource, label = zoneId.orEmpty())
        recordHouseImpressionIfShowing()
        if (isPausedForDetach) return
        if (blocked === bannerView) {
            refreshHandler?.removeCallbacksAndMessages(null)
            val maxRefresh = effectiveRefreshMax
            if (maxRefresh <= 0 || refreshCount >= maxRefresh) return
            refreshCount++
            load()
        } else if (hasPrebidRefreshBudget) {
            requestPrebidRefresh(SellwildAdRequestReason.RETRY)
        }
    }

    private fun bannerAdListener() = object : AdListener() {
        override fun onAdLoaded() {
            val self = this@SellwildAdView
            // Visible again after a Boltive block (handleBoltiveBlock hides it).
            self.bannerView?.visibility = View.VISIBLE
            // Paid creative rendered — hide the house backdrop so a transparent
            // or smaller-than-slot creative can't bleed through (re-shown on a
            // later no-fill). Mirrors the native path; don't rely on the creative
            // being opaque and full-slot.
            self.setHouseVisible(false)
            self.applyAudioGuard()
            self.listener?.onAdLoaded(self)
            // Report the actual rendered creative size so multi-size fallbacks
            // (e.g. a 320x50 win in a 300x250 request) resize the host slot.
            self.bannerView?.adSize?.let { self.listener?.onAdResize(self, it.width, it.height) }
            self.listener?.onAdImpression(self, self.zoneId.orEmpty())
            self.lastRenderAtMs = android.os.SystemClock.elapsedRealtime()
            self.emitAdRender()
            // GAM path: Boltive reads advertiser/creative/line item from the GMA
            // ResponseInfo itself.
            self.bannerView?.let { gam ->
                self.monitorWithBoltive(
                    gam,
                    gam.adSize?.width ?: self.adSize.width,
                    gam.adSize?.height ?: self.adSize.height,
                    SellwildBoltive.Network.GAM,
                    SellwildBoltiveController.Tag(adUnitId = gam.adUnitId.orEmpty()),
                    source = "gam",
                )
            }
            scheduleRefresh()
        }

        override fun onAdFailedToLoad(error: LoadAdError) {
            val self = this@SellwildAdView
            // No-fill — surface the house backdrop (re-shown in case a prior fill
            // hid it) so the slot isn't blank, then record the house impression.
            self.setHouseVisible(true)
            self.listener?.onAdFailed(self, error.message)
            self.emitAdError(error.message)
            self.recordHouseImpressionIfShowing()
            scheduleRefresh()
        }

        override fun onAdClicked() {
            val self = this@SellwildAdView
            self.listener?.onAdClicked(self)
            SellwildEventQueue.shared(self.context).track(SellwildSurfaceEvents.adClick(self.zoneId))
        }
    }

    private fun prebidBannerListener() = object : BannerViewListener {
        override fun onAdLoaded(bannerView: PrebidBannerView?) {
            val self = this@SellwildAdView
            // Cap prebidOnly auto-refresh at effectiveRefreshMax. Prebid's internal
            // auto-refresh is otherwise unbounded (unlike the counted GAM path).
            // Fires on the initial render + each refresh; stop once the budget is
            // spent. Fails safe: if this stops firing on refresh, behavior is today's.
            if (self.effectiveRefreshMax > 0) {
                self.prebidRefreshCount++
                if (self.prebidRefreshCount > self.effectiveRefreshMax) bannerView?.stopRefresh()
            }
            if (self.config.debug) android.util.Log.d("SellwildAdView", "[prebidOnly] rendered — zone ${self.zoneId.orEmpty()}")
            self.prebidFailedAuctions = 0
            self.prebidSlotFailed = false
            self.renderRetryInFlight = false
            self.lastRenderAtMs = android.os.SystemClock.elapsedRealtime()
            if (self.onForeground == OnForeground.REFILL) self.onForeground = null // filled meanwhile
            self.prebidHasRenderedCreative = true
            // Visible again after a Boltive block (handleBoltiveBlock hides it).
            bannerView?.visibility = View.VISIBLE
            // Paid creative rendered — hide the house backdrop so a transparent or
            // smaller-than-slot creative can't bleed through. NOTE: Prebid's
            // rendering banner self-refreshes with a teardown gap the backdrop used
            // to cover; that gap now shows the slot background briefly instead of
            // house inventory. Acceptable vs. the bleed-through it prevents, and
            // only affects PREBID_ONLY with refresh enabled.
            self.setHouseVisible(false)
            self.applyAudioGuard()
            bannerView?.let { self.enforceVideoMuteAndValidatePlacement(it) }
            self.listener?.onAdLoaded(self)
            // sw3 fork getters surface the winning creative size, so tighten the
            // reserved multi-size bounding box to what actually rendered and
            // report it. Falls back to the primary when the bid has no size.
            val response = bannerView?.bidResponse
            val bidder = response?.targeting?.get("hb_bidder")
            val reported = SellwildAdSizes.Size(bannerView?.creativeWidth ?: 0, bannerView?.creativeHeight ?: 0)
            val rendered = SellwildAdSizes.renderedSize(reported, SellwildAdSizes.Size(self.adSize.width, self.adSize.height))
            if (rendered != reported) {
                // A bid with no w/h. Report it so we can see which bidders send them.
                if (self.config.debug) android.util.Log.w("SellwildAdView", "[prebidOnly] bid has no size (reported ${reported.width}x${reported.height}) — bidder ${bidder ?: "?"}, zone ${self.zoneId.orEmpty()}; using ${rendered.width}x${rendered.height}")
                SellwildEventQueue.shared(self.context).track("adSizeMissing", action = bidder ?: "unknown", label = self.zoneId.orEmpty())
            }
            val w = rendered.width
            val h = rendered.height
            self.tightenPrebidSlot(w, h)
            self.listener?.onAdResize(self, w, h)
            self.listener?.onAdImpression(self, self.zoneId.orEmpty())
            self.renderedBidder = bidder
            self.emitAdRender(bidder, response?.winningBid?.price, w, h)
            bannerView?.let { pb ->
                val bid = response?.winningBid
                self.monitorWithBoltive(
                    pb, w, h,
                    SellwildBoltive.Network.PREBID,
                    SellwildBoltiveController.Tag(
                        adUnitId = self.zoneId.orEmpty(),
                        advertiserId = bid?.adomain?.firstOrNull(),
                        creativeId = bid?.crid,
                        campaignId = bid?.cid,
                        sspRefreshCode = bidder,
                    ),
                    source = bidder ?: "prebid",
                )
            }
        }

        override fun onAdDisplayed(bannerView: PrebidBannerView?) {}

        override fun onAdFailed(bannerView: PrebidBannerView?, exception: AdException?) {
            val self = this@SellwildAdView
            // Loud on purpose: this is how we diagnose why .prebidOnly renders blank.
            if (self.config.debug) android.util.Log.w("SellwildAdView", "[prebidOnly] failed to render — zone ${self.zoneId.orEmpty()}: ${exception?.message}")
            // No-fill — surface the house backdrop (re-shown in case a prior fill
            // hid it) so the slot isn't blank, then record the house impression.
            self.setHouseVisible(true)
            // Stop refreshing after maxFailedAuctions failed auctions in a row.
            // Prebid arms the next refresh before calling this listener, so
            // stopRefresh() here cancels it. A reattach or load() starts again.
            val auctionFailed = isFailedAuction(exception?.message)
            val wasRetry = self.renderRetryInFlight
            self.renderRetryInFlight = false
            if (auctionFailed) {
                self.prebidFailedAuctions++
                if (reachedFailedAuctionCap(self.prebidFailedAuctions, self.config.maxFailedAuctions)) {
                    if (self.config.debug) android.util.Log.d("SellwildAdView", "[prebidOnly] ${self.prebidFailedAuctions} failed auctions in a row — refresh stopped, zone ${self.zoneId.orEmpty()}")
                    bannerView?.stopRefresh()
                }
            }
            self.prebidSlotFailed = true
            self.scheduleRenderRetry(auctionFailed, wasRetry)
            if (self.isInBackground) self.holdPrebidRefill()
            self.listener?.onAdFailed(self, exception?.message ?: "Prebid ad failed")
            self.emitAdError(exception?.message)
            self.recordHouseImpressionIfShowing()
        }

        override fun onAdClicked(bannerView: PrebidBannerView?) {
            val self = this@SellwildAdView
            self.listener?.onAdClicked(self)
            SellwildEventQueue.shared(self.context).track(SellwildSurfaceEvents.adClick(self.zoneId, self.renderedBidder))
        }

        override fun onAdClosed(bannerView: PrebidBannerView?) {}
    }

    /**
     * MOBILE_RENDER_RETRY (default OFF): a won creative failed to render, so
     * ask once more about a second later. One retry per failure: if the retry
     * fails to render too, the slot waits for its normal refresh.
     */
    private fun scheduleRenderRetry(auctionFailed: Boolean, wasRetry: Boolean) {
        val retries = SellwildAdRules.retriesAfterRenderFailure(
            enabled = switches.renderRetry,
            auctionFailed = auctionFailed,
            wasRetry = wasRetry,
            attached = isAttachedToWindow,
            paused = isPaused,
            inBackground = SellwildAppState.shared.isBackground,
            refreshMax = effectiveRefreshMax,
            hasRefreshBudget = hasPrebidRefreshBudget,
        )
        if (!retries) return
        val handler = renderRetryHandler ?: Handler(Looper.getMainLooper()).also { renderRetryHandler = it }
        handler.removeCallbacksAndMessages(null)
        handler.postDelayed({
            // Still on screen, running and in front a second later.
            if (isAttachedToWindow && !isPaused && !SellwildAppState.shared.isBackground) {
                renderRetryInFlight = true
                requestPrebidAd(SellwildAdRequestReason.RETRY)
            }
        }, SellwildAdRules.RENDER_RETRY_DELAY_MS)
    }

    private fun scheduleRefresh() {
        // Detached (paused for detach): a GAM load that lands after pause() must
        // not re-arm refresh on an off-window view — resume() restarts it.
        if (isPausedForDetach) return
        val maxRefresh = effectiveRefreshMax
        if (maxRefresh <= 0 || refreshCount >= maxRefresh) return

        val handler = refreshHandler ?: Handler(Looper.getMainLooper()).also { refreshHandler = it }
        handler.removeCallbacksAndMessages(null) // never stack refresh callbacks (resume()/re-load)
        // Floor the interval so a mis-scaled AD_REFRESH_INTERVAL (a seconds value
        // read as ms) can't fire a sub-second refresh storm.
        val interval = config.adRefreshIntervalMs.coerceAtLeast(MIN_REFRESH_INTERVAL_MS)
        handler.postDelayed({
            refreshCount++
            load()
        }, interval)
    }

    /**
     * Resolve the GAM ad unit ID. Order of preference:
     *   1. `config.gamTag` (the real GAM ad unit path provisioned by the CMS).
     *   2. `config.remoteJson["GAM"]` raw passthrough, if set.
     *   3. A size-appropriate Google test ad unit — partners notice their
     *      CMS is missing a `GAM` field in production.
     */
    private fun resolveGAMAdUnitID(): String = resolveGAMAdUnitID(config, adSize)

    companion object {
        private const val TAG = "SellwildAdView"

        /** Floor for the GAM manual-refresh timer — storm guard against a
         *  mis-scaled AD_REFRESH_INTERVAL (a seconds value read as ms). */
        private const val MIN_REFRESH_INTERVAL_MS = 10_000L

        // Google-provided test ad units. /6499/example/banner only fills 320x50;
        // mrec / leaderboard / etc. need their own test units or they no-fill.
        internal const val GAM_TEST_AD_UNIT_BANNER = "/6499/example/banner"
        internal const val GAM_TEST_AD_UNIT_ADAPTIVE = "/21775744923/example/adaptive-banner"

        /**
         * Resolve the GAM ad unit ID. Order of preference:
         *   1. `config.gamTag` (the real GAM ad unit path provisioned by the CMS).
         *   2. `config.remoteJson["GAM"]` raw passthrough, if set.
         *   3. A size-appropriate Google test ad unit (320x50 → banner test
         *      unit, everything else → adaptive-banner test unit which fills
         *      MREC / leaderboard / large sizes).
         */
        internal fun resolveGAMAdUnitID(config: SellwildConfig, adSize: AdSize? = null): String {
            config.gamTag?.takeIf { it.isNotEmpty() }?.let { return it }

            config.remoteJson?.let { raw ->
                runCatching {
                    val obj = JSONObject(raw)
                    val gam = obj.optString("GAM", "")
                    if (gam.isNotEmpty()) return gam
                }
            }

            val testUnit = if (adSize != null && adSize.width == 320 && adSize.height == 50) {
                GAM_TEST_AD_UNIT_BANNER
            } else {
                GAM_TEST_AD_UNIT_ADAPTIVE
            }

            if (config.debug) {
                android.util.Log.w(
                    TAG,
                    "No GAM ad unit configured. Falling back to Google's test ad " +
                        "unit `$testUnit`. Set `GAM` in your CMS config " +
                        "to enable production fill.",
                )
            }
            return testUnit
        }
    }
}

/**
 * Whether a prebidOnly failure was the auction itself (no bids, offline, bid
 * request timeout or error), as opposed to a won creative that failed to render.
 * Render failures don't count toward [SellwildConfig.maxFailedAuctions]: on slow
 * phones they are common and the next auction often renders.
 */
internal fun isFailedAuction(message: String?): Boolean {
    val m = message ?: return true
    // Prebid's render failures all name the creative ("Creative factory
    // Timeout", "Creative Timeout", ...); everything else is the auction.
    return !m.contains("creative", ignoreCase = true)
}

/** True once [failures] in a row reach [max]. A max of 0 or less never caps. */
internal fun reachedFailedAuctionCap(failures: Int, max: Int): Boolean = max > 0 && failures >= max

/**
 * Whether a slot coming back on screen asks for an ad again: only one the
 * failed-auction cap stopped, and only while its refresh cap still has room. A
 * slot that is still refreshing needs nothing, and a spent one keeps its last ad.
 */
internal fun restartsOnReattach(stoppedByFailures: Boolean, hasRefreshBudget: Boolean): Boolean =
    stoppedByFailures && hasRefreshBudget
