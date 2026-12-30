import XCTest
@testable import SellwildSDK

final class SellwildSurfaceEventsTests: XCTestCase {

    func testViewGoesOncePerSurface() {
        let guardian = SellwildFirstAdViewedGuard(surface: .feed)
        XCTAssertNil(guardian.viewEvent(from: .ad), "an ad row can't send the feed's view")
        let view = guardian.viewEvent(from: .feed)
        XCTAssertEqual(view?.event, "view")
        XCTAssertEqual(view?.attributes, ["surface": "feed", "view_id": guardian.viewId])
        XCTAssertNil(guardian.viewEvent(from: .feed), "a reload is not a new view")
    }

    func testFirstAdViewedGoesOnceAndMatchesItsView() {
        let guardian = SellwildFirstAdViewedGuard(surface: .feed)
        let view = guardian.viewEvent(from: .feed)
        let events = guardian.auctionStartEvents()
        XCTAssertEqual(events.map(\.event), ["firstAdViewed"])
        XCTAssertEqual(events.first?.attributes, view?.attributes)
        XCTAssertTrue(guardian.auctionStartEvents().isEmpty, "later rows and refreshes send nothing")
    }

    func testAnAuctionBeforeLoadSendsTheMissingViewFirst() {
        let guardian = SellwildFirstAdViewedGuard(surface: .feed)
        let events = guardian.auctionStartEvents()
        XCTAssertEqual(events.map(\.event), ["view", "firstAdViewed"])
        XCTAssertEqual(events.map { $0.attributes?["surface"] }, ["feed", "feed"])
        XCTAssertNil(guardian.viewEvent(from: .feed), "load() doesn't send it again")
    }

    func testSeenAndListingsErrorGoOnce() {
        let guardian = SellwildFirstAdViewedGuard()
        XCTAssertEqual(guardian.seenEvent()?.event, "viewSeen")
        XCTAssertNil(guardian.seenEvent())
        XCTAssertEqual(guardian.listingsErrorEvent("offline")?.action, "offline")
        XCTAssertNil(guardian.listingsErrorEvent("offline"))
    }

    func testEachSurfaceHasItsOwnId() {
        XCTAssertNotEqual(SellwildFirstAdViewedGuard().viewId, SellwildFirstAdViewedGuard().viewId)
    }

    func testHouseAdImpressionGoesOncePerRowAndListing() {
        let guardian = SellwildFirstAdViewedGuard(surface: .feed)
        let size = CGSize(width: 300, height: 250)
        func house(_ row: Int?, _ listing: String?) -> SellwildEvent? {
            guardian.houseAdImpression(row: row, zoneId: "zone", size: size, listingId: listing)
        }
        let listing = house(3, "42")
        XCTAssertEqual(listing?.event, "houseAdImpression")
        XCTAssertEqual(listing?.action, "listing")
        XCTAssertEqual(listing?.label, "zone")
        XCTAssertEqual(listing?.attributes, [
            "surface": "feed", "view_id": guardian.viewId, "size": "300x250", "row": "3", "listingId": "42"
        ])
        XCTAssertEqual(house(3, nil)?.action, "image")
        XCTAssertNotNil(house(6, nil))
        // The cell scrolls back to rows it already showed.
        XCTAssertNil(house(3, nil))
        XCTAssertNil(house(6, nil))
        XCTAssertNil(house(3, "42"))
    }

    func testDetailIsOffUnlessSet() {
        func percent(_ value: Any?) -> Double {
            SellwildEventDetail.percent(value.map { [SellwildEventDetail.key: $0] })
        }
        XCTAssertEqual(percent(nil), 0)
        for off in [false, 0, "0", "off", "", -5] as [Any] { XCTAssertEqual(percent(off), 0, "\(off)") }
        for all in [true, "true", 100, "100", 250] as [Any] { XCTAssertEqual(percent(all), 100, "\(all)") }
        XCTAssertEqual(percent(1), 1, "1 is one percent, not on")
        XCTAssertEqual(percent("2.5"), 2.5)
    }

    func testDetailSamplesWholeInstalls() {
        // The same numbers as Android, so a percent means the same installs.
        XCTAssertEqual(SellwildEventDetail.bucket("install-a"), 29.78)
        XCTAssertEqual(SellwildEventDetail.bucket("INSTALL-B"), 53.59)
        XCTAssertFalse(SellwildEventDetail.isOn(nil, uid: "install-a"))
        XCTAssertTrue(SellwildEventDetail.isOn([SellwildEventDetail.key: 100], uid: "install-a"))
        let installs = (0..<5000).filter { SellwildEventDetail.bucket("install-\($0)") < 10 }.count
        XCTAssertEqual(Double(installs), 500, accuracy: 100)
    }

