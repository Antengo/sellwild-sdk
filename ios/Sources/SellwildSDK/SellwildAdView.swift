import UIKit
import AVFoundation
import GoogleMobileAds
import SellwildPrebidSDK

// Disambiguate types that exist in both SellwildPrebidSDK and GoogleMobileAds
public typealias PrebidBannerView = SellwildPrebidSDK.BannerView
public typealias PrebidBannerViewDelegate = SellwildPrebidSDK.BannerViewDelegate

// MARK: - SellwildAdView
//
// Native banner ad view. As of 1.3.0 this view runs a Prebid Mobile auction
// and renders into a GAMBannerView. There is **no WKWebView** in the ad path.
//
// As of 1.4.0 the view can be segmented by ad stack (see `SellwildAdStack`),
// toggled remotely via `AD_STACK` / `AD_STACK_BY_ZONE`:
//   - .both       — Prebid auction → GAM renders.
//   - .gamOnly    — plain GAM request, no Prebid auction.
//   - .prebidOnly — Prebid's own rendering BannerView, NO GAM request (and so
//                   no GAM request/serving fees). Default when the config
//                   names no stack.
//
// Marketplace listings render natively too, via `SellwildFeedView` — the SDK
// ships no WebView-based surfaces.
//
// USAGE
// ─────
// let config = await SellwildSDK.configure(partnerCode: "acme",
//                                          slug: "acme-acme")
// let ad = SellwildAdView(config: config, adSize: .banner320x50, zoneId: "43")
// view.addSubview(ad)
// ad.load()

@objc
public final class SellwildAdView: UIView {

    // MARK: Public

    public var config: SellwildConfig
    public var adSize: AdSize
    /// The Sellwild-internal zone tag (e.g. `BANNER_ZID` from the CDN). Used
    /// as the Prebid Server `configId` for this placement. Server-side, the
    /// CMS maps this tag to a stored impression.
    public var zoneId: String?

    /// Optional code-level ad-stack override. When set, wins over the remote
    /// `AD_STACK` / `AD_STACK_BY_ZONE` config — intended for QA / testing.
    public var adStackOverride: SellwildAdStack?

    /// Optional GPID override. When set it wins over the config-resolved base —
    /// `SellwildFeedView` injects `base#n` here so two ad slots that share a base
    /// on one screen stay unique. Standalone views leave this nil and auto-resolve
    /// the bare base from config. Internal on purpose: gpid is resolved from CMS
    /// config, not a public RN-facing property.
    var gpidOverride: String?

    /// OpenRTB `banner.pos` for this placement (1 above the fold, 3 below), or
    /// nil to send none. The feed sets it per row when `MOBILE_BANNER_POS` is
    /// on. Only the Prebid-rendered stack sends it.
    var bannerPosition: Int?

    public weak var delegate: SellwildAdViewDelegate?

    /// Per-surface guard for the once-only `view` and `firstAdViewed` events.
    /// Standalone views keep their own; `SellwildFeedView` injects a shared one
    /// across its ad rows. See `SellwildFirstAdViewedGuard`.
    public var firstAdViewedGuard = SellwildFirstAdViewedGuard()

    /// A listing the feed supplies as house-ad backfill when no CMS house image
    /// (`HOUSE_AD_IMAGE`) is configured. Rendered only in the MREC slot — a
    /// 320x50 banner is too small for a card. See `SellwildHouseAd`.
    public var houseFallbackListing: SellwildListing?

    /// The ad stack this view resolves to, given the current config + override.
    public var resolvedAdStack: SellwildAdStack {
        SellwildAdStack.resolve(
            remoteValues: config.remoteValues,
            zoneId: zoneId,
            override: adStackOverride
        )
    }

    /// The banner size set for this placement — the `adSize` primary plus any
    /// remote `BANNER_SIZES` / `BANNER_SIZES_BY_ZONE` fallbacks (primary first),
    /// or `BANNER_SIZES_TABLET` on an iPad when set.
    private var resolvedAdSizes: [CGSize] {
        SellwildAdSizes.resolve(
            remoteValues: config.remoteValues,
            zoneId: zoneId,
            primary: adSize.cgSize,
            isTablet: SellwildAdSizes.isTabletDevice
        )
    }

    /// The effective GPID for this placement: an explicit `gpidOverride` (the
    /// feed injects `base#n` for repeated bases) else the config-resolved base.
    /// nil ⇒ no gpid/pbadslot is sent.
    private var resolvedGpid: String? {
        gpidOverride ?? SellwildGpid.resolveBase(remoteValues: config.remoteValues, zoneId: zoneId)
    }

    // MARK: Private

    // House-ad backdrop. Sits behind the paid creative and shows through only
    // when the slot is empty (no-fill, or the transient .prebidOnly refresh gap).
    private var houseView: SellwildHouseAdView?
    /// The listing the backdrop shows, nil for the CMS house image.
    private var houseListingId: String?
    /// The feed row this ad is in, sent with the detailed events. Nil on its own.
    var feedRow: Int?
    /// Tells the slots of one surface apart in the detailed events.
    private let slotId = String(UUID().uuidString.prefix(8)).lowercased()
    /// When the last request we started went out, until its result.
    private var adRequestedAt: Date?
    private let viewSeenWatch = SellwildSeenWatch()
    private let adSeenWatch = SellwildSeenWatch()

    // GAM render path (.both / .gamOnly). Created lazily on first GAM load.
    private var gamBanner: AdManagerBannerView?
    /// The Prebid ad unit of the latest `.both` auction. Kept because it watches
    /// the GAM banner and sends the winning bid's billing notice (`burl`).
    private var gamAuctionUnit: AnyObject?
    // Prebid render path (.prebidOnly). Created lazily on first Prebid load.
    private var prebidBanner: PrebidBannerView?
    // Prebid native render path (.prebidOnly + NATIVE_ENABLED). Lazily created.
    private var nativeAdView: SellwildNativeAdView?

    private var refreshTimer: Timer?
    private var refreshCount = 0
    // .prebidOnly renders (initial + auto-refreshes). Caps Prebid's internal
    // auto-refresh at effectiveRefreshMax, which it otherwise ignores.
    private var prebidRefreshCount = 0
    // .prebidOnly failed auctions in a row (no bids, offline, request timeout).
    // Prebid keeps refreshing after a failure and prebidRefreshCount counts only
    // renders, so without this a slot that keeps failing re-auctions every
    // interval while attached. Reset by a render, a fresh load and a reattach.
    private var prebidFailedAuctions = 0
    // True from the moment the failed-auction cap stops this slot's refresh
    // until a render, a fresh load or a reattach starts it again.
    private var prebidStoppedByFailures = false
    // True once the .prebidOnly BannerView has rendered a creative at least once.
    // Gates reattach behavior: with a rendered creative present, a reattach keeps
    // it (so its viewability tracker can fire the impression/burl) rather than
    // discarding it with a fresh auction.
    private var prebidHasRenderedCreative = false
    /// The last .prebidOnly request left the slot without an ad.
    private var prebidSlotFailed = false
    /// The SellwildAdRules switches of the current config, parsed once per
    /// config (`config.remoteValues` parses the whole payload on every read).
    private var switchesSource: Data?
    private var cachedSwitches: SellwildAdRules.Switches?
    private var switches: SellwildAdRules.Switches {
        if let cached = cachedSwitches, switchesSource == config.remoteJSON { return cached }
        let parsed = SellwildAdRules.switches(config.remoteValues)
        cachedSwitches = parsed
        switchesSource = config.remoteJSON
        return parsed
    }
    /// When this slot last rendered an ad. An old one restarts the refresh cap:
    /// see `restartRefreshBudgetIfStale`.
    private var lastRenderAt: Date?
    /// Between pause() and the next resume() or load().
    private var isPaused = false
    /// MOBILE_RENDER_RETRY: the one new request after a render failure.
    private var renderRetryTimer: Timer?
    private var renderRetryInFlight = false
    /// Bidder of the creative on screen, sent with its click.
    private var renderedBidder: String?
    /// MOBILE_LAZY_FIRST_LOAD: the first request waits for the slot to come
    /// near the screen.
    private var firstLoadStarted = false
    private var lazyLoadPending = false
    private var lazyObservations: [NSKeyValueObservation] = []
    // True while a .prebidOnly click has an ad modal (in-app browser / store
    // sheet) open, so a leave-app from inside it isn't counted as a 2nd click.
    private var prebidClickModalOpen = false

