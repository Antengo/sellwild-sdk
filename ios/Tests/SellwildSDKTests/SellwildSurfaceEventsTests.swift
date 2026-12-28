import XCTest
@testable import SellwildSDK

final class SellwildSurfaceEventsTests: XCTestCase {

    func testViewGoesOncePerSurface() {
        let guardian = SellwildFirstAdViewedGuard()
        let view = guardian.viewEvent(.feed)
        XCTAssertEqual(view?.event, "view")
        XCTAssertEqual(view?.attributes?["surface"], "feed")
        XCTAssertNil(guardian.viewEvent(.feed), "a reload is not a new view")
        XCTAssertNil(guardian.viewEvent(.ad), "an ad row in a feed sends no view of its own")
    }

    func testFirstAdViewedGoesOnceAndMatchesItsView() {
        let guardian = SellwildFirstAdViewedGuard()
        let view = guardian.viewEvent(.feed)
        let first = guardian.auctionStartEvent()
        XCTAssertEqual(first?.event, "firstAdViewed")
        XCTAssertEqual(first?.attributes, view?.attributes)
        XCTAssertNil(guardian.auctionStartEvent(), "later rows and refreshes send nothing")
    }

    func testEachSurfaceHasItsOwnId() {
        let a = SellwildFirstAdViewedGuard().viewEvent(.ad)?.attributes?["view_id"]
        let b = SellwildFirstAdViewedGuard().viewEvent(.ad)?.attributes?["view_id"]
        XCTAssertNotNil(a)
        XCTAssertNotEqual(a, b)
    }

    func testHouseAdImpression() {
        let size = CGSize(width: 300, height: 250)
        let listing = SellwildSurfaceEvents.houseAdImpression(zoneId: "zone", size: size, listingId: "42")
        XCTAssertEqual(listing.event, "houseAdImpression")
        XCTAssertEqual(listing.action, "listing")
        XCTAssertEqual(listing.label, "zone")
        XCTAssertEqual(listing.attributes, ["size": "300x250", "listingId": "42"])

        let image = SellwildSurfaceEvents.houseAdImpression(zoneId: "zone", size: size, listingId: nil)
        XCTAssertEqual(image.action, "image")
        XCTAssertEqual(image.attributes, ["size": "300x250"])
    }

    func testClicksSayWhatWasClicked() throws {
        let json = #"{"id": "42", "status": "1", "title": "Bike", "dataSourceId": "31"}"#
        let listing = try JSONDecoder().decode(SellwildListing.self, from: Data(json.utf8))
        let tap = SellwildSurfaceEvents.listingClick(listing)
        XCTAssertEqual(tap?.event, "click")
        XCTAssertEqual(tap?.label, "42")
        XCTAssertEqual(tap?.attributes, ["target": "listing", "dataSourceId": "31"])

        let ad = SellwildSurfaceEvents.adClick(zoneId: "zone", bidder: "bidder")
        XCTAssertEqual(ad.event, "click")
        XCTAssertEqual(ad.action, "bidder")
        XCTAssertEqual(ad.label, "zone")
        XCTAssertEqual(ad.attributes, ["target": "ad"])
    }
}

/// The views name their surface at the first load.
@MainActor
final class SellwildSurfaceEventsViewTests: XCTestCase {

    private func config() -> SellwildConfig {
        // Nothing leaves the test: no listings host, no events.
        var config = SellwildConfig(partnerCode: "test-partner", listingsUrl: "http://127.0.0.1:9/none")
        config.remoteJSON = Data(#"{"EVENTS_ENABLED": false}"#.utf8)
        return config
    }

    func testStandaloneAdSendsViewOnFirstLoadOnly() {
        let ad = SellwildAdView(config: config(), adSize: .banner320x50, zoneId: nil)
        XCTAssertNil(ad.firstAdViewedGuard.surface, "building the view is not a load")
        ad.load()
        XCTAssertEqual(ad.firstAdViewedGuard.surface, .ad)
        // .prebidOnly without a zone asks for nothing, so no auction started.
        XCTAssertNotNil(ad.firstAdViewedGuard.auctionStartEvent())
    }

    func testFeedNamesTheSurfaceBeforeItsAds() {
        let feed = SellwildFeedView(config: config())
        XCTAssertNil(feed.firstAdViewedGuard.surface)
        feed.load()
        XCTAssertEqual(feed.firstAdViewedGuard.surface, .feed)
    }
}
