import UIKit

// SellwildAdView's remote switches for ad loading (SellwildAdRules): the lazy
// first request, the refresh cap that starts again, the retries, and what a
// reused feed cell does on a new row. Every switch is off unless the config
// sets it.
extension SellwildAdView {

    /// What the switches keep about one slot.
    struct LoadState {
        /// Between pause() and the next resume() or load().
        var isPaused = false
        /// The last .prebidOnly request left the slot without an ad.
        var slotFailed = false
        /// When this slot last rendered an ad. An old one restarts the refresh
        /// cap: see `restartRefreshBudgetIfStale`.
        var lastRenderAt: Date?
        /// MOBILE_RENDER_RETRY: the one new request after a render failure.
        var renderRetryTimer: SellwildScheduled?
        var renderRetryInFlight = false
        /// MOBILE_LAZY_FIRST_LOAD: the first request waits for the slot to come
        /// near the screen.
        var firstLoadStarted = false
        var lazyLoadPending = false
        var lazyObservations: [NSKeyValueObservation] = []
        /// The switches of the config whose JSON is `switchesSource`.
        var switches: SellwildAdRules.Switches?
        var switchesSource: Data?
    }

    /// The SellwildAdRules switches of the current config, parsed once per
    /// config (`config.remoteValues` parses the whole payload on every read).
    private var switches: SellwildAdRules.Switches {
        if let cached = loading.switches, loading.switchesSource == config.remoteJSON { return cached }
        let parsed = SellwildAdRules.switches(config.remoteValues)
        loading.switches = parsed
        loading.switchesSource = config.remoteJSON
        return parsed
    }

    /// Every .prebidOnly request goes out here. Nothing without a banner.
    func requestPrebidAd(_ reason: SellwildAdRequestReason) {
        guard let prebidBanner else { return }
        noteAdRequest(reason)
        environment.network.loadPrebid(prebidBanner)
    }