    // Boltive ad-quality monitor (remote-gated, default off). See SellwildBoltive.
    private let boltive = SellwildBoltiveController()
    // What the monitored creative was (bidder, or "gam") — the adBlocked action.
    private var boltiveSource = ""

    /// Effective mobile refresh cap: the mobile-specific `AD_REFRESH_MAX_MOBILE`
    /// when set, else the shared `AD_REFRESH_MAX` (matches Android + web). iOS
    /// previously honored only the mobile key, silently disabling refresh — and
    /// its refresh revenue — for partners who set only `AD_REFRESH_MAX`.
    private var effectiveRefreshMax: Int {
        config.adRefreshMaxMobile > 0 ? config.adRefreshMaxMobile : config.adRefreshMax
    }

    /// Whether another .prebidOnly auction fits the refresh cap. The budget is
    /// the first render + up to effectiveRefreshMax refreshes; prebidRefreshCount
    /// counts renders, so it's spent once the count exceeds the max (the same
    /// point the render delegate calls stopRefresh()).
    private var hasPrebidRefreshBudget: Bool {
        effectiveRefreshMax > 0 && prebidRefreshCount <= effectiveRefreshMax
    }

    // Cold-start guard: Prebid init is async and can race the first load(). Wait
    // up to ~1.2s (8 × 0.15s) for readiness before running the first auction so
    // the first impression isn't silently downgraded to GAM-only. Mirrors the
    // Android `prebidWait` loop.
    private var prebidWaitTimer: Timer?
    private var prebidWaitAttempts = 0
    private let maxPrebidWaitAttempts = 8
    private let prebidWaitIntervalSec: TimeInterval = 0.15

    // MARK: Init

    public init(config: SellwildConfig, adSize: AdSize, zoneId: String? = nil) {
        self.config = config
        self.adSize = adSize
        self.zoneId = zoneId
        // The CMS analytics kill switch (EVENTS_ENABLED) and the partner code
        // (attributes.code; without it events land as "Invalid"), before any emit.
        SellwildAPIClient.shared.applyEventSettings(config)
        super.init(frame: CGRect(origin: .zero, size: adSize.cgSize))
        // Reserve the widest/tallest size the auction may return (primary + any
        // BANNER_SIZES fallbacks) so a wider/taller fallback creative doesn't
        // clip. Hosts using Auto Layout override this initial frame; frame-based
        // hosts get a box that fits every requested size. The didRenderWithSize
        // delegate still reports the actual rendered size for hosts that tighten.
        self.frame = CGRect(origin: .zero, size: SellwildAdSizes.boundingSize(resolvedAdSizes))
        // For MOBILE_REFRESH_BUDGET_RESET_MINUTES; does nothing while that is off.
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("Use init(config:adSize:zoneId:)")
    }

    deinit {
        refreshTimer?.invalidate()
        prebidWaitTimer?.invalidate()
        renderRetryTimer?.invalidate()
        prebidBanner?.stopRefresh()
    }

    // MARK: Public

    /// Run the appropriate ad path for the resolved stack and load an ad. Safe
    /// to call multiple times; each call triggers a fresh load.
    public func load() {
        isPaused = false
        // Before anything that can hold the request back. Does nothing in a
        // feed, which has already sent its own.
        if let view = firstAdViewedGuard.viewEvent(from: .ad) {
            SellwildAPIClient.shared.sendEvent(view)
            viewSeenWatch.start(self) { [weak self] in
                SellwildAPIClient.shared.sendEvent(ifAny: self?.firstAdViewedGuard.seenEvent())
            }
        }
        if defersFirstLoad() { return }
        // Idempotent — first call wins, the rest are cheap.
        SellwildPrebidMobile.bootstrap(with: config)

        // Put the house-ad backdrop behind the slot before the paid creative
        // loads, so an empty slot (no-fill, or the .prebidOnly refresh teardown
        // gap) shows house inventory instead of a white flash. The paid creative
        // renders on top and covers it, so the slot auto-reverts when fill returns.
        installHouseBackdrop()

        // Resolve GrowthCode identity (once per launch, throttled). No-op unless
        // enabled with a partner id; injects/merges eids into the auction async.
        SellwildGrowthCode.resolveIfNeeded(config: config, zoneId: zoneId)

        // Native reuses the slot on .prebidOnly only: Prebid fetches demand and
        // we render the assets. On .both/.gamOnly a native creative would need
        // GAM native line items + a GADNativeAd renderer (ad-ops), so we fall
        // through to the banner path there.
        if resolvedAdStack == .prebidOnly,
           SellwildNative.isEnabled(remoteValues: config.remoteValues, zoneId: zoneId) {
            loadPrebidNative()
            return
        }

        switch resolvedAdStack {
        case .prebidOnly:
            loadPrebidOnly()
        case .gamOnly:
            loadGAM(runAuction: false)
        case .both:
            loadGAM(runAuction: true)
        }
    }

    /// The feed moved this view to another row of the same zone (a reused
    /// cell). The refresh cap is per placement, so the new row starts with a
    /// full one, its own GPID, and a clean failure streak. The ad on screen
    /// stays and the refresh cadence carries on: nothing new is requested
    /// unless this view had stopped (cap spent, or too many failed auctions),
    /// in which case the new row would otherwise never get an ad of its own.
    /// With refresh off (cap 0) nothing changes.
    func beginNewPlacement(gpid: String?) {
        gpidOverride = gpid
        guard effectiveRefreshMax > 0 else { return }
        switch resolvedAdStack {
        case .prebidOnly:
            guard let banner = prebidBanner else { return }
            if let ortbExt = SellwildGpid.impExtJSON(gpid: resolvedGpid) {
                banner.setImpORTBConfig(ortbExt)
            }
            applyBannerPosition(to: banner)
            let hadStopped = !hasPrebidRefreshBudget || prebidStoppedByFailures
            prebidRefreshCount = 0
            prebidFailedAuctions = 0
            prebidStoppedByFailures = false
            // Paused for detach: resume() asks when the cell is back on screen.
            if hadStopped, !isPausedForDetach, !needsReloadOnResume, !lazyLoadPending { requestPrebidAd(.newRow) }
        case .both, .gamOnly:
            let hadStopped = refreshCount >= effectiveRefreshMax
            refreshCount = 0
            if hadStopped { scheduleRefresh() }
        }
    }

    // MARK: Lazy first load (MOBILE_LAZY_FIRST_LOAD, default OFF)
    // Hold the first request until the slot is within about one screen of the
    // visible area, so a slot far down a long page does not ask for an ad the
    // reader may never reach. Off: load() asks at once, as before.

    /// True when load() must wait: the switch is on and the slot is far away.
    private func defersFirstLoad() -> Bool {
        if firstLoadStarted { return false }
        if !switches.lazyFirstLoad || isNearScreen {
            firstLoadStarted = true
            lazyLoadPending = false
            stopLazyWatch()
            return false
        }
        lazyLoadPending = true
        startLazyWatch()
        return true
    }

    /// In a window, with a size, and within one screen of the visible area.
    private var isNearScreen: Bool {
        guard let window = window, !bounds.isEmpty else { return false }
        let frame = convert(bounds, to: nil)
        return SellwildAdRules.isNearViewport(
            top: Double(frame.minY), bottom: Double(frame.maxY), screenHeight: Double(window.bounds.height)
        )
    }

