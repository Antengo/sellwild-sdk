import XCTest
import UIKit
import GoogleMobileAds
import SellwildPrebidSDK
@testable import SellwildSDK

/// The ad view's remote switches for ad loading (SellwildAdRules), through the
/// view: each is off unless the config sets it.
final class SellwildAdViewLoadingTests: ViewTestCase {

    private let noBids = "No bids: There are no bids"
    private let renderFailure = "SDK internal error: Creative factory Timeout"

    private func makeView(_ stack: String, _ overrides: [String: Any] = [:], refreshMax: Int = 0,
                          maxFailedAuctions: Int = 0) throws -> SellwildAdView {
        var config = try AppConfigFactory.config(overrides.merging(["AD_STACK": stack]) { $1 }, partnerCode: "minimal")
        config.gamTag = "/1/app/mrec"
        config.adRefreshMaxMobile = refreshMax
        config.adRefreshInterval = 30
        config.maxFailedAuctions = maxFailedAuctions
        network.ready = true
        return SellwildAdView(config: config, adSize: .mrec300x250, zoneId: "43")
    }

    private func fail(_ view: SellwildAdView, _ message: String) throws {
        view.bannerView(try XCTUnwrap(view.prebidBanner), didFailToReceiveAdWith: NSError(
            domain: "prebid", code: 1, userInfo: [NSLocalizedDescriptionKey: message]))
    }

    private func render(_ view: SellwildAdView) throws {
        view.bannerView(try XCTUnwrap(view.prebidBanner), didReceiveAdWithAdSize: CGSize(width: 300, height: 250))
    }