    func testSeenMeansHalfOfTheViewOrHalfOfTheScreen() {
        let screen = CGSize(width: 400, height: 800)
        let ad = CGSize(width: 300, height: 250), feed = CGSize(width: 400, height: 5000)
        func seen(_ w: CGFloat, _ h: CGFloat, _ view: CGSize) -> Bool {
            SellwildSeenWatch.isSeen(visible: CGSize(width: w, height: h), view: view, screen: screen)
        }
        XCTAssertTrue(seen(300, 125, ad))
        XCTAssertFalse(seen(300, 124, ad))
        XCTAssertTrue(seen(400, 400, feed))
        XCTAssertFalse(seen(400, 399, feed))
        XCTAssertFalse(seen(0, 0, .zero), "not laid out yet")
    }

    func testClicksSayWhatWasClicked() throws {
        let json = #"{"id": "42", "status": "1", "title": "Bike", "dataSourceId": "31"}"#
        let listing = try JSONDecoder().decode(SellwildListing.self, from: Data(json.utf8))
        let tap = SellwildFeedEvents.click(listing: listing, config: SellwildConfig(partnerCode: "acme"),
                                           tag: .base(rv: nil), rules: .none)
        XCTAssertEqual(tap?.event, "click")
        XCTAssertEqual(tap?.label, "42")
        XCTAssertEqual(tap?.attributes?["target"], "listing")
        XCTAssertEqual(tap?.attributes?["dataSourceId"], "31")

        let ad = SellwildSurfaceEvents.adClick(zoneId: "zone", bidder: "bidder")
        XCTAssertEqual(ad.event, "click")
        XCTAssertEqual(ad.action, "bidder")
        XCTAssertEqual(ad.label, "zone")
        XCTAssertEqual(ad.attributes, ["target": "ad"])
    }
}

/// The views name their surface at the first load.
final class SellwildSurfaceEventsViewTests: FeedViewTestCase {

    private func config() -> SellwildConfig {
        var config = SellwildConfig(partnerCode: "test-partner", listingsUrl: "http://127.0.0.1:9/none")
        config.remoteJSON = Data(#"{"EVENTS_ENABLED": false}"#.utf8)
        return config
    }

    func testStandaloneAdSendsViewOnFirstLoadOnly() {
        let ad = SellwildAdView(config: config(), adSize: .banner320x50, zoneId: nil)
        XCTAssertFalse(ad.firstAdViewedGuard.viewSent, "building the view is not a load")
        ad.load()
        XCTAssertTrue(ad.firstAdViewedGuard.viewSent)
        // .prebidOnly without a zone asks for nothing, so no auction started.
        XCTAssertEqual(ad.firstAdViewedGuard.auctionStartEvents().map(\.event), ["firstAdViewed"])
    }

    func testAdRowNeverSendsTheFeedsView() {
        let ad = SellwildAdView(config: config(), adSize: .banner320x50, zoneId: nil)
        ad.firstAdViewedGuard = SellwildFirstAdViewedGuard(surface: .feed)
        ad.load()
        XCTAssertFalse(ad.firstAdViewedGuard.viewSent)
    }

    func testFeedSendsItsViewOnLoad() {
        let feed = SellwildFeedView(config: config())
        XCTAssertEqual(feed.firstAdViewedGuard.surface, .feed)
        XCTAssertFalse(feed.firstAdViewedGuard.viewSent)
        feed.load()
        XCTAssertTrue(feed.firstAdViewedGuard.viewSent)
    }

    func testVisibleSizeIsClippedByParents() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.isHidden = false
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 100, width: 400, height: 300))
        let ad = UIView(frame: CGRect(x: 50, y: 200, width: 300, height: 250))
        window.addSubview(scroll)
        scroll.addSubview(ad)
        XCTAssertEqual(SellwildSeenWatch.visibleSize(of: ad), CGSize(width: 300, height: 100))
        scroll.contentOffset.y = 200
        XCTAssertEqual(SellwildSeenWatch.visibleSize(of: ad), CGSize(width: 300, height: 250))
        scroll.contentOffset.y = 600
        XCTAssertEqual(SellwildSeenWatch.visibleSize(of: ad), .zero)
        scroll.contentOffset.y = 200
        scroll.isHidden = true
        XCTAssertEqual(SellwildSeenWatch.visibleSize(of: ad), .zero)
    }
}