    /// Watch every scroll view this slot sits in.
    private func startLazyWatch() {
        guard lazyObservations.isEmpty, window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                lazyObservations.append(scroll.observe(\.contentOffset) { [weak self] _, _ in
                    self?.checkLazyLoad()
                })
            }
            ancestor = view.superview
        }
    }

    private func stopLazyWatch() {
        lazyObservations.forEach { $0.invalidate() }
        lazyObservations = []
    }

    private func checkLazyLoad() {
        guard lazyLoadPending, !isPaused else { return }
        if isNearScreen { load() }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if lazyLoadPending { checkLazyLoad() }
    }

    /// Stop refresh. The currently displayed ad (if any) stays.
    public func pause() {
        // Paused mid cold-start wait → the pending first auction is cancelled;
        // flag it so resume() re-issues load() instead of only restarting refresh.
        if prebidWaitAttempts > 0 { needsReloadOnResume = true }
        isPaused = true
        prebidWaitAttempts = 0
        renderRetryTimer?.invalidate()
        renderRetryTimer = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        prebidWaitTimer?.invalidate()
        prebidWaitTimer = nil
        prebidBanner?.stopRefresh()
    }

    /// Resume refresh after `pause()`. GAM restarts our refresh timer (the
    /// current creative stays); prebidOnly best-effort re-enables Prebid's
    /// internal auto-refresh. (Also closes the iOS↔Android lifecycle-API gap.)
    public func resume() {
        isPaused = false
        if needsReloadOnResume {
            needsReloadOnResume = false
            load() // the first auction never completed (paused mid cold-start)
            return
        }
        if lazyLoadPending {
            // The first request has not been made yet: keep waiting for the
            // slot to come near the screen.
            startLazyWatch()
            checkLazyLoad()
            return
        }
        // The resume below asks again when the cap has room, so only reset it.
        restartRefreshBudgetIfStale(requestIfStopped: false)
        switch resolvedAdStack {
        case .both, .gamOnly:
            scheduleRefresh()
        case .prebidOnly:
            // Setting refreshInterval alone doesn't re-arm after pause()'s
            // stopRefresh(); only loadAd() does. A load that was in progress when
            // we paused still finishes (Prebid fork 1.5.1+), and loadAd() during
            // it turns refresh back on.
            // Default (flag off): re-issue loadAd() — but that discards
            // the current creative before its viewability tracker fires, so burl
            // (the viewable impression) almost never fires on a scrolling feed.
            // Flag on: keep the already-rendered creative so its tracker fires the
            // impression/burl now that we're back on screen, and resume the cadence
            // on a DELAYED refresh instead of an immediate re-auction.
            // Either way, only while the refresh cap has budget: once it is spent,
            // a reattach starts no new auction — the last creative stays.
            if hasPrebidRefreshBudget {
                // Order matters: the cheap flag short-circuits before
                // keepsPrebidCreativeOnReattach so we skip the config lookup when
                // there's no rendered creative to keep (common on fast scroll).
                // A reattach is a new chance to fill: clear the failure streak.
                prebidFailedAuctions = 0
                prebidStoppedByFailures = false
                if prebidHasRenderedCreative, keepsPrebidCreativeOnReattach {
                    schedulePrebidRefresh()
                } else {
                    requestPrebidAd(.reattach)
                }
            } else {
                retryNoFillOnReattach()
            }
        }
    }

    /// MOBILE_RETRY_NOFILL_ON_REATTACH (default OFF): with refresh off, a slot
    /// whose request left it without an ad asks once more each time it comes
    /// back on screen. No timer: one request per reattach.
    private func retryNoFillOnReattach() {
        guard resolvedAdStack == .prebidOnly, prebidBanner != nil,
              SellwildAdRules.retriesNoFillOnReattach(
                enabled: switches.retryNoFillOnReattach,
                refreshMax: effectiveRefreshMax,
                slotFailed: prebidSlotFailed
              )
        else { return }
        prebidSlotFailed = false
        requestPrebidAd(.reattach)
    }

    /// MOBILE_REFRESH_BUDGET_RESET_MINUTES (default 0 = off): when this slot's
    /// last render is older than that, its refresh cap starts again. Called
    /// when the slot comes back on screen and when the app returns to the
    /// front. `requestIfStopped`: also ask for an ad now if the cap had been
    /// spent.
    private func restartRefreshBudgetIfStale(requestIfStopped: Bool) {
        guard effectiveRefreshMax > 0,
              SellwildAdRules.budgetResets(
                resetSec: switches.refreshBudgetResetSec,
                lastRenderAt: lastRenderAt, now: Date()
              )
        else { return }
        lastRenderAt = nil // once per render
        switch resolvedAdStack {
        case .prebidOnly:
            guard prebidBanner != nil else { return }
            let hadStopped = !hasPrebidRefreshBudget
            prebidRefreshCount = 0
            if hadStopped, requestIfStopped { requestPrebidAd(.reattach) }
        case .both, .gamOnly:
            let hadStopped = refreshCount >= effectiveRefreshMax
            refreshCount = 0
            if hadStopped, requestIfStopped { scheduleRefresh() }
        }
    }

    @objc private func appWillEnterForeground() {
        // Only for a slot that is on screen and running; a detached one resets
        // when it comes back (resume()).
        restartRefreshBudgetIfStale(requestIfStopped: window != nil && !isPaused)
    }

    /// MOBILE_RENDER_RETRY (default OFF): a won creative failed to render, so
    /// ask once more about a second later. One retry per failure: if the retry
    /// fails to render too, the slot waits for its normal refresh.
    private func scheduleRenderRetry(auctionFailed: Bool, wasRetry: Bool) {
        guard SellwildAdRules.retriesAfterRenderFailure(
            enabled: switches.renderRetry,
            auctionFailed: auctionFailed,
            wasRetry: wasRetry,
            attached: window != nil,
            paused: isPaused,
            inBackground: Self.isAppInBackground,
            refreshMax: effectiveRefreshMax,
            hasRefreshBudget: hasPrebidRefreshBudget
        ) else { return }
        renderRetryTimer?.invalidate()
        let timer = Timer(timeInterval: SellwildAdRules.renderRetryDelaySec, repeats: false) { [weak self] _ in
            // Still on screen, running and in front a second later.
            guard let self, self.window != nil, !self.isPaused, !Self.isAppInBackground else { return }
            self.renderRetryInFlight = true
            self.requestPrebidAd(.retry)
        }
        RunLoop.main.add(timer, forMode: .common)
        renderRetryTimer = timer
    }

    /// Whether a .prebidOnly reattach keeps the already-rendered creative (letting
    /// its viewability tracker fire the impression/burl) and resumes the refresh
    /// cadence on a delayed timer, instead of immediately re-auctioning (which
    /// discards the creative before it can be counted). Remote-config gated;
    /// defaults to `false` (today's behavior) so it ships dormant and can be
    /// validated per-partner from the CDN with no release. Set
    /// `MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH: true` to enable.
    private var keepsPrebidCreativeOnReattach: Bool {
        switch config.remoteValues?["MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH"] {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["1", "true", "yes", "on"].contains(s.lowercased())
        default: return false
        }
    }

    /// Resume the .prebidOnly refresh cadence WITHOUT discarding the current
    /// creative: wait one refresh interval, then re-auction. During the wait the
    /// already-rendered creative stays on screen, so its viewability tracker can
    /// fire the impression/burl. Only re-auctions if still attached and under the
    /// refresh cap. `.common` mode so it fires during scroll tracking.
    private func schedulePrebidRefresh() {
        guard hasPrebidRefreshBudget else { return }
        refreshTimer?.invalidate()
        let interval = max(config.adRefreshInterval, Self.minRefreshIntervalSec)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self, self.window != nil else { return }
            if Self.isAppInBackground { return self.schedulePrebidRefresh() }
            self.requestPrebidAd(.refresh)
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    /// Our own refresh timers wait while the app is in the background, as
    /// Prebid's does. They only run there in apps iOS keeps awake (audio,
    /// location); otherwise the app is suspended.
    private static var isAppInBackground: Bool {
        UIApplication.shared.applicationState == .background
    }

    // MARK: Detached-refresh pause (default ON — parity with Android)
    // Pause refresh while this view is fully detached from the window (pooled
    // cell) and resume on re-attach. Trims never-rendered detached-view refreshes
    // (the invalid-traffic edge + wasted auctions/CPU/battery) while keeping
    // off-screen-but-attached refreshes. ON by default; set
    // MOBILE_PAUSE_REFRESH_DETACHED = false to opt out.

    private var isPausedForDetach = false
    // Set when pause() interrupts an in-flight first auction (cold-start wait);
    // resume() then re-issues load() so the first impression isn't lost.
    private var needsReloadOnResume = false

    private var pausesRefreshWhenDetached: Bool {
        switch config.remoteValues?["MOBILE_PAUSE_REFRESH_DETACHED"] {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["1", "true", "yes", "on"].contains(s.lowercased())
        default: return true
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        viewSeenWatch.windowChanged()
        adSeenWatch.windowChanged()
        if lazyLoadPending {
            if window == nil {
                stopLazyWatch()
            } else {
                startLazyWatch()
                // After this attach's layout pass.
                DispatchQueue.main.async { [weak self] in self?.checkLazyLoad() }
            }
        }
        guard pausesRefreshWhenDetached else {
            // Refresh isn't paused while detached, so no resume() runs on the way
            // back. A slot the failed-auction cap stopped still starts again here.
            if window != nil, !lazyLoadPending {
                restartRefreshBudgetIfStale(requestIfStopped: true)
                restartAfterFailedAuctionStop()
                retryNoFillOnReattach()
            }
            return
        }
        if window == nil {
            if !isPausedForDetach { isPausedForDetach = true; pause() }
        } else if isPausedForDetach {
            isPausedForDetach = false
            resume()
        }
    }

    /// A reattach is a new chance to fill: if the failed-auction cap stopped
    /// this slot, clear the streak and ask again. Does nothing for a slot that
    /// is still refreshing, or whose refresh cap is spent.
    private func restartAfterFailedAuctionStop() {
        guard SellwildFailedAuctions.restartsOnReattach(
            stoppedByFailures: prebidStoppedByFailures,
            hasRefreshBudget: hasPrebidRefreshBudget
        ) else { return }
        prebidFailedAuctions = 0
        prebidStoppedByFailures = false
        requestPrebidAd(.reattach)
    }

    // MARK: GAM path (.both / .gamOnly)

    /// Every ad request the SDK starts comes through here, right before it goes
    /// out. The surface's first one sends `firstAdViewed`, as the web widget does
    /// when an auction starts: on `.gamOnly` the plain Google request stands in.
    private func noteAdRequest(_ reason: SellwildAdRequestReason) {
        firstAdViewedGuard.auctionStartEvents().forEach { SellwildAPIClient.shared.sendEvent($0) }
        adRequestedAt = Date()
        SellwildAPIClient.shared.sendDetail(SellwildEvent(
            event: "adRequest", action: reason.rawValue, label: zoneId ?? "",
            attributes: slotAttributes.merging(["stack": "\(resolvedAdStack)"]) { $1 }
        ))
    }

    private func requestPrebidAd(_ reason: SellwildAdRequestReason) {
        guard let prebidBanner else { return }
        noteAdRequest(reason)
        prebidBanner.loadAd()
    }

    /// Which slot of which surface, for the detailed events.
    private var slotAttributes: [String: String] {
        var attributes = firstAdViewedGuard.attributes
        attributes["slot"] = slotId
        if let feedRow { attributes["row"] = "\(feedRow)" }
        return attributes
    }

    /// Added to an ad result while `MOBILE_EVENTS_DETAIL` is on: the slot, and
    /// `ms` since the request, unless Prebid started it.
    private func takeResultDetail() -> [String: String] {
        let requestedAt = adRequestedAt
        adRequestedAt = nil
        guard SellwildAPIClient.shared.eventsDetail else { return [:] }
        var attributes = slotAttributes
        if let requestedAt { attributes["ms"] = "\(max(0, Int(Date().timeIntervalSince(requestedAt) * 1000)))" }
        return attributes
    }

    private func emitAdError(_ message: String) {
        adSeenWatch.stop()
        let detail = takeResultDetail()
        SellwildAPIClient.shared.sendEvent(SellwildEvent(
            event: "adError", action: message, label: zoneId ?? "", attributes: detail.isEmpty ? nil : detail
        ))
    }

    /// Emit `adRenderSucceeded`: an ad was drawn, on every render and refresh.
    private func emitAdRender(bidder: String? = nil, cpm: Double? = nil, size: CGSize? = nil) {
        // Bidder, bid CPM and size where Prebid drew the ad and so knows the
        // winner — the same fields the web widget sends.
        var attributes = takeResultDetail()
        if let size, size.width > 0, size.height > 0 {
            attributes["size"] = "\(Int(size.width))x\(Int(size.height))"
        }
        SellwildAPIClient.shared.sendEvent(SellwildEvent(
            event: "adRenderSucceeded", action: bidder, label: zoneId ?? "",
            amount: cpm.flatMap { $0 > 0 && $0.isFinite ? $0 : nil },
            attributes: attributes.isEmpty ? nil : attributes
        ))
        guard SellwildAPIClient.shared.eventsDetail else { return adSeenWatch.stop() }
        adSeenWatch.start(self) { [weak self] in
            guard let self else { return }
            SellwildAPIClient.shared.sendDetail(SellwildEvent(
                event: "adSeen", action: bidder, label: self.zoneId ?? "", attributes: self.slotAttributes
            ))
        }
    }

    private func loadGAM(runAuction: Bool) {
        let banner = ensureGAMBanner()
        // Re-resolve the GAM ad unit each load() in case `config` was swapped.
        banner.adUnitID = resolveGAMAdUnitID()
        banner.rootViewController = nearestViewController()

        guard runAuction, let configId = zoneId, !configId.isEmpty else {
            // No auction (.gamOnly), or no zoneId to bid against. Either way,
            // a plain GAM request so GAM line items still serve.
            noteAdRequest(refreshCount > 0 ? .refresh : .load)
            banner.load(AdManagerRequest())
            return
        }

        // Cold-start guard: Prebid init is async and races the first load(). Wait
        // briefly for readiness, then run the auction regardless — runBannerAuction
        // falls back to GAM on a Prebid miss, so the wait can only *add* Prebid
        // demand to the first impression, never drop fill.
        if !SellwildPrebidMobile.isReady(), prebidWaitAttempts < maxPrebidWaitAttempts {
            prebidWaitAttempts += 1
            prebidWaitTimer?.invalidate()
            // .common mode so the cold-start retry still fires while scrolling.
            let waitTimer = Timer(timeInterval: prebidWaitIntervalSec, repeats: false) { [weak self] _ in
                self?.loadGAM(runAuction: runAuction)
            }
            RunLoop.main.add(waitTimer, forMode: .common)
            prebidWaitTimer = waitTimer
            return
        }
        prebidWaitAttempts = 0

        noteAdRequest(refreshCount > 0 ? .refresh : .load)
        // Bidder params are configured server-side in the stored imp. Don't send
        // CMS config inline — it includes non-bidder keys that PBS rejects.
        gamAuctionUnit = SellwildPrebidMobile.runBannerAuction(
            on: banner,
            configId: configId,
            adSizes: resolvedAdSizes,
            bidderParams: [:],
            gpid: resolvedGpid,
            video: SellwildVideo.isEnabled(remoteValues: config.remoteValues, zoneId: zoneId)
        ) { [weak self] result in
            guard let self else { return }
            #if DEBUG
            print("[SellwildAdView] Prebid auction result: \(result)")
            #endif
        }
    }

    private func ensureGAMBanner() -> AdManagerBannerView {
        // Tear down a Prebid-only banner if we previously rendered one (e.g.
        // the resolved stack changed between loads).
        if let pb = prebidBanner {
            pb.stopRefresh()
            pb.removeFromSuperview()
            prebidBanner = nil
            prebidHasRenderedCreative = false
            prebidClickModalOpen = false // didDismissModal may never arrive
            boltive.stop()
        }
        if let na = nativeAdView { na.removeFromSuperview(); nativeAdView = nil }
        if let existing = gamBanner { return existing }

        let v = AdManagerBannerView(adSize: adSizeFor(cgSize: adSize.cgSize))
        // Multi-size: primary + any BANNER_SIZES fallbacks (validAdSizes).
        SellwildAdSizes.applyGAM(resolvedAdSizes, to: v)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.delegate = self
        v.adUnitID = resolveGAMAdUnitID()
        v.rootViewController = nearestViewController()
        gamBanner = v
        addPinned(v)
        return v
    }

    // MARK: Prebid-only path (.prebidOnly)

    private func loadPrebidOnly() {
        guard let configId = zoneId, !configId.isEmpty else {
            // Prebid rendering needs a configId (the stored-impression zone).
            // We deliberately do NOT fall back to a GAM request here — that
            // would incur the GAM request fees that .prebidOnly exists to avoid.
            #if DEBUG
            print("[SellwildAdView] .prebidOnly requires a zoneId. No ad loaded.")
            #endif
            delegate?.sellwildAdView?(self, didFailWithError: SellwildAdError.missingZoneIdForPrebidOnly)
            return
        }

        // Cold-start guard (mirrors the GAM path): Prebid init is async and races
        // the first load(). Unlike GAM we can't fall back to a GAM request, so a
        // premature loadAd() would no-fill and leave the slot blank. Wait briefly
        // for readiness, then load regardless once the wait budget is spent.
        if !SellwildPrebidMobile.isReady(), prebidWaitAttempts < maxPrebidWaitAttempts {
            prebidWaitAttempts += 1
            prebidWaitTimer?.invalidate()
            let waitTimer = Timer(timeInterval: prebidWaitIntervalSec, repeats: false) { [weak self] _ in
                self?.loadPrebidOnly()
            }
            RunLoop.main.add(waitTimer, forMode: .common)
            prebidWaitTimer = waitTimer
            return
        }
        prebidWaitAttempts = 0

        let banner = ensurePrebidBanner(configId: configId)
        // Attach the GPID to the Prebid-rendered impression. This path makes its
        // own PBS bid request (no GAM), so it sets imp.ext directly on the
        // rendering banner — gpid + pbadslot only, no bidder params (those are
        // server-side stored config). Skipped entirely when no base resolves.
        if let ortbExt = SellwildGpid.impExtJSON(gpid: resolvedGpid) {
            banner.setImpORTBConfig(ortbExt)
        }
        // Prebid's rendering banner owns its own auto-refresh; mirror the GAM
        // cadence when configured — floored like the GAM timer so a mis-scaled
        // AD_REFRESH_INTERVAL can't drive a sub-second refresh storm. The refresh
        // COUNT is capped in the didReceiveAdWithAdSize delegate.
        if effectiveRefreshMax > 0 {
            banner.refreshInterval = max(config.adRefreshInterval, Self.minRefreshIntervalSec)
        } else {
            // Cap 0 = no refresh. The fork defaults refreshInterval to 60s, and
            // its setter clamps 0 up to 15s — only a negative value stores 0,
            // which its AutoRefreshManager treats as "don't refresh".
            banner.refreshInterval = -1
        }
        prebidRefreshCount = 0
        prebidFailedAuctions = 0
        prebidStoppedByFailures = false
        prebidHasRenderedCreative = false
        prebidSlotFailed = false
        renderRetryInFlight = false
        requestPrebidAd(.load)
    }

    private func ensurePrebidBanner(configId: String) -> PrebidBannerView {
        // Tear down a GAM banner if we previously rendered one.
        if let gb = gamBanner {
            gb.removeFromSuperview()
            gamBanner = nil
            gamAuctionUnit = nil
            boltive.stop()
        }
        if let na = nativeAdView { na.removeFromSuperview(); nativeAdView = nil }
        if let existing = prebidBanner { return existing }

        // The (frame:configID:adSize:) convenience initializer uses Prebid's
        // standalone event handler — it makes a Prebid Server bid request and
        // renders the winning creative itself, with no ad-server (GAM) call.
        let v = PrebidBannerView(
            frame: CGRect(origin: .zero, size: adSize.cgSize),
            configID: configId,
            adSize: adSize.cgSize
        )
        // Prebid-rendered outstream (in-banner) video, no GAM: request banner +
        // video in one imp so the rendering BannerView renders whichever wins,
        // muted by default (VIDEO_SOUND_ENABLED opts a zone into sound).
        // SellwildVideo writes the fork's stored config directly (adFormats /
        // videoParameters / videoControlsConfig) — the path its own mediation
        // adapters use. Android's public rendering BannerView can't hold both
        // formats (banner-only there for now; see SellwildAdView.kt).
        if SellwildVideo.isEnabled(remoteValues: config.remoteValues, zoneId: zoneId) {
            SellwildVideo.enableOutstream(on: v, remoteValues: config.remoteValues, zoneId: zoneId)
        } else {
            // Defensive: this zone never requested video, but force the mute
            // config anyway in case a bidder/stored-imp still wins a video
            // creative on this banner-only imp. See forceDefaultMute's doc comment.
            SellwildVideo.forceDefaultMute(on: v)
        }
        // Multi-size fallback for the Prebid-rendered banner (primary set above).
        SellwildAdSizes.applyRendering(resolvedAdSizes, to: v)
        applyBannerPosition(to: v)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.delegate = self
        prebidBanner = v
        addPinned(v)
        return v
    }

    /// Send `banner.pos` when the feed supplied one (MOBILE_BANNER_POS); else
    /// leave it unset.
    private func applyBannerPosition(to banner: PrebidBannerView) {
        if bannerPosition == SellwildAdRules.posAboveTheFold {
            banner.adPosition = .aboveTheFold
        } else if bannerPosition == SellwildAdRules.posBelowTheFold {
            banner.adPosition = .belowTheFold
        }
    }

    // MARK: Prebid native path (.prebidOnly + NATIVE_ENABLED)

    private func loadPrebidNative() {
        guard let configId = zoneId, !configId.isEmpty else {
            #if DEBUG
            print("[SellwildAdView] native requires a zoneId. No ad loaded.")
            #endif
            delegate?.sellwildAdView?(self, didFailWithError: SellwildAdError.missingZoneIdForPrebidOnly)
            return
        }
        // Cold-start guard (mirrors loadPrebidOnly): native fetchDemand can race
        // Prebid init, and native is one-shot (no auto-refresh/retry) — a premature
        // no-fill strands the slot on house/blank for its lifetime. Wait briefly
        // for readiness, then load regardless once the wait budget is spent.
        if !SellwildPrebidMobile.isReady(), prebidWaitAttempts < maxPrebidWaitAttempts {
            prebidWaitAttempts += 1
            prebidWaitTimer?.invalidate()
            let waitTimer = Timer(timeInterval: prebidWaitIntervalSec, repeats: false) { [weak self] _ in
                self?.loadPrebidNative()
            }
            RunLoop.main.add(waitTimer, forMode: .common)
            prebidWaitTimer = waitTimer
            return
        }
        prebidWaitAttempts = 0
        let native = ensureNativeAdView(configId: configId)
        noteAdRequest(.load)
        native.load()
    }

    private func ensureNativeAdView(configId: String) -> SellwildNativeAdView {
        // Tear down banner render paths if we previously rendered one.
        if let gb = gamBanner { gb.removeFromSuperview(); gamBanner = nil; gamAuctionUnit = nil }
        if let pb = prebidBanner { pb.stopRefresh(); pb.removeFromSuperview(); prebidBanner = nil; prebidHasRenderedCreative = false; prebidClickModalOpen = false }
        // Native assets render in our own views — nothing for Boltive to watch.
        boltive.stop()
        if let existing = nativeAdView { return existing }

        let cap = SellwildNative.maxHeight(
            remoteValues: config.remoteValues,
            zoneId: zoneId,
            fallback: adSize.cgSize.height
        )
        let v = SellwildNativeAdView(config: config, zoneId: configId, maxHeight: cap)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.onLoaded = { [weak self] in
            guard let self else { return }
            // Native filled — hide the house backdrop so it can't show through the
            // transparent native template (otherwise: two overlapping ads).
            self.houseView?.isHidden = true
            self.applyAudioGuard()
            self.delegate?.sellwildAdViewDidLoad?(self)
            // Native fills to the (capped) height; report it so the host slot
            // resizes to the template rather than clipping.
            self.delegate?.sellwildAdView?(self, didRenderWithSize: CGSize(width: self.adSize.cgSize.width, height: cap))
            self.delegate?.sellwildAdView?(self, didReceiveImpressionForZoneId: self.zoneId ?? "")
            self.emitAdRender()
        }
        v.onClick = { [weak self] in
            guard let self else { return }
            self.delegate?.sellwildAdViewDidRecordClick?(self)
            SellwildAPIClient.shared.sendEvent(SellwildSurfaceEvents.adClick(zoneId: self.zoneId))
        }
        v.onFailed = { [weak self] error in
            guard let self else { return }
            self.delegate?.sellwildAdView?(self, didFailWithError: error)
            self.emitAdError(error.localizedDescription)
            // Native no-fill — the house backdrop (installed in load()) is still
            // showing, so record it as a house impression, matching the banner
            // no-fill callbacks. No-op unless the house view is actually visible.
            self.recordHouseImpressionIfShowing()
        }
        nativeAdView = v
        // Pin top/leading/trailing, but bottom is `<=` so the native view can
        // render shorter than the slot (under its own height cap) without
        // fighting the cap constraint.
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor),
            v.leadingAnchor.constraint(equalTo: leadingAnchor),
            v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
        return v
    }

    // MARK: Layout

    private func addPinned(_ child: UIView) {
        addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: topAnchor),
            child.bottomAnchor.constraint(equalTo: bottomAnchor),
            child.leadingAnchor.constraint(equalTo: leadingAnchor),
            child.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    // MARK: House ad backdrop

    /// Create (once) and populate the house-ad backdrop for this slot. Content
    /// precedence: CMS house image → feed-supplied listing (MREC only) → nothing.
    /// Called on every `load()`; content is refreshed but the view is reused.
    private func installHouseBackdrop() {
        let creative = SellwildHouseAd.resolve(
            remoteValues: config.remoteValues, zoneId: zoneId, size: adSize.cgSize
        )
        let listing = houseFallbackListing
        let isMREC = adSize.cgSize.width >= 300 && adSize.cgSize.height >= 250
        guard SellwildHouseAd.isEnabled(remoteValues: config.remoteValues),
              creative != nil || (listing != nil && isMREC) else {
            houseView?.isHidden = true
            return
        }

        let view = houseView ?? {
            let v = SellwildHouseAdView(frame: bounds)
            v.translatesAutoresizingMaskIntoConstraints = false
            insertSubview(v, at: 0) // behind any paid creative
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: topAnchor),
                v.bottomAnchor.constraint(equalTo: bottomAnchor),
                v.leadingAnchor.constraint(equalTo: leadingAnchor),
                v.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            houseView = v
            return v
        }()
        view.isHidden = false

        if let creative {
            view.onTap = { [weak self] in self?.openHouseURL(creative.clickURL) }
            view.showImage(creative)
            houseListingId = nil
        } else if let listing {
            view.onTap = { [weak self] in
                guard let self else { return }
                SellwildAPIClient.shared.sendEvent(ifAny: SellwildSurfaceEvents.listingClick(listing))
                self.openHouseURL(listing.tapURL(partnerCode: self.config.partnerCode, bhTag: self.config.bhTag))
            }
            view.showListing(listing, config: config)
            houseListingId = listing.id
        }
    }

    /// Fire the house-impression callback when the backdrop is actually visible.
    /// The callback fires on every no-fill; the detailed `houseAdImpression` event
    /// goes once per row and listing (or image), as on web.
    private func recordHouseImpressionIfShowing() {
        guard let houseView, !houseView.isHidden else { return }
        SellwildAPIClient.shared.sendDetail(firstAdViewedGuard.houseAdImpression(
            row: feedRow, zoneId: zoneId ?? "", size: adSize.cgSize, listingId: houseListingId
        ))
        delegate?.sellwildAdView?(self, didRecordHouseImpressionForZoneId: zoneId ?? "")
    }

    /// Best-effort, SDK-surface mute of auto-playing creative audio in this
    /// slot's WebView(s). No Prebid-fork dependency. See `SellwildAdAudioGuard`.
    private func applyAudioGuard() {
        SellwildAdAudioGuard.apply(to: self, remoteValues: config.remoteValues)
    }

    /// Defense-in-depth against outstream audio a request-side mute config
    /// doesn't guarantee is honored:
    ///  1. Placement validation — detect when the winning bid is actually
    ///     video/VAST despite this zone not requesting video (a bidder or
    ///     stored-imp ignoring the requested `imp.video` absence). Reports the
    ///     mismatch via analytics so we get real visibility into how often it
    ///     happens, rather than only muting silently.
    ///  2. Direct player enforcement — force-mute the actual rendered
    ///     `AVPlayer` (found by walking for an `AVPlayerLayer`-backed subview,
    ///     the same pattern `SellwildAdAudioGuard` uses for `WKWebView`), not
    ///     just the request-side `videoControlsConfig` — the same class of bug
    ///     already seen once (a config write not surviving to render).
    /// Runs on EVERY render, since a video creative can win regardless of
    /// whether this zone requested video.
    private func enforceVideoMuteAndValidatePlacement(on bannerView: PrebidBannerView) {
        let expectedVideo = SellwildVideo.isEnabled(remoteValues: config.remoteValues, zoneId: zoneId)
        let bid = bannerView.lastBidResponse?.winningBid
        let looksLikeVideo = bid?.adFormat == .video
            || bid?.videoAdConfiguration != nil
            || (bid?.adm?.contains("<VAST") ?? false)
        guard looksLikeVideo else { return }

        if !expectedVideo {
            #if DEBUG
            print("[SellwildAdView][prebidOnly] ⚠️ placement mismatch — video creative won a banner-only zone \(zoneId ?? "?")")
            #endif
            SellwildAPIClient.shared.sendEvent(SellwildEvent(event: "placementMismatch", label: zoneId ?? ""))
        }

        let wantsSound = expectedVideo && SellwildVideo.soundEnabled(remoteValues: config.remoteValues, zoneId: zoneId)
        for layer in playerLayers(in: bannerView) {
            layer.player?.isMuted = !wantsSound
        }
    }

    /// Depth-first collect every `AVPlayerLayer`-backed view in the subtree
    /// rooted at `root` (mirrors `SellwildAdAudioGuard.webViews(in:)`).
    private func playerLayers(in root: UIView) -> [AVPlayerLayer] {
        var found: [AVPlayerLayer] = []
        if let layer = root.layer as? AVPlayerLayer { found.append(layer) }
        for sub in root.subviews { found.append(contentsOf: playerLayers(in: sub)) }
        return found
    }

    private func openHouseURL(_ urlString: String?) {
        // http/https only — the click URL is remote CMS config; never hand an
        // arbitrary scheme (tel:/mailto:/deep link) to UIApplication.open.
        guard let url = SellwildSafeURL.external(urlString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: Boltive (ad quality)

    /// Monitor this render with Boltive when the policy allows it.
    private func monitorWithBoltive(_ bannerView: UIView, network: SellwildBoltive.Network,
                                    tag: SellwildBoltiveController.Tag, source: String) {
        let monitored = boltive.renderDidSucceed(
            bannerView: bannerView,
            network: network,
            remoteValues: config.remoteValues,
            zoneId: zoneId,
            tag: tag
        ) { [weak self] blocked in
            self?.handleBoltiveBlock(blocked)
        }
        if monitored { boltiveSource = source }
    }

    /// Boltive blanked a flagged creative. Hide it, show the house backdrop
    /// instead of a blank slot, report it, then re-auction if the refresh cap
    /// has budget (the reload counts against the cap). The next successful
    /// render un-hides the banner.
    private func handleBoltiveBlock(_ blocked: UIView) {
        // Ignore a late callback for a banner we've since torn down.
        guard blocked === gamBanner || blocked === prebidBanner else { return }
        #if DEBUG
        print("[SellwildBoltive] ⛔️ creative blocked — zone \(zoneId ?? "?"), source \(boltiveSource)")
        #endif
        blocked.isHidden = true
        adSeenWatch.stop()
        houseView?.isHidden = false
        delegate?.sellwildAdView?(self, didBlockAdForZoneId: zoneId ?? "")
        SellwildAPIClient.shared.sendEvent(SellwildEvent(event: "adBlocked", action: boltiveSource, label: zoneId ?? ""))
        recordHouseImpressionIfShowing()
        guard !isPausedForDetach else { return }
        if blocked === gamBanner {
            refreshTimer?.invalidate()
            refreshTimer = nil
            guard effectiveRefreshMax > 0, refreshCount < effectiveRefreshMax else { return }
            refreshCount += 1
            load()
        } else if hasPrebidRefreshBudget {
            requestPrebidAd(.retry)
        }
    }

    // MARK: Refresh (GAM path only — Prebid path self-refreshes)

    /// Floor for the GAM manual-refresh timer so a mis-scaled `AD_REFRESH_INTERVAL`
    /// (e.g. a seconds value misread as ms) can't fire a sub-second refresh storm.
    private static let minRefreshIntervalSec: TimeInterval = 10

    private func scheduleRefresh() {
        // Detached (paused for detach): a GAM load that lands after pause() must
        // not re-arm refresh on an off-window view — resume() restarts it.
        guard !isPausedForDetach else { return }
        guard effectiveRefreshMax > 0 else { return }
        guard refreshCount < effectiveRefreshMax else { return }
        refreshTimer?.invalidate() // never stack refresh timers (resume()/re-load)
        let interval = max(config.adRefreshInterval, Self.minRefreshIntervalSec)
        // .common mode so a due refresh still fires while the table view is being
        // scrolled (default-mode timers are paused during scroll tracking).
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            if Self.isAppInBackground { return self.scheduleRefresh() }
            self.refreshCount += 1
            self.load()
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    // Google-provided test ad units. /6499/example/banner only fills 320x50;
    // mrec / leaderboard / etc. need their own test units or they no-fill.
    private static let gamTestAdUnitBanner   = "/6499/example/banner"
    private static let gamTestAdUnitAdaptive = "/21775744923/example/adaptive-banner"

    /// Resolve the GAM ad unit ID. Order of preference:
    /// 1. `config.gamTag` (the real GAM ad unit path provisioned by the CMS).
    /// 2. `config.remoteValues["GAM"]` raw passthrough, if set.
    /// 3. A size-appropriate Google test ad unit (320x50 → banner test unit,
    ///    everything else → adaptive-banner test unit which fills 300x250,
    ///    728x90, 300x600, 160x600). Mirrors Android's size-aware fallback so
    ///    demos render an ad even when the CMS hasn't provisioned `GAM`.
    private func resolveGAMAdUnitID() -> String {
        if let tag = config.gamTag, !tag.isEmpty {
            return tag
        }
        if let remoteGAM = config.remoteValues?["GAM"] as? String,
           !remoteGAM.isEmpty {
            return remoteGAM
        }
        let size = adSize.cgSize
        let testUnit = (size.width == 320 && size.height == 50)
            ? Self.gamTestAdUnitBanner
            : Self.gamTestAdUnitAdaptive
        #if DEBUG
        print("[SellwildAdView] No GAM ad unit configured. Falling back to "
            + "Google's test ad unit `\(testUnit)`. Set `GAM` in your CMS "
            + "config to enable production fill.")
        #endif
        return testUnit
    }

    private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let vc = r as? UIViewController { return vc }
            responder = r.next
        }
        return nil
    }
}

