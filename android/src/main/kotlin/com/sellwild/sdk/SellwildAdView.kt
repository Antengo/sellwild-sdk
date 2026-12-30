package com.sellwild.sdk

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.AttributeSet
import android.view.View
import android.widget.FrameLayout
import com.google.android.gms.ads.AdListener
import com.google.android.gms.ads.LoadAdError
import com.google.android.gms.ads.admanager.AdManagerAdRequest
import com.google.android.gms.ads.admanager.AdManagerAdView
import com.sellwild.prebid.api.exceptions.AdException
import com.sellwild.prebid.api.rendering.listeners.BannerViewListener
import com.sellwild.prebid.rendering.models.AdPosition
import com.sellwild.sdk.core.AdDecisions
import com.sellwild.sdk.core.AdFlags
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.failures.SellwildLog
import com.sellwild.sdk.guards.SellwildViews
import com.sellwild.prebid.AdSize as PrebidAdSize
import com.sellwild.prebid.api.rendering.BannerView as PrebidBannerView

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

    // Set by setup(). Until then [isSetUp] is false and load()/resume() refuse to run; the
    // placeholders below are never used to load an ad.
    private var config = SellwildConfig(partnerCode = "")
    private var adSize = AdSize.BANNER_320x50
    private var zoneId: String? = null
    private var isSetUp = false

    /** The zone as the listener and events carry it: "" when there is none. */
    private val zoneLabel: String get() = zoneId.orEmpty()

    private var bannerView: AdManagerAdView? = null

    // The Prebid ad unit of the latest `.both` auction. Kept because it watches
    // the GAM banner and fires the winning bid's billing notice (`burl`).
    private var gamAuctionUnit: com.sellwild.prebid.AdUnit? = null

    /** House-ad backdrop, behind the paid creative. */
    private val house = SellwildHouseBackdrop(this, config = { config }, zoneId = { zoneId })

    private val selfHeal = SellwildLayoutSelfHeal(this)

    /** The feed row this ad is in, sent with the detailed events. Null on its own. */
    internal var feedRow: Int? = null

    /** This slot's analytics events. */
    private val slotEvents = SellwildAdSlotEvents(
        this,
        object : SellwildAdSlotEvents.Slot {
            override val zone: String get() = zoneLabel
            override val row: Int? get() = feedRow
            override val stack: SellwildAdStack get() = resolvedAdStack
            override val guard: SellwildFirstAdViewedGuard get() = firstAdViewedGuard
        },
    )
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

    /** MOBILE_RENDER_RETRY: the one new request after a render failure. */
    private val renderRetry = SellwildRenderRetry(
        this,
        isPaused = { background.isPaused },
        ask = { requestPrebidAd(SellwildAdRequestReason.RETRY) },
    )

    /** MOBILE_LAZY_FIRST_LOAD: the first request waits for the slot to come near the screen. */
    private val lazyLoad = SellwildLazyFirstLoad(this, mayLoad = { !background.isPaused }, load = ::load)

    // The SellwildAdRules switches of the current config, parsed once per config.
    private val switchesReader = SellwildAdRules.SwitchesReader()
    private val switches: SellwildAdRules.Switches get() = switchesReader.of(config.remoteJson)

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
        get() = AdDecisions.refreshMax(config.adRefreshMaxMobile, config.adRefreshMax)

    /**
     * Whether another prebidOnly auction fits the refresh cap. The budget is the
     * first render + up to [effectiveRefreshMax] refreshes; [prebidRefreshCount]
     * counts renders, so it's spent once the count exceeds the max (the same
     * point the render listener calls stopRefresh()).
     */
    private val hasPrebidRefreshBudget: Boolean
        get() = AdDecisions.hasPrebidRefreshBudget(prebidRefreshCount, effectiveRefreshMax)

    /**
     * Failed prebidOnly auctions in a row (no bids, offline, request timeout).
     * Prebid re-arms its refresh timer after every failure and the refresh cap
     * counts only renders, so without this a slot that keeps failing re-auctions
     * every interval for as long as it stays attached. Reset by a render, a
     * fresh load() and a reattach.
     */
    private val failedAuctions = FailedAuctionStreak()

    // Cold-start guard: Prebid Mobile init is async and races the first load().
    // Wait up to ~1.2s (8 × 150ms) for init before falling back to GAM-only, so
    // the first impression isn't silently downgraded and loses Prebid demand
    // (AdDecisions.coldStart). Running out of time is reported (ad.prebid_init.timeout).
    private var prebidWaitHandler: Handler? = null
    private var prebidWaitAttempts = 0

    /** The GMA and Prebid calls that need a device or the network ([SellwildPrebidMobile.network]). */
    private val network: SellwildAdNetwork get() = SellwildPrebidMobile.network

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
        isSetUp = true
        config.claimFailurePartner()
        SellwildAppState.install(context) // no-op unless the host removed our init provider
        SellwildAppState.shared.add(background)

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
        if (!isSetUp) return
        this.config = config
        config.claimFailurePartner()
        SellwildEventQueue.shared(context).applySettings(config)
        // Cheap after the first call; applies changed app-wide values (location).
        SellwildPrebidMobile.bootstrap(context, config)
    }

    /**
     * Run the ad path for the resolved stack and load an ad. Safe to call
     * multiple times; each call triggers a fresh load.
     */
    fun load() {
        if (!isSetUp) return reportNoSetup()
        slotEvents.surfaceLoads()
        if (background.holds(SellwildBackgroundHold.Action.LOAD) || lazyLoad.defers(switches.lazyFirstLoad)) return
        slotEvents.loadStarts()
        // Idempotent — first call wins, the rest are cheap.
        SellwildPrebidMobile.bootstrap(context, config)

        // Resolve GrowthCode identity (once per launch, throttled, off-main). No-op
        // unless enabled with a partner id; injects/merges eids into the auction.
        SellwildGrowthCode.resolveIfNeeded(context, config, zoneId)

        // Put the house-ad backdrop behind the slot before the paid creative
        // loads, so an empty slot (no-fill, or the PREBID_ONLY refresh teardown
        // gap) shows house inventory instead of a blank. The paid creative renders
        // on top and covers it, so the slot auto-reverts when fill returns.
        house.install(adSize, houseFallbackListing)

        when {
            nativeEnabled -> loadPrebidNative()
            resolvedAdStack == SellwildAdStack.PREBID_ONLY -> loadPrebidOnly()
            else -> loadGam(runAuction = resolvedAdStack == SellwildAdStack.BOTH)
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
        if (!isSetUp || effectiveRefreshMax <= 0 || nativeEnabled) return
        if (resolvedAdStack == SellwildAdStack.PREBID_ONLY) {
            prebidBanner?.let { beginNewPrebidPlacement(it) }
            return
        }
        val hadStopped = refreshCount >= effectiveRefreshMax
        refreshCount = 0
        if (SellwildAdRules.asksAgainOnNewPlacement(hadStopped, isPausedForNow)) scheduleRefresh()
    }

    private fun beginNewPrebidPlacement(banner: PrebidBannerView) {
        SellwildGpid.impExtJson(effectiveGpid)?.let { banner.setImpOrtbConfig(it) }
        banner.applyPosition(bannerPosition)
        val hadStopped = !hasPrebidRefreshBudget || failedAuctions.hasReached(config.maxFailedAuctions)
        prebidRefreshCount = 0
        failedAuctions.reset()
        val waiting = isPausedForNow || needsReloadOnResume || lazyLoad.isPending
        if (SellwildAdRules.asksAgainOnNewPlacement(hadStopped, waiting)) {
            background.refresh(SellwildAdRequestReason.NEW_ROW)
        }
    }

    /** Detached, or paused by the host: resume() asks when it is back. */
    private val isPausedForNow: Boolean get() = background.isPaused || isPausedForDetach

    fun pause() {
        // Paused mid cold-start wait → the pending first auction is cancelled;
        // flag it so resume() re-issues load() instead of only restarting refresh.
        if (background.pause() || prebidWaitAttempts > 0) needsReloadOnResume = true
        refreshHandler?.removeCallbacksAndMessages(null)
        refreshHandler = null
        cancelPrebidWait()
        renderRetry.cancel()
        bannerView?.pause()
        prebidBanner?.stopRefresh()
    }

    /**
     * Starts refresh again after [pause], or loads if the first load never finished. Does nothing
     * before [setup]: the host's first onResume usually comes before the config is here.
     */
    fun resume() {
        if (!isSetUp || background.holds(SellwildBackgroundHold.Action.RESUME)) return
        when {
            needsReloadOnResume -> {
                needsReloadOnResume = false
                load() // the first auction never completed (paused mid cold-start)
            }
            // The first request has not been made yet: keep waiting for the slot
            // to come near the screen.
            lazyLoad.isPending -> lazyLoad.resume()
            else -> resumeRefresh()
        }
    }

    /** [resume] for a slot whose first request has gone out. */
    private fun resumeRefresh() {
        // The resume below asks again when the cap has room, so only reset it.
        restartRefreshBudgetIfStale(requestIfStopped = false)
        bannerView?.resume()
        // Restart the refresh cadence paused by pause(): our timer on the GAM
        // path. On prebidOnly, setting the delay alone doesn't re-arm — pause()'s
        // stopRefresh() latched the banner (the fork clears that only on a new bid
        // request), so re-issue loadAd() to actually resume the auto-refresh
        // cadence (parity with iOS resume()).
        //
        // prebidOnly runs only while the refresh cap has budget: once it is spent, a
        // reattach starts no new auction (with either flag) and the last creative stays.
        // Flag off (default): re-issue loadAd() to un-latch the fork's refresh cadence —
        // but this discards the current creative before its viewability tracker fires,
        // so burl (the viewable impression) almost never fires on a scrolling feed.
        // Flag on: keep the already-rendered creative so its tracker fires the
        // impression/burl now that we're back on screen, and resume the cadence on a
        // DELAYED refresh instead of an immediate re-auction. See
        // MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH. The cheap rendered-creative flag is
        // checked before the remote flag (a parse), so a reattach with no rendered
        // creative (common on fast scroll) skips the parse.
        // A reattach is a new chance to fill: clear the failure streak.
        val stack = if (resolvedAdStack == SellwildAdStack.PREBID_ONLY) AdDecisions.Stack.PREBID_ONLY else AdDecisions.Stack.GAM
        when (
            AdDecisions.resume(
                stack = stack,
                hasRefreshBudget = hasPrebidRefreshBudget,
                nativeEnabled = { nativeEnabled },
                hasRenderedCreative = prebidHasRenderedCreative,
                keepCreative = { keepsPrebidCreativeOnReattach },
            )
        ) {
            AdDecisions.Resume.SCHEDULE_REFRESH -> scheduleRefresh()
            AdDecisions.Resume.KEEP_CREATIVE -> {
                failedAuctions.reset()
                schedulePrebidRefresh()
            }
            AdDecisions.Resume.RELOAD_PREBID -> {
                failedAuctions.reset()
                requestPrebidAd(SellwildAdRequestReason.REATTACH)
            }
            AdDecisions.Resume.NOTHING -> retryNoFillOnReattach()
        }
    }

    /**
     * MOBILE_RETRY_NOFILL_ON_REATTACH (default OFF): with refresh off, a slot
     * whose request left it without an ad asks once more each time it comes
     * back on screen. No timer: one request per reattach.
     */
    private fun retryNoFillOnReattach() {
        if (!isSetUp || nativeEnabled || resolvedAdStack != SellwildAdStack.PREBID_ONLY) return
        val enabled = switches.retryNoFillOnReattach
        if (!SellwildAdRules.retriesNoFillOnReattach(enabled, effectiveRefreshMax, background.isEmpty)) return
        background.slotRenewed()
        background.refresh(SellwildAdRequestReason.REATTACH)
    }

    /**
     * MOBILE_REFRESH_BUDGET_RESET_MINUTES (default 0 = off): when this slot's
     * last render is older than that, its refresh cap starts again. Called when
     * the slot comes back on screen and when the app returns to the front.
     * [requestIfStopped]: also ask for an ad now if the cap had been spent.
     */
    private fun restartRefreshBudgetIfStale(requestIfStopped: Boolean) {
        if (!isSetUp || effectiveRefreshMax <= 0 || nativeEnabled) return
        val resetMs = switches.refreshBudgetResetMs
        if (!SellwildAdRules.budgetResets(resetMs, lastRenderAtMs, SystemClock.elapsedRealtime())) return
        lastRenderAtMs = null // once per render
        when (resolvedAdStack) {
            SellwildAdStack.PREBID_ONLY -> {
                val hadStopped = !hasPrebidRefreshBudget
                prebidRefreshCount = 0
                if (hadStopped && requestIfStopped) background.refresh(SellwildAdRequestReason.REATTACH)
            }
            SellwildAdStack.BOTH, SellwildAdStack.GAM_ONLY -> {
                val hadStopped = refreshCount >= effectiveRefreshMax
                refreshCount = 0
                if (hadStopped && requestIfStopped) scheduleRefresh()
            }
        }
    }

    /** [load] came before [setup]: it is reported (ad.setup.missing), the listener hears it, and nothing loads. */
    private fun reportNoSetup() {
        SellwildFailures.log(
            code = SellwildFailureCode.AD_SETUP_MISSING,
            component = SellwildFailureComponent.BANNER,
            severity = SellwildFailureSeverity.ERROR,
            message = "load() called before setup()",
        )
        listener?.onAdFailed(this, "SellwildAdView.load() called before setup()")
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
        get() = AdFlags.keepCreativeOnReattach(remoteObject(config.remoteJson))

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
        handler.postDelayed({
            if (isAttachedToWindow) background.refresh(SellwildAdRequestReason.REFRESH)
        }, AdDecisions.refreshIntervalMs(config.adRefreshIntervalMs))
    }

    /** Holds this view's ad requests while the app is in the background. */
    private val background = SellwildBackgroundHold(
        { AdFlags.pauseInBackground(remoteObject(config.remoteJson)) },
        object : SellwildBackgroundHold.Slot {
            override fun load() = this@SellwildAdView.load()
            override fun resume() = this@SellwildAdView.resume()
            override fun askAgain(reason: SellwildAdRequestReason) = requestPrebidAd(reason)
            override fun stopAsking() {
                prebidBanner?.stopRefresh()
            }

            // A held request asks by itself; otherwise ask here, but only for a slot
            // that is on screen and running.
            override fun appReturned(asksByItself: Boolean) =
                restartRefreshBudgetIfStale(requestIfStopped = asksByItself && isAttachedToWindow)
            override fun refill() {
                if (!hasPrebidRefreshBudget) return
                failedAuctions.reset() // a new chance to fill, like a reattach
                requestPrebidAd(SellwildAdRequestReason.REATTACH)
            }
            override fun cancelFirstWait(): Boolean = (prebidWaitAttempts > 0).also { if (it) cancelPrebidWait() }
        },
    )

    /**
     * Count a prebidOnly render, and cap Prebid's auto-refresh at effectiveRefreshMax: it is
     * otherwise unbounded (unlike the counted GAM path). Fires on the initial render + each
     * refresh; stop once the budget is spent. Fails safe: if this stops firing on refresh,
     * Prebid refreshes on as it would alone.
     */
    private fun countPrebidRender(banner: PrebidBannerView?) {
        failedAuctions.reset()
        background.slotRenewed()
        renderRetry.reset()
        lastRenderAtMs = SystemClock.elapsedRealtime()
        if (effectiveRefreshMax <= 0) return
        prebidRefreshCount++
        if (AdDecisions.prebidRefreshSpent(prebidRefreshCount, effectiveRefreshMax)) banner?.stopRefresh()
    }

    /**
     * A reattach is a new chance to fill: if the failed-auction cap stopped this
     * slot, clear the streak and ask again. Does nothing for a slot that is
     * still refreshing, or whose refresh cap is spent.
     */
    private fun restartAfterFailedAuctionStop() {
        if (!isSetUp || nativeEnabled) return
        val stopped = failedAuctions.hasReached(config.maxFailedAuctions)
        if (!restartsOnReattach(stopped, hasPrebidRefreshBudget)) return
        failedAuctions.reset()
        background.refresh(SellwildAdRequestReason.REATTACH)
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
        get() = isSetUp && AdFlags.pauseRefreshWhenDetached(remoteObject(config.remoteJson))

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        SellwildViews.adViews.decrementAndGet()
        slotEvents.attachChanged(false)
        selfHeal.stop()
        lazyLoad.stopWatch()
        if (pausesRefreshWhenDetached && !isPausedForDetach) {
            isPausedForDetach = true
            pause()
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        SellwildViews.adViews.incrementAndGet()
        slotEvents.attachChanged(true)
        selfHeal.start(layoutSelfHeal || (isSetUp && AdFlags.layoutSelfHeal(remoteObject(config.remoteJson))))
        if (pausesRefreshWhenDetached && isPausedForDetach) {
            isPausedForDetach = false
            resume()
        } else if (lazyLoad.isPending) {
            lazyLoad.startWatch()
            post { lazyLoad.check() } // after this attach's layout pass
        } else if (!pausesRefreshWhenDetached) {
            // Refresh isn't paused while detached, so no resume() runs on the way
            // back. A slot the failed-auction cap stopped still starts again here.
            restartRefreshBudgetIfStale(requestIfStopped = true)
            restartAfterFailedAuctionStop()
            retryNoFillOnReattach()
        }
    }

    fun destroy() {
        SellwildAppState.shared.remove(background)
        lazyLoad.cancel()
        slotEvents.stop()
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

    // Each stack tears down what another one rendered in this slot, and what Boltive
    // watched there. (Native assets render in our own views: nothing for it to watch.)

    private fun dropGamBanner() {
        bannerView?.let {
            it.destroy()
            removeView(it)
            boltive.stop()
        }
        bannerView = null
        releaseGamAuctionUnit()
    }

    private fun dropPrebidBanner() {
        prebidBanner?.let {
            it.destroy()
            removeView(it)
            boltive.stop()
        }
        prebidBanner = null
    }

    private fun dropNativeAdView() {
        nativeAdView?.let {
            it.destroy()
            removeView(it)
        }
        nativeAdView = null
    }

    private fun releaseGamAuctionUnit() {
        gamAuctionUnit?.destroy()
        gamAuctionUnit = null
    }

    // ── House ad backdrop ────────────────────────────────────────────────────

    /**
     * Fire the house-impression callback when the backdrop is actually visible.
     * The callback fires on every no-fill; the `houseAdImpression` event goes
     * once per row and listing (or image), as on web, while detailed events are on.
     */
    private fun recordHouseImpressionIfShowing() {
        if (!house.isShowing) return
        slotEvents.houseShown(adSize, house.listingId)
        listener?.onHouseAdImpression(this, zoneLabel)
    }

    /** Best-effort, SDK-surface mute of auto-playing creative audio in this
     *  slot's WebView(s). No Prebid-fork dependency. See [SellwildAdAudioGuard]. */
    private fun applyAudioGuard() {
        SellwildAdAudioGuard.apply(this, config.remoteJson)
    }

    /** Reports an ad failure for this slot. */
    private fun logAd(
        code: String,
        severity: String,
        message: String,
        error: Throwable? = null,
        component: String = SellwildFailureComponent.BANNER,
    ) {
        SellwildFailures.log(
            code = code,
            component = component,
            severity = severity,
            error = error,
            message = message,
            zoneId = zoneId,
        )
    }

    /** Prebid init did not come up during the cold-start wait (the load goes on without it). */
    private fun logPrebidTimeout(then: String, component: String = SellwildFailureComponent.BANNER) {
        logAd(
            SellwildFailureCode.AD_PREBID_INIT_TIMEOUT,
            SellwildFailureSeverity.WARN,
            message = "Prebid not ready after ${AdDecisions.MAX_PREBID_WAIT_ATTEMPTS} waits; $then",
            component = component,
        )
    }

    // ── GAM path (.both / .gamOnly) ──────────────────────────────────────────

    private fun ensureGamBanner(): AdManagerAdView {
        // Tear down a Prebid-only banner / native view if we previously
        // rendered one.
        dropPrebidBanner()
        dropNativeAdView()
        bannerView?.let { return it }

        // Captured: inside apply, `adSize` is the AdManagerAdView's own.
        val size = adSize
        val banner = AdManagerAdView(context).apply {
            // Multi-size: primary + any BANNER_SIZES fallbacks.
            SellwildAdSizes.applyGam(resolvedAdSizes, this)
            // No configured unit falls back to Google's test unit, reported once per
            // config (ad.gam_unit.missing): it earns nothing.
            adUnitId = AdDecisions.gamAdUnit(config.gamTag, remoteObject(config.remoteJson), size.width, size.height)
                .reportedOncePer(config.remoteJson)
            adListener = bannerAdListener()
        }
        bannerView = banner

        // Reserve the widest/tallest size the auction may return (primary + any
        // BANNER_SIZES fallbacks) so a wider/taller fallback creative doesn't clip.
        addView(banner, boundingLayoutParams())
        return banner
    }

    /** Layout params for the bounding box of every size the auction may return. */
    private fun boundingLayoutParams(): LayoutParams {
        val bound = SellwildAdSizes.boundingSize(resolvedAdSizes)
        val dp = context.resources.displayMetrics.density
        return LayoutParams(AdDecisions.px(bound.width, dp), AdDecisions.px(bound.height, dp))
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
            slotEvents.requested(gamRequestReason)
            network.loadGam(banner, AdManagerAdRequest.Builder().build())
            return
        }

        // .both with a zone to bid against, but Prebid Mobile's async init may
        // not have finished on a cold start (it races the first load()). Wait
        // briefly so the first impression isn't silently downgraded to GAM-only
        // and loses Prebid demand; fall back to plain GAM only if init is too
        // slow or has failed.
        when (AdDecisions.coldStart(SellwildPrebidMobile.isReady(), prebidWaitAttempts)) {
            AdDecisions.ColdStart.WAIT -> {
                waitForPrebid { loadGam(runAuction) }
                return
            }
            AdDecisions.ColdStart.TIMED_OUT -> {
                // Init never came up in time — serve GAM so fill is still attempted.
                prebidWaitAttempts = 0
                logPrebidTimeout("loading GAM without header bidding")
                slotEvents.requested(gamRequestReason)
                network.loadGam(banner, AdManagerAdRequest.Builder().build())
                return
            }
            AdDecisions.ColdStart.READY -> Unit
        }

        prebidWaitAttempts = 0
        val size = adSize
        // Bidder params are configured server-side in the stored imp. Don't send
        // CMS config inline — it includes non-bidder keys that PBS rejects
        // (parity with iOS, which sends empty bidder params).
        slotEvents.requested(gamRequestReason)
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
        dropGamBanner()
        dropNativeAdView()
        prebidBanner?.let { return it }

        val size = adSize

        // BannerView(context, configId, adSize) uses Prebid's standalone
        // rendering — it makes a Prebid Server bid request and renders the
        // winning creative itself, with no ad-server (GAM) call.
        val prebid = PrebidBannerView(
            context,
            configId,
            PrebidAdSize(size.width, size.height),
        ).apply {
            setBannerListener(prebidEvents)
            // Prebid's rendering banner owns its own auto-refresh.
            if (effectiveRefreshMax > 0) {
                setAutoRefreshDelay(AdDecisions.autoRefreshDelaySeconds(config.adRefreshIntervalMs))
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
        prebid.applyPosition(bannerPosition)
        prebidBanner = prebid

        // Reserve the widest/tallest size the auction may return so a wider/
        // taller multi-size winner doesn't clip before it renders. Once the
        // creative renders, the sw3 fork surfaces the won size and
        // prebidEvents tightens this box down to it.
        addView(prebid, boundingLayoutParams())
        return prebid
    }

    /**
     * Shrink the reserved multi-size prebidOnly slot to the creative that won.
     * The slot is reserved at the bounding box of all requested sizes; once the
     * sw3 fork surfaces the won size we resize the rendering banner to it so a
     * smaller winner (e.g. 320x50 in a 300x250 + 320x50 slot) doesn't leave
     * whitespace. No-op on a missing view or non-positive size.
     */
    private fun tightenPrebidSlot(widthDp: Int, heightDp: Int) {
        // SellwildAdSizes.renderedSize never gives a non-positive size: it falls back to the primary.
        val pb = prebidBanner ?: return
        val dp = context.resources.displayMetrics.density
        pb.layoutParams = LayoutParams(AdDecisions.px(widthDp, dp), AdDecisions.px(heightDp, dp))
        pb.requestLayout()
    }

    private fun loadPrebidOnly() {
        val prebid = ensurePrebidBanner()
        if (prebid == null) {
            logAd(
                SellwildFailureCode.AD_ZONE_MISSING,
                SellwildFailureSeverity.ERROR,
                message = "PREBID_ONLY needs a zone id (the Prebid configId)",
            )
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
        when (AdDecisions.coldStart(SellwildPrebidMobile.isReady(), prebidWaitAttempts)) {
            AdDecisions.ColdStart.WAIT -> {
                waitForPrebid { loadPrebidOnly() }
                return
            }
            AdDecisions.ColdStart.TIMED_OUT -> logPrebidTimeout("loading the Prebid banner anyway")
            AdDecisions.ColdStart.READY -> Unit
        }
        prebidWaitAttempts = 0
        prebidRefreshCount = 0
        failedAuctions.reset()
        prebidHasRenderedCreative = false
        background.slotRenewed()
        renderRetry.reset()
        requestPrebidAd(SellwildAdRequestReason.LOAD)
    }

    /** Drop the pending cold-start wait, if any. */
    private fun cancelPrebidWait() {
        prebidWaitHandler?.removeCallbacksAndMessages(null)
        prebidWaitHandler = null
        prebidWaitAttempts = 0
    }

    /** One more cold-start wait for Prebid init, then [retry]. */
    private fun waitForPrebid(retry: () -> Unit) {
        prebidWaitAttempts++
        val h = prebidWaitHandler ?: Handler(Looper.getMainLooper()).also { prebidWaitHandler = it }
        h.postDelayed({ retry() }, AdDecisions.PREBID_WAIT_INTERVAL_MS)
    }

    // ── Prebid native path (.prebidOnly + NATIVE_ENABLED) ────────────────────

    private fun ensureNativeAdView(): SellwildNativeAdView? {
        val configId = zoneId
        if (configId.isNullOrEmpty()) {
            // Native rendering needs a configId, same as PREBID_ONLY banners.
            return null
        }

        // Tear down banner render paths if we previously rendered one.
        dropGamBanner()
        dropPrebidBanner()
        nativeAdView?.let { return it }

        val cap = SellwildNative.maxHeight(config.remoteJson, zoneId, fallback = adSize.height)
        val native = SellwildNativeAdView(context, config, configId, cap).apply {
            onLoaded = {
                val self = this@SellwildAdView
                // Native creative filled — hide the house backdrop so it can't
                // bleed through the transparent native template (parity with the
                // GAM/prebid banner paths, whose opaque creatives cover it).
                self.house.setVisible(false)
                self.applyAudioGuard()
                self.listener?.onAdLoaded(self)
                // Native fills to the (capped) height; report it so the host
                // slot resizes to the template rather than clipping.
                self.listener?.onAdResize(self, adSize.width, cap)
                self.listener?.onAdImpression(self, self.zoneLabel)
                self.slotEvents.rendered()
            }
            onClick = {
                val self = this@SellwildAdView
                self.listener?.onAdClicked(self)
                self.slotEvents.clicked()
            }
            onFailed = { message ->
                val self = this@SellwildAdView
                self.listener?.onAdFailed(self, message)
                self.slotEvents.failed(message)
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
            logAd(
                SellwildFailureCode.AD_ZONE_MISSING,
                SellwildFailureSeverity.ERROR,
                message = "native needs a zone id (the Prebid configId)",
                component = SellwildFailureComponent.NATIVE,
            )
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
        when (AdDecisions.coldStart(SellwildPrebidMobile.isReady(), prebidWaitAttempts)) {
            AdDecisions.ColdStart.WAIT -> {
                waitForPrebid { loadPrebidNative() }
                return
            }
            AdDecisions.ColdStart.TIMED_OUT ->
                logPrebidTimeout("loading the native ad anyway", SellwildFailureComponent.NATIVE)
            AdDecisions.ColdStart.READY -> Unit
        }
        prebidWaitAttempts = 0
        slotEvents.requested(SellwildAdRequestReason.LOAD)
        native.load()
    }

    // ── Internals ──────────────────────────────────────────────────────────

    private val gamRequestReason: SellwildAdRequestReason
        get() = if (refreshCount > 0) SellwildAdRequestReason.REFRESH else SellwildAdRequestReason.LOAD

    private fun requestPrebidAd(reason: SellwildAdRequestReason) {
        val prebid = prebidBanner ?: return
        slotEvents.requested(reason)
        network.loadRendering(prebid)
    }

    // ── Boltive (ad quality) ─────────────────────────────────────────────────

    /** Monitor this render with Boltive when the policy allows it. */
    // what Boltive needs about the render
    @Suppress("LongParameterList")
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
    // a late callback, a detached view, no refresh budget
    @Suppress("ReturnCount")
    private fun handleBoltiveBlock(blocked: View) {
        // Ignore a late callback for a banner we've since torn down.
        if (blocked !== bannerView && blocked !== prebidBanner) return
        SellwildLog.debug { "[Boltive] creative blocked — zone $zoneLabel, source $boltiveSource" }
        blocked.visibility = View.INVISIBLE
        house.setVisible(true)
        listener?.onAdBlocked(this, zoneLabel)
        slotEvents.blocked(boltiveSource)
        recordHouseImpressionIfShowing()
        if (isPausedForDetach) return
        if (blocked === bannerView) {
            refreshHandler?.removeCallbacksAndMessages(null)
            val maxRefresh = effectiveRefreshMax
            if (maxRefresh <= 0 || refreshCount >= maxRefresh) return
            refreshCount++
            load()
        } else if (hasPrebidRefreshBudget) {
            background.refresh(SellwildAdRequestReason.RETRY)
        }
    }

    private fun bannerAdListener(): AdListener = object : AdListener() {
        override fun onAdLoaded() {
            val self = this@SellwildAdView
            // Visible again after a Boltive block (handleBoltiveBlock hides it).
            self.bannerView?.visibility = View.VISIBLE
            // Paid creative rendered — hide the house backdrop so a transparent
            // or smaller-than-slot creative can't bleed through (re-shown on a
            // later no-fill). Mirrors the native path; don't rely on the creative
            // being opaque and full-slot.
            self.house.setVisible(false)
            self.applyAudioGuard()
            self.listener?.onAdLoaded(self)
            // Report the actual rendered creative size so multi-size fallbacks
            // (e.g. a 320x50 win in a 300x250 request) resize the host slot.
            self.bannerView?.adSize?.let { self.listener?.onAdResize(self, it.width, it.height) }
            self.listener?.onAdImpression(self, self.zoneLabel)
            self.lastRenderAtMs = SystemClock.elapsedRealtime()
            self.slotEvents.rendered()
            // GAM path: Boltive reads advertiser/creative/line item from the GMA
            // ResponseInfo itself.
            self.bannerView?.let { gam ->
                self.monitorWithBoltive(
                    gam,
                    gam.adSize?.width ?: self.adSize.width,
                    gam.adSize?.height ?: self.adSize.height,
                    SellwildBoltive.Network.GAM,
                    SellwildBoltiveController.Tag(adUnitId = gam.adUnitId),
                    source = "gam",
                )
            }
            scheduleRefresh()
        }

        override fun onAdFailedToLoad(error: LoadAdError) {
            val self = this@SellwildAdView
            // Empty slot — surface the house backdrop (re-shown in case a prior fill
            // hid it) so the slot isn't blank, then record the house impression.
            self.house.setVisible(true)
            self.listener?.onAdFailed(self, error.message)
            self.slotEvents.failed(error.message)
            // adError stays for every empty slot (A6); a failure other than no-fill is
            // also reported.
            if (!AdDecisions.isGamNoFill(error.code)) {
                self.logAd(
                    SellwildFailureCode.AD_GAM_LOAD_EXCEPTION,
                    SellwildFailureSeverity.WARN,
                    message = "GAM load error ${error.code}: ${error.message}",
                )
            }
            self.recordHouseImpressionIfShowing()
            scheduleRefresh()
        }

        override fun onAdClicked() {
            val self = this@SellwildAdView
            self.listener?.onAdClicked(self)
            self.slotEvents.clicked()
        }
    }

    /** The Prebid rendering banner's events: one listener for every banner this view creates. */
    internal val prebidEvents: BannerViewListener = object : BannerViewListener {
        override fun onAdLoaded(bannerView: PrebidBannerView?) {
            val self = this@SellwildAdView
            self.countPrebidRender(bannerView)
            SellwildLog.debug { "[prebidOnly] rendered — zone ${self.zoneId}" }
            self.prebidHasRenderedCreative = true
            // Visible again after a Boltive block (handleBoltiveBlock hides it).
            bannerView?.visibility = View.VISIBLE
            // Paid creative rendered — hide the house backdrop so a transparent or
            // smaller-than-slot creative can't bleed through. NOTE: Prebid's
            // rendering banner self-refreshes with a teardown gap the backdrop used
            // to cover; that gap now shows the slot background briefly instead of
            // house inventory. Acceptable vs. the bleed-through it prevents, and
            // only affects PREBID_ONLY with refresh enabled.
            self.house.setVisible(false)
            self.applyAudioGuard()
            bannerView?.let { SellwildVideoGuard.apply(self.context, it, self.config.remoteJson, self.zoneId) }
            self.listener?.onAdLoaded(self)
            // sw3 fork getters surface the winning creative size, so tighten the
            // reserved multi-size bounding box to what actually rendered and
            // report it. Falls back to the primary when the bid has no size.
            val response = bannerView?.bidResponse
            val bidder = response?.targeting?.get("hb_bidder")
            val reported = SellwildAdSizes.Size(bannerView?.creativeWidth ?: 0, bannerView?.creativeHeight ?: 0)
            val rendered = SellwildAdSizes.renderedSize(
                reported,
                SellwildAdSizes.Size(self.adSize.width, self.adSize.height)
            )
            if (rendered != reported) {
                // A bid with no w/h. Report it so we can see which bidders send them.
                SellwildLog.debug {
                    "[prebidOnly] bid has no size (reported ${reported.width}x${reported.height}) — " +
                        "bidder ${bidder ?: "?"}, zone ${self.zoneLabel}; using ${rendered.width}x${rendered.height}"
                }
                SellwildEventQueue.shared(
                    self.context
                ).track("adSizeMissing", action = bidder ?: "unknown", label = self.zoneLabel)
            }
            val w = rendered.width
            val h = rendered.height
            self.tightenPrebidSlot(w, h)
            self.listener?.onAdResize(self, w, h)
            self.listener?.onAdImpression(self, self.zoneLabel)
            self.slotEvents.rendered(bidder, response?.winningBid?.price, w, h)
            bannerView?.let { pb ->
                val bid = response?.winningBid
                self.monitorWithBoltive(
                    pb,
                    w,
                    h,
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

        override fun onAdDisplayed(bannerView: PrebidBannerView?) = Unit

        override fun onAdFailed(bannerView: PrebidBannerView?, exception: AdException?) {
            val self = this@SellwildAdView
            val message = exception?.message
            // Empty slot — surface the house backdrop (re-shown in case a prior fill
            // hid it) so the slot isn't blank, then record the house impression.
            self.house.setVisible(true)
            if (self.failedAuctions.reachesCap(message, self.config.maxFailedAuctions)) {
                SellwildLog.debug { "[prebidOnly] refresh stopped after failed auctions, zone ${self.zoneLabel}" }
                bannerView?.stopRefresh()
            }
            self.renderRetry.failed(
                self.switches.renderRetry,
                isFailedAuction(message),
                self.effectiveRefreshMax,
                self.hasPrebidRefreshBudget,
            )
            self.background.slotFailed()
            self.listener?.onAdFailed(self, message ?: "Prebid ad failed")
            self.slotEvents.failed(message)
            // adError stays for every empty slot (A6). This is how we diagnose why
            // .prebidOnly renders blank: a failure other than no-fill is reported, and
            // a no-fill is trace output.
            if (AdDecisions.isPrebidNoFill(message)) {
                SellwildLog.debug { "[prebidOnly] no fill — zone ${self.zoneId}: $message" }
            } else {
                self.logAd(
                    SellwildFailureCode.AD_PREBID_RENDER_EXCEPTION,
                    SellwildFailureSeverity.WARN,
                    message = message ?: "no exception",
                    error = exception,
                )
            }
            self.recordHouseImpressionIfShowing()
        }

        override fun onAdClicked(bannerView: PrebidBannerView?) {
            val self = this@SellwildAdView
            self.listener?.onAdClicked(self)
            self.slotEvents.clicked()
        }

        override fun onAdClosed(bannerView: PrebidBannerView?) = Unit
    }

    private fun scheduleRefresh() {
        // Detached (paused for detach): a GAM load that lands after pause() must
        // not re-arm refresh on an off-window view — resume() restarts it.
        if (isPausedForDetach) return
        if (!AdDecisions.mayRefresh(refreshCount, effectiveRefreshMax)) return

        val handler = refreshHandler ?: Handler(Looper.getMainLooper()).also { refreshHandler = it }
        handler.removeCallbacksAndMessages(null) // never stack refresh callbacks (resume()/re-load)
        // Floored so a mis-scaled AD_REFRESH_INTERVAL (a seconds value read as ms)
        // can't fire a sub-second refresh storm.
        handler.postDelayed({
            refreshCount++
            load()
        }, AdDecisions.refreshIntervalMs(config.adRefreshIntervalMs))
    }

    companion object {
        // Google-provided test ad units. /6499/example/banner only fills 320x50;
        // mrec / leaderboard / etc. need their own test units or they no-fill.
        internal const val GAM_TEST_AD_UNIT_BANNER = AdDecisions.GAM_TEST_AD_UNIT_BANNER
        internal const val GAM_TEST_AD_UNIT_ADAPTIVE = AdDecisions.GAM_TEST_AD_UNIT_ADAPTIVE

        /**
         * Resolve the GAM ad unit ID. Order of preference:
         *   1. `config.gamTag` (the real GAM ad unit path provisioned by the CMS).
         *   2. `config.remoteJson["GAM"]` raw passthrough, if set.
         *   3. A size-appropriate Google test ad unit (320x50 → banner test
         *      unit, everything else → adaptive-banner test unit which fills
         *      MREC / leaderboard / large sizes).
         */
        internal fun resolveGAMAdUnitID(config: SellwildConfig, adSize: AdSize? = null): String {
            val remote = remoteObject(config.remoteJson)
            val resolved = if (adSize == null) {
                AdDecisions.gamAdUnit(config.gamTag, remote, 0, 0)
            } else {
                AdDecisions.gamAdUnit(config.gamTag, remote, adSize.width, adSize.height)
            }
            return resolved.value
        }
    }
}

/** Send `banner.pos` when the feed supplied one (MOBILE_BANNER_POS); else leave it unset. */
private fun PrebidBannerView.applyPosition(position: Int?) {
    when (position) {
        SellwildAdRules.POS_ABOVE_THE_FOLD -> setAdPosition(AdPosition.ABOVE_THE_FOLD)
        SellwildAdRules.POS_BELOW_THE_FOLD -> setAdPosition(AdPosition.BELOW_THE_FOLD)
        else -> Unit
    }
}
