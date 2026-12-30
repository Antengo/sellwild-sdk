import UIKit
import GoogleMobileAds
import SellwildPrebidSDK

// SellwildAdView's ad-quality monitoring and first-load timing, apart so the
// view's own file stays within its size budget.
extension SellwildAdView {

    // MARK: Boltive (ad quality)

    /// Monitor this render with Boltive when the policy allows it.
    func monitorWithBoltive(_ bannerView: UIView, network: SellwildBoltive.Network,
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
    func handleBoltiveBlock(_ blocked: UIView) {
        // Ignore a late callback for a banner we've since torn down.
        guard blocked === gamBanner || blocked === prebidBanner else { return }
        SellwildLog.debug("[SellwildBoltive] creative blocked — zone \(zoneLabel), source \(boltiveSource)")
        blocked.isHidden = true
        adSeenWatch.stop()
        houseView?.isHidden = false
        delegate?.sellwildAdView?(self, didBlockAdForZoneId: zoneLabel)
        environment.events.sendEvent(SellwildEvent(event: "adBlocked", action: boltiveSource, label: zoneLabel))
        recordHouseImpressionIfShowing()
        guard !isPausedForDetach else { return }
        if blocked === gamBanner {
            refreshTimer?.cancel()
            refreshTimer = nil
            guard effectiveRefreshMax > 0, refreshCount < effectiveRefreshMax else { return }
            refreshCount += 1
            load()
        } else if hasPrebidRefreshBudget {
            requestPrebidAd(.retry)
        }
    }

    // MARK: ad.firstLoad timing (FAILURES.md 18.1)

    /// From the first load() to the first render, once per zone per process.
    func startFirstLoadTimer() {
        if firstLoadTimer == nil && !firstLoadTimed {
            firstLoadTimer = SellwildTiming.start("ad.firstLoad", zoneId: zoneLabel)
        }
    }

    func recordFirstLoad() {
        guard let timer = firstLoadTimer else { return }
        firstLoadTimer = nil
        firstLoadTimed = true
        if SellwildTiming.claimOnce("ad.firstLoad:\(zoneLabel)") { _ = timer() }
    }
}