// MARK: - Errors

public enum SellwildAdError: Error, LocalizedError {
    /// `.prebidOnly` was resolved for a placement with no `zoneId`, so no
    /// Prebid configId is available and no ad can be requested.
    case missingZoneIdForPrebidOnly

    /// A native demand request returned no fill for the placement.
    case nativeNoFill

    public var errorDescription: String? {
        switch self {
        case .missingZoneIdForPrebidOnly:
            return "SellwildAdView resolved to .prebidOnly but has no zoneId; "
                + "Prebid rendering requires a configId."
        case .nativeNoFill:
            return "Native demand request returned no fill."
        }
    }
}

// MARK: - GAM BannerViewDelegate (.both / .gamOnly)

extension SellwildAdView: GoogleMobileAds.BannerViewDelegate {

    public func bannerViewDidReceiveAd(_ bannerView: GoogleMobileAds.BannerView) {
        // Un-hide after a Boltive block (handleBoltiveBlock hides the banner).
        bannerView.isHidden = false
        // Paid creative rendered — hide the house backdrop so a transparent or
        // smaller-than-slot creative can't let it bleed through (re-shown on a
        // subsequent no-fill). Mirrors the native path; don't rely on the
        // creative being opaque and full-slot.
        houseView?.isHidden = true
        applyAudioGuard()
        delegate?.sellwildAdViewDidLoad?(self)
        // Report the actual rendered creative size so multi-size fallbacks (e.g.
        // a 320x50 win in a 300x250 request) resize the host slot.
        delegate?.sellwildAdView?(self, didRenderWithSize: bannerView.adSize.size)
        delegate?.sellwildAdView?(self, didReceiveImpressionForZoneId: zoneId ?? "")
        lastRenderAt = Date()
        emitAdRender()
        // GAM path: Boltive reads advertiser/creative/line item from the GMA
        // response info itself.
        monitorWithBoltive(bannerView, network: .gam,
                           tag: .init(adUnitId: bannerView.adUnitID), source: "gam")
        scheduleRefresh()
    }

