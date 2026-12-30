import XCTest
import UIKit
@testable import SellwildSDK

/// What the ad view sends: the once-only surface events, ad results, clicks,
/// and the detailed events of MOBILE_EVENTS_DETAIL.
final class SellwildAdViewEventsTests: ViewTestCase {

    override func tearDown() {
        SellwildSeenWatch.isAppActive = SellwildSeenWatch.appIsActive
        super.tearDown()
    }

    private func makeView(_ overrides: [String: Any] = [:]) throws -> SellwildAdView {
        var config = try AppConfigFactory.config(["AD_STACK": "prebidOnly"].merging(overrides) { $1 },
                                                 partnerCode: "minimal")
        config.gamTag = "/1/app/mrec"
        network.ready = true
        return SellwildAdView(config: config, adSize: .mrec300x250, zoneId: "43")
    }

    private func events(_ name: String) -> [[String: Any]] {
        recorder.events().filter { $0["event"] as? String == name }
    }

    private func attributes(_ event: [String: Any]?) -> [String: String] {
        event?["attributes"] as? [String: String] ?? [:]
    }

    func testARenderCarriesTheBidderPriceAndSize() throws {
        let view = try makeView()
        view.load()
        view.emitAdRender(bidder: "bidder", cpm: 1.5, size: CGSize(width: 300, height: 250))
        view.emitAdRender(bidder: "bidder", cpm: 0, size: .zero)
        view.emitAdRender(cpm: .infinity)

        let renders = events("adRenderSucceeded")
        XCTAssertEqual(renders.map { $0["action"] as? String }, ["bidder", "bidder", nil])
        XCTAssertEqual(renders.map { $0["amount"] as? Double }, [1.5, nil, nil])
        XCTAssertEqual(renders.map { attributes($0)["size"] }, ["300x250", nil, nil])
        XCTAssertNil(attributes(renders.first)["ms"], "no detail unless MOBILE_EVENTS_DETAIL is on")
        XCTAssertTrue(events("adRequest").isEmpty)
    }

    func testAnAdClickNamesItsTargetAndZone() throws {
        let view = try makeView()
        view.load()
        view.bannerViewWillPresentModal(try XCTUnwrap(view.prebidBanner))
        let click = events("click").first
        XCTAssertEqual(click?["label"] as? String, "43")
        XCTAssertEqual(attributes(click)["target"], "ad")
    }

    func testDetailNamesTheSlotTheReasonAndTheTime() throws {
        let view = try makeView(["MOBILE_EVENTS_DETAIL": true])
        view.feedRow = 4
        view.load()
        now += 0.25
        view.emitAdRender()
        view.emitAdRender()
        view.requestPrebidAd(.refresh)
        now += 1
        view.emitAdError("No bids")

        let requests = events("adRequest")
        XCTAssertEqual(requests.map { $0["action"] as? String }, ["load", "refresh"])
        let request = attributes(requests.first)
        XCTAssertEqual(request["stack"], "prebidOnly")
        XCTAssertEqual(request["slot"], view.slotId)
        XCTAssertEqual(request["row"], "4")
        XCTAssertEqual(request["surface"], "ad")
        XCTAssertEqual(request["view_id"], view.firstAdViewedGuard.viewId)
        XCTAssertEqual(events("adRenderSucceeded").map { attributes($0)["ms"] }, ["250", nil],
                       "Prebid started the second one itself")
        XCTAssertEqual(events("adError").map { attributes($0)["ms"] }, ["1000"])
    }

    func testAPlainGAMRequestStartsTheSurfaceToo() throws {
        let view = try makeView(["AD_STACK": "gamOnly", "MOBILE_EVENTS_DETAIL": true])
        view.load()
        view.refreshCount = 1
        view.load()
        XCTAssertEqual(recorder.names(), ["view", "firstAdViewed", "adRequest", "adRequest"])
        XCTAssertEqual(events("adRequest").map { $0["action"] as? String }, ["load", "refresh"])
    }

    func testAHouseAdIsCountedOnceInDetail() throws {
        let view = try makeView(["MOBILE_EVENTS_DETAIL": true])
        view.houseFallbackListing = try makeListing("9", ["url": "https://example.com/9"])
        view.load()
        view.recordHouseImpressionIfShowing()
        view.recordHouseImpressionIfShowing()
        let houses = events("houseAdImpression")
        XCTAssertEqual(houses.map { $0["action"] as? String }, ["listing"])
        XCTAssertEqual(attributes(houses.first)["listingId"], "9")
        XCTAssertEqual(attributes(houses.first)["size"], "300x250")
    }

    func testAHouseListingTapSendsOneListingClick() throws {
        let view = try makeView()
        view.houseFallbackListing = try makeListing("9", ["url": "https://example.com/9", "dataSourceId": "31"])
        view.load()
        view.houseView?.onTap?()
        let clicks = events("click")
        XCTAssertEqual(clicks.map { $0["label"] as? String }, ["9"])
        XCTAssertEqual(attributes(clicks.first)["target"], "listing")
        XCTAssertEqual(attributes(clicks.first)["dataSourceId"], "31")
        XCTAssertEqual(opened.count, 1)
    }

    func testASlotOnScreenForASecondIsSeen() throws {
        SellwildSeenWatch.isAppActive = { true }
        let view = try makeView(["MOBILE_EVENTS_DETAIL": true])
        let host = Host()
        host.add(view)
        view.load()
        view.emitAdRender(bidder: "bidder")
        spin { self.recorder.names().contains("adSeen") && self.recorder.names().contains("viewSeen") }
        XCTAssertEqual(events("viewSeen").count, 1)
        XCTAssertEqual(events("adSeen").map { $0["action"] as? String }, ["bidder"])
        XCTAssertEqual(events("adSeen").map { $0["label"] as? String }, ["43"])
        withExtendedLifetime(host) {}
    }

    func testAnInactiveAppSeesNothingAndAWatchEndsWithItsView() {
        SellwildSeenWatch.isAppActive = { false }
        let host = Host()
        let watch = SellwildSeenWatch()
        var seen = 0
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        host.add(view)
        watch.start(view) { seen += 1 }
        spin(timeout: 1.3) { seen > 0 }
        XCTAssertEqual(seen, 0)

        SellwildSeenWatch.isAppActive = { true }
        view.removeFromSuperview()
        spin(timeout: 1.3) { seen > 0 }
        XCTAssertEqual(seen, 0, "in no window")
    }
}