    // MARK: A reused feed cell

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
            let hadStopped = !hasPrebidRefreshBudget || failedAuctions.stopped
            prebidRefreshCount = 0
            failedAuctions = .init()
            // Paused for detach: resume() asks when the cell is back on screen.
            if hadStopped, !isPausedForDetach, !needsReloadOnResume, !loading.lazyLoadPending {
                requestPrebidAd(.newRow)
            }
        case .both, .gamOnly:
            let hadStopped = refreshCount >= effectiveRefreshMax
            refreshCount = 0
            if hadStopped { scheduleRefresh() }
        }
    }

    /// Send `banner.pos` when the feed supplied one (MOBILE_BANNER_POS); else
    /// leave it unset.
    func applyBannerPosition(to banner: PrebidBannerView) {
        if bannerPosition == SellwildAdRules.posAboveTheFold {
            banner.adPosition = .aboveTheFold
        } else if bannerPosition == SellwildAdRules.posBelowTheFold {
            banner.adPosition = .belowTheFold
        }
    }

    // MARK: Lazy first load (MOBILE_LAZY_FIRST_LOAD, default OFF)
    // Hold the first request until the slot is within about one screen of the
    // visible area, so a slot far down a long page does not ask for an ad the
    // reader may never reach. Off: load() asks at once, as before.

    /// True when load() must wait: the switch is on and the slot is far away.
    func defersFirstLoad() -> Bool {
        if loading.firstLoadStarted { return false }
        if !switches.lazyFirstLoad || isNearScreen {
            loading.firstLoadStarted = true
            loading.lazyLoadPending = false
            stopLazyWatch()
            return false
        }
        loading.lazyLoadPending = true
        startLazyWatch()
        return true
    }

    /// Whether resume() found the slot still waiting for its first request;
    /// the wait goes on.
    func resumesLazyWait() -> Bool {
        guard loading.lazyLoadPending else { return false }
        startLazyWatch()
        checkLazyLoad()
        return true
    }

    /// The view moved to a window or left it.
    func lazyWatchWindowChanged() {
        guard loading.lazyLoadPending else { return }
        guard window != nil else { return stopLazyWatch() }
        startLazyWatch()
        // After this attach's layout pass.
        DispatchQueue.main.async { [weak self] in self?.checkLazyLoad() }
    }

    func checkLazyLoad() {
        guard loading.lazyLoadPending, !loading.isPaused, isNearScreen else { return }
        load()
    }

    /// In a window, with a size, and within one screen of the visible area.
    private var isNearScreen: Bool {
        guard let window, !bounds.isEmpty else { return false }
        let frame = convert(bounds, to: nil)
        return SellwildAdRules.isNearViewport(
            top: Double(frame.minY), bottom: Double(frame.maxY), screenHeight: Double(window.bounds.height)
        )
    }

    /// Watch every scroll view this slot sits in.
    private func startLazyWatch() {
        guard loading.lazyObservations.isEmpty, window != nil else { return }
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                loading.lazyObservations.append(scroll.observe(\.contentOffset) { [weak self] _, _ in
                    self?.checkLazyLoad()
                })
            }
            ancestor = view.superview
        }
    }

    private func stopLazyWatch() {
        loading.lazyObservations.forEach { $0.invalidate() }
        loading.lazyObservations = []
    }

    // MARK: Back on screen

    /// A slot that came back on screen without having been paused
    /// (MOBILE_PAUSE_REFRESH_DETACHED off): start it again if it had stopped.
    func restartStoppedSlot() {
        guard !loading.lazyLoadPending else { return }
        restartRefreshBudgetIfStale(requestIfStopped: true)
        restartAfterFailedAuctionStop()
        retryNoFillOnReattach()
    }

    /// A reattach is a new chance to fill: if the failed-auction cap stopped
    /// this slot, clear the streak and ask again. Does nothing for a slot that
    /// is still refreshing, or whose refresh cap is spent.
    private func restartAfterFailedAuctionStop() {
        guard SellwildFailedAuctions.restartsOnReattach(
            stoppedByFailures: failedAuctions.stopped,
            hasRefreshBudget: hasPrebidRefreshBudget
        ) else { return }
        failedAuctions = .init()
        requestPrebidAd(.reattach)
    }

    /// MOBILE_RETRY_NOFILL_ON_REATTACH (default OFF): with refresh off, a slot
    /// whose request left it without an ad asks once more each time it comes
    /// back on screen. No timer: one request per reattach.
    func retryNoFillOnReattach() {
        guard resolvedAdStack == .prebidOnly, prebidBanner != nil,
              SellwildAdRules.retriesNoFillOnReattach(
                enabled: switches.retryNoFillOnReattach,
                refreshMax: effectiveRefreshMax,
                slotFailed: loading.slotFailed
              )
        else { return }
        loading.slotFailed = false
        requestPrebidAd(.reattach)
    }

    /// MOBILE_REFRESH_BUDGET_RESET_MINUTES (default 0 = off): when this slot's
    /// last render is older than that, its refresh cap starts again. Called
    /// when the slot comes back on screen and when the app returns to the
    /// front. `requestIfStopped`: also ask for an ad now if the cap had been
    /// spent.
    func restartRefreshBudgetIfStale(requestIfStopped: Bool) {
        guard effectiveRefreshMax > 0,
              SellwildAdRules.budgetResets(
                resetSec: switches.refreshBudgetResetSec,
                lastRenderAt: loading.lastRenderAt, now: environment.now()
              )
        else { return }
        loading.lastRenderAt = nil // once per render
        switch resolvedAdStack {
        case .prebidOnly:
            let hadStopped = !hasPrebidRefreshBudget
            prebidRefreshCount = 0
            if hadStopped, requestIfStopped { requestPrebidAd(.reattach) }
        case .both, .gamOnly:
            let hadStopped = refreshCount >= effectiveRefreshMax
            refreshCount = 0
            if hadStopped, requestIfStopped { scheduleRefresh() }
        }
    }

    @objc func appWillEnterForeground() {
        // Only for a slot that is on screen and running; a detached one resets
        // when it comes back (resume()).
        restartRefreshBudgetIfStale(requestIfStopped: window != nil && !loading.isPaused)
    }

    // MARK: Render retry (MOBILE_RENDER_RETRY, default OFF)

    /// A .prebidOnly request ended without an ad. When a won creative failed to
    /// render, ask once more about a second later. One retry per failure: if
    /// the retry fails to render too, the slot waits for its normal refresh.
    func noteFailedRequest(_ message: String) {
        let wasRetry = loading.renderRetryInFlight
        loading.renderRetryInFlight = false
        loading.slotFailed = true
        guard SellwildAdRules.retriesAfterRenderFailure(
            enabled: switches.renderRetry,
            failure: .init(
                auctionFailed: SellwildFailedAuctions.isFailedAuction(message),
                wasRetry: wasRetry,
                attached: window != nil,
                paused: loading.isPaused,
                inBackground: environment.isAppInBackground()
            ),
            refreshMax: effectiveRefreshMax,
            hasRefreshBudget: hasPrebidRefreshBudget
        ) else { return }
        loading.renderRetryTimer?.cancel()
        let delay = SellwildAdRules.renderRetryDelaySec
        loading.renderRetryTimer = environment.scheduler.schedule(after: delay) { [weak self] in
            self?.retryAfterRenderFailure()
        }
    }

    /// Only while still on screen, running and in front a second later.
    private func retryAfterRenderFailure() {
        guard window != nil, !loading.isPaused, !environment.isAppInBackground() else { return }
        loading.renderRetryInFlight = true
        requestPrebidAd(.retry)
    }
}