    public func bannerView(_ bannerView: GoogleMobileAds.BannerView,
                           didFailToReceiveAdWithError error: Error) {
        // No-fill — surface the house backdrop (re-shown in case a prior fill
        // hid it) so the slot isn't blank, then record the house impression.
        houseView?.isHidden = false
        delegate?.sellwildAdView?(self, didFailWithError: error)
        emitAdError(error.localizedDescription)
        recordHouseImpressionIfShowing()
        scheduleRefresh()
    }

    public func bannerViewDidRecordClick(_ bannerView: GoogleMobileAds.BannerView) {
        delegate?.sellwildAdViewDidRecordClick?(self)
        SellwildAPIClient.shared.sendEvent(SellwildSurfaceEvents.adClick(zoneId: zoneId))
    }
}

// MARK: - Prebid BannerViewDelegate (.prebidOnly)

extension SellwildAdView: PrebidBannerViewDelegate {

    public func bannerViewPresentationController() -> UIViewController? {
        let vc = nearestViewController()
        #if DEBUG
        if vc == nil {
            print("[SellwildAdView][prebidOnly] ⚠️ no presentation view controller — "
                + "the view isn't in a VC hierarchy yet; Prebid rendering may fail. "
                + "Ensure the ad view is added to a live view controller before load().")
        }
        #endif
        return vc
    }