    private func returnToFront() {
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    // MARK: MOBILE_LAZY_FIRST_LOAD

    /// A slot far down a long page in a window.
    private func farSlot(_ overrides: [String: Any] = [:], in host: Host) throws -> (SellwildAdView, UIScrollView) {
        let view = try makeView("prebidOnly", ["MOBILE_LAZY_FIRST_LOAD": true].merging(overrides) { $1 })
        let scroll = UIScrollView(frame: host.window.bounds)
        scroll.contentSize = CGSize(width: 400, height: 10_000)
        view.frame.origin.y = 5000
        host.add(scroll)
        scroll.addSubview(view)
        return (view, scroll)
    }

    func testAFarSlotAsksOnceItComesNear() throws {
        let host = Host()
        let (view, scroll) = try farSlot(in: host)
        view.load()
        view.load()
        XCTAssertTrue(network.prebidLoads.isEmpty)
        XCTAssertEqual(recorder.names(), ["view"], "the surface loaded; no auction started")

        scroll.contentOffset.y = 4000
        XCTAssertEqual(network.prebidLoads.count, 1)
        XCTAssertEqual(recorder.names(), ["view", "firstAdViewed"])
        scroll.contentOffset.y = 4100
        XCTAssertEqual(network.prebidLoads.count, 1, "once")
        withExtendedLifetime(host) {}
    }

    func testAPausedSlotKeepsWaitingAndAsksAfterResume() throws {
        let host = Host()
        let (view, scroll) = try farSlot(in: host)
        view.load()
        view.pause()
        scroll.contentOffset.y = 4500
        XCTAssertTrue(network.prebidLoads.isEmpty)
        view.resume()
        XCTAssertEqual(network.prebidLoads.count, 1)
        withExtendedLifetime(host) {}
    }

    func testASlotLoadedOutsideAWindowAsksOnceAttached() throws {
        let view = try makeView("prebidOnly", ["MOBILE_LAZY_FIRST_LOAD": true, "MOBILE_PAUSE_REFRESH_DETACHED": false])
        view.load()
        XCTAssertTrue(network.prebidLoads.isEmpty)
        let host = Host()
        host.add(view)
        view.removeFromSuperview()
        host.add(view)
        drainMain()
        XCTAssertEqual(network.prebidLoads.count, 1)
    }

    func testWithTheSwitchOffAFarSlotAsksAtOnce() throws {
        let host = Host()
        let (view, _) = try farSlot(["MOBILE_LAZY_FIRST_LOAD": false], in: host)
        view.load()
        XCTAssertEqual(network.prebidLoads.count, 1)
        withExtendedLifetime(host) {}
    }

    // MARK: MOBILE_REFRESH_BUDGET_RESET_MINUTES

    func testASpentGAMCapStartsAgainWhenItsLastRenderIsOld() throws {
        let view = try makeView("both", ["MOBILE_REFRESH_BUDGET_RESET_MINUTES": 30], refreshMax: 1)
        let host = Host()
        host.add(view)
        view.load()
        let banner = try XCTUnwrap(view.gamBanner)
        view.bannerViewDidReceiveAd(banner)
        scheduler.fire()
        view.bannerViewDidReceiveAd(banner)
        XCTAssertEqual(scheduler.pending, [], "the cap is spent")

        now += 1799
        returnToFront()
        XCTAssertEqual(scheduler.pending, [], "not old enough")
        now += 1
        returnToFront()
        XCTAssertEqual(scheduler.pending, [30])
        XCTAssertEqual(view.refreshCount, 0)
    }

    func testASpentPrebidCapStartsAgainOnceARender() throws {
        let view = try makeView("prebidOnly", ["MOBILE_REFRESH_BUDGET_RESET_MINUTES": 30], refreshMax: 1)
        let host = Host()
        host.add(view)
        view.load()
        try render(view)
        try render(view)
        now += 1800
        returnToFront()
        returnToFront()
        XCTAssertEqual(network.prebidLoads.count, 2)

        // Detached: the reset waits for the slot to come back, and asks once.
        try render(view)
        try render(view)
        view.removeFromSuperview()
        now += 1800
        returnToFront()
        XCTAssertEqual(network.prebidLoads.count, 2)
        host.add(view)
        XCTAssertEqual(network.prebidLoads.count, 3)
    }

    func testAnOldRenderChangesNothingWithTheSwitchOff() throws {
        let view = try makeView("prebidOnly", refreshMax: 1)
        let host = Host()
        host.add(view)
        view.load()
        try render(view)
        try render(view)
        now += 1_000_000
        returnToFront()
        XCTAssertEqual(network.prebidLoads.count, 1)
    }

    // MARK: Back on screen

    func testAnUnfilledSlotWithRefreshOffAsksOnceAReattach() throws {
        for pauses in [true, false] {
            let view = try makeView("prebidOnly", ["MOBILE_RETRY_NOFILL_ON_REATTACH": true,
                                                   "MOBILE_PAUSE_REFRESH_DETACHED": pauses])
            let host = Host()
            host.add(view)
            view.load()
            let before = network.prebidLoads.count
            try fail(view, noBids)
            view.removeFromSuperview()
            host.add(view)
            XCTAssertEqual(network.prebidLoads.count, before + 1, "pauses: \(pauses)")
            view.removeFromSuperview()
            host.add(view)
            XCTAssertEqual(network.prebidLoads.count, before + 1, "that request has not failed")
        }
    }

    func testAReattachRestartsASlotTheFailedAuctionCapStopped() throws {
        let view = try makeView("prebidOnly", ["MOBILE_PAUSE_REFRESH_DETACHED": false], refreshMax: 3,
                                maxFailedAuctions: 1)
        let host = Host()
        host.add(view)
        view.load()
        try fail(view, noBids)
        XCTAssertTrue(view.failedAuctions.stopped)
        view.removeFromSuperview()
        host.add(view)
        XCTAssertEqual(network.prebidLoads.count, 2)
        XCTAssertFalse(view.failedAuctions.stopped)
        view.removeFromSuperview()
        host.add(view)
        XCTAssertEqual(network.prebidLoads.count, 2, "it is running again")
    }

    // MARK: MOBILE_RENDER_RETRY

    private func shownRetrySlot() throws -> (SellwildAdView, Host) {
        let view = try makeView("prebidOnly", ["MOBILE_RENDER_RETRY": true, "MOBILE_PAUSE_REFRESH_DETACHED": false])
        let host = Host()
        host.add(view)
        view.load()
        return (view, host)
    }

    func testACreativeThatFailsToRenderGetsOneNewRequest() throws {
        let (view, host) = try shownRetrySlot()
        try fail(view, noBids)
        XCTAssertEqual(scheduler.pending, [], "no bids is not a render failure")
        try fail(view, renderFailure)
        XCTAssertEqual(scheduler.pending, [SellwildAdRules.renderRetryDelaySec])
        scheduler.fire()
        XCTAssertEqual(network.prebidLoads.count, 2)
        try fail(view, renderFailure)
        XCTAssertEqual(scheduler.pending, [], "the retry is not retried")
        withExtendedLifetime(host) {}
    }

    func testTheRetryIsDroppedWhenTheSlotIsPausedOrLeavesTheScreen() throws {
        let (view, host) = try shownRetrySlot()
        try fail(view, renderFailure)
        view.pause()
        XCTAssertEqual(scheduler.pending, [])
        view.resume()
        try fail(view, renderFailure)
        view.removeFromSuperview()
        scheduler.fire()
        XCTAssertEqual(network.prebidLoads.count, 1)
        withExtendedLifetime(host) {}
    }

    // MARK: A reused feed cell

    func testANewRowRestartsAStoppedPrebidSlotAndLeavesARunningOne() throws {
        let view = try makeView("prebidOnly", refreshMax: 1)
        view.beginNewPlacement(gpid: "/1/app#1")
        XCTAssertTrue(network.prebidLoads.isEmpty, "nothing loaded yet")
        view.bannerPosition = SellwildAdRules.posAboveTheFold
        view.load()
        let banner = try XCTUnwrap(view.prebidBanner)
        XCTAssertEqual(banner.adPosition, .aboveTheFold)

        view.bannerPosition = SellwildAdRules.posBelowTheFold
        view.beginNewPlacement(gpid: "/1/app#2")
        XCTAssertEqual(banner.adPosition, .belowTheFold)
        XCTAssertEqual(view.gpidOverride, "/1/app#2")
        XCTAssertEqual(network.prebidLoads.count, 1, "still refreshing: nothing new is asked")

        try render(view)
        try render(view)
        view.beginNewPlacement(gpid: nil)
        XCTAssertEqual(network.prebidLoads.count, 2, "its cap was spent on the old row")
        XCTAssertEqual(view.prebidRefreshCount, 0)
    }

    func testANewRowRestartsASpentGAMSlot() throws {
        let view = try makeView("both", refreshMax: 1)
        view.load()
        let banner = try XCTUnwrap(view.gamBanner)
        view.beginNewPlacement(gpid: "/1/app#1")
        XCTAssertEqual(scheduler.pending, [], "its cap has room")
        view.bannerViewDidReceiveAd(banner)
        scheduler.fire()
        view.bannerViewDidReceiveAd(banner)
        view.beginNewPlacement(gpid: "/1/app#2")
        XCTAssertEqual(scheduler.pending, [30])
    }

    func testANewRowWithRefreshOffOnlyTakesItsGPID() throws {
        let view = try makeView("prebidOnly")
        view.load()
        view.beginNewPlacement(gpid: "/1/app#2")
        XCTAssertEqual(view.gpidOverride, "/1/app#2")
        XCTAssertEqual(network.prebidLoads.count, 1)
    }

    // MARK: The GAM auction's ad unit

    func testTheAuctionsAdUnitIsKeptWhileItsBannerIs() throws {
        let view = try makeView("both")
        autoreleasepool { view.load() }
        XCTAssertNotNil(network.lastAdUnit, "it sends the winning bid's burl")
        view.adStackOverride = .prebidOnly
        autoreleasepool { view.load() }
        XCTAssertNil(network.lastAdUnit)
    }
}