    public func bannerView(_ bannerView: PrebidBannerView,
                           didReceiveAdWithAdSize adSize: CGSize) {
        // Cap .prebidOnly auto-refresh at effectiveRefreshMax. Prebid's internal
        // auto-refresh is otherwise unbounded (unlike the counted GAM path). This
        // fires on the initial render plus each refresh, so stop once the refresh
        // budget is spent. Fails safe: if the fork ever stopped firing this on
        // refresh, behavior is just today's (uncapped) — never a regression.
        if effectiveRefreshMax > 0 {
            prebidRefreshCount += 1
            if prebidRefreshCount > effectiveRefreshMax { bannerView.stopRefresh() }
        }
        prebidFailedAuctions = 0
        prebidStoppedByFailures = false
        prebidHasRenderedCreative = true
        prebidSlotFailed = false
        renderRetryInFlight = false
        lastRenderAt = Date()
        // Un-hide after a Boltive block (handleBoltiveBlock hides the banner).
        bannerView.isHidden = false
        // The fork keeps the ORTB bid (crid/cid) internal; the bidder and
        // advertiser domain are what the public Bid exposes.
        let bid = bannerView.lastBidResponse?.winningBid
        let bidder = bid?.targetingInfo?["hb_bidder"]
        let renderedSize = SellwildAdSizes.renderedSize(reported: adSize, primary: self.adSize.cgSize)
        if renderedSize != adSize {
            // A bid with no w/h. Report it so we can see which bidders send them.
            #if DEBUG
            print("[SellwildAdView][prebidOnly] ⚠️ bid has no size (reported \(adSize)) — bidder \(bidder ?? "?"), zone \(zoneId ?? "?"); using \(renderedSize)")
            #endif
            SellwildAPIClient.shared.sendEvent(SellwildEvent(event: "adSizeMissing", action: bidder ?? "unknown", label: zoneId ?? ""))
        }
        #if DEBUG
        print("[SellwildAdView][prebidOnly] ✅ rendered — size \(renderedSize), bidder \(bidder ?? "?"), zone \(zoneId ?? "?")")
        #endif
        // Paid creative rendered — hide the house backdrop so a transparent or
        // smaller-than-slot creative can't let it bleed through. NOTE: Prebid's
        // rendering banner self-refreshes with a teardown gap the backdrop used
        // to cover; that gap now shows the slot background briefly instead of
        // house inventory. Acceptable vs. the bleed-through it prevents, and only
        // affects .prebidOnly with refresh enabled.
        houseView?.isHidden = true
        applyAudioGuard()
        enforceVideoMuteAndValidatePlacement(on: bannerView)
        delegate?.sellwildAdViewDidLoad?(self)
        delegate?.sellwildAdView?(self, didRenderWithSize: renderedSize)
        delegate?.sellwildAdView?(self, didReceiveImpressionForZoneId: zoneId ?? "")
        renderedBidder = bidder
        emitAdRender(bidder: bidder, cpm: bid.map { Double($0.price) }, size: renderedSize)
        let adomain = (bid?.meta?["advertiserDomains"] as? [String])?.first
        monitorWithBoltive(bannerView, network: .prebid,
                           tag: .init(adUnitId: zoneId, advertiserId: adomain, sspRefreshCode: bidder),
                           source: bidder ?? "prebid")
    }

    public func bannerView(_ bannerView: PrebidBannerView,
                           didFailToReceiveAdWith error: Error) {
        // Loud on purpose: this is how we diagnose why .prebidOnly renders blank.
        #if DEBUG
        print("[SellwildAdView][prebidOnly] ❌ failed to render — zone \(zoneId ?? "?"): "
            + "\(error.localizedDescription)")
        #endif
        // No-fill — surface the house backdrop (re-shown in case a prior fill
        // hid it) so the slot isn't blank, then record the house impression.
        houseView?.isHidden = false
        // Stop refreshing after maxFailedAuctions failed auctions in a row. The
        // fork checks the stop flag before its next refresh request; a reattach
        // or load() clears it.
        let auctionFailed = SellwildFailedAuctions.isFailedAuction(error.localizedDescription)
        let wasRetry = renderRetryInFlight
        renderRetryInFlight = false
        prebidSlotFailed = true
        scheduleRenderRetry(auctionFailed: auctionFailed, wasRetry: wasRetry)
        if auctionFailed {
            prebidFailedAuctions += 1
            if SellwildFailedAuctions.reachedCap(prebidFailedAuctions, max: config.maxFailedAuctions) {
                #if DEBUG
                print("[SellwildAdView][prebidOnly] \(prebidFailedAuctions) failed auctions in a row — refresh stopped, zone \(zoneId ?? "?")")
                #endif
                bannerView.stopRefresh()
                prebidStoppedByFailures = true
            }
        }
        delegate?.sellwildAdView?(self, didFailWithError: error)
        emitAdError(error.localizedDescription)
        recordHouseImpressionIfShowing()
    }

    // Prebid's rendering BannerView has no click callback — a click surfaces as
    // either an ad modal (in-app browser / App Store sheet) or leaving the app.
    // Report either as the same click the GAM path reports via
    // bannerViewDidRecordClick (delegate + "click" event).
    public func bannerViewWillPresentModal(_ bannerView: PrebidBannerView) {
        prebidClickModalOpen = true
        recordPrebidClick()
    }

    public func bannerViewDidDismissModal(_ bannerView: PrebidBannerView) {
        prebidClickModalOpen = false
    }

    public func bannerViewWillLeaveApplication(_ bannerView: PrebidBannerView) {
        // Leaving from inside a click-opened modal is the same click.
        guard !prebidClickModalOpen else { return }
        recordPrebidClick()
    }

    private func recordPrebidClick() {
        delegate?.sellwildAdViewDidRecordClick?(self)
        SellwildAPIClient.shared.sendEvent(SellwildSurfaceEvents.adClick(zoneId: zoneId, bidder: renderedBidder))
    }
}

// MARK: - Delegate Protocol

@objc
public protocol SellwildAdViewDelegate: AnyObject {
    @objc optional func sellwildAdViewDidLoad(_ adView: SellwildAdView)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didReceiveImpressionForZoneId zoneId: String)
    @objc optional func sellwildAdViewDidRecordClick(_ adView: SellwildAdView)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didFailWithError error: Error)
    /// The ad rendered at `size` (points). Fires on every render so a host can
    /// resize its slot to the actual creative — the winning multi-size banner,
    /// an outstream video, or the capped native template. Enables dynamic
    /// sizing where the slot isn't a fixed banner (React Native especially).
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didRenderWithSize size: CGSize)
    /// A house ad backfilled an empty slot (no-fill). NOT a paid impression —
    /// report it separately. Fires only when the house backdrop is actually
    /// visible. See `SellwildHouseAd`.
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didRecordHouseImpressionForZoneId zoneId: String)
    /// Boltive flagged and blanked the rendered creative (only when
    /// `MOBILE_BOLTIVE_ENABLED` is on). The SDK shows the house backdrop and
    /// re-auctions if the refresh cap allows; no host action is required.
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didBlockAdForZoneId zoneId: String)
}
