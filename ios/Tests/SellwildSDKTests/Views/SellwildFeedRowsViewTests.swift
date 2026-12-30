import XCTest
import UIKit
@testable import SellwildSDK

/// The feed surface's own events, and its first ad rows shown before the
/// listings (MOBILE_FEED_ADS_BEFORE_LISTINGS).
final class SellwildFeedRowsViewTests: FeedViewTestCase {

    override func tearDown() {
        SellwildSeenWatch.isAppActive = SellwildSeenWatch.appIsActive
        super.tearDown()
    }

    /// The events the feed sent since the last call, by name.
    private func feedEvents(_ name: String) -> [[String: Any]] {
        SharedEventsQueue.drain().flatMap { request -> [[String: Any]] in
            (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [[String: Any]] ?? []
        }.filter { $0["event"] as? String == name }
    }

    private func attributes(_ event: [String: Any]?) -> [String: String] {
        event?["attributes"] as? [String: String] ?? [:]
    }

    // MARK: Events

    func testAFeedSendsOneViewHoweverOftenItLoads() throws {
        try answerListings(listings(2))
        let (feed, delegate) = loadedFeed(try feedConfig())
        feed.load()
        spin { delegate.calls.filter { $0.hasPrefix("ready") }.count == 2 }
        let views = feedEvents("view")
        XCTAssertEqual(views.count, 1)
        XCTAssertEqual(attributes(views.first)["surface"], "feed")
        XCTAssertEqual(attributes(views.first)["view_id"], feed.firstAdViewedGuard.viewId)
    }

    func testAFeedOnScreenIsSeen() throws {
        SellwildSeenWatch.isAppActive = { true }
        try answerListings(listings(2))
        let (feed, _) = loadedFeed(try feedConfig())
        let host = display(feed)
        spin { feed.firstAdViewedGuard.seenSent }
        XCTAssertEqual(feedEvents("viewSeen").count, 1)
        withExtendedLifetime(host) {}
    }

    func testEveryListingTapSendsOneClickAlsoWhenTheHostTakesIt() throws {
        try answerListings(listings(1))
        let (feed, delegate) = loadedFeed(try feedConfig())
        delegate.consumeTaps = true
        feed.handleListingTap(try makeListing("9", ["dataSourceId": "31"]))
        XCTAssertEqual(presented, [])
        let clicks = feedEvents("click")
        XCTAssertEqual(clicks.map { $0["label"] as? String }, ["9"])
        let sent = attributes(clicks.first)
        XCTAssertEqual(sent["target"], "listing")
        XCTAssertEqual(sent["dataSourceId"], "31")
        XCTAssertEqual(sent["widgetType"], "app")
        XCTAssertEqual(sent["code"], "minimal")
    }

    func testAFailedFetchSendsListingsErrorOnce() throws {
        let (feed, delegate) = loadedFeed(try feedConfig())
        feed.load()
        spin { delegate.calls.filter { $0 == "fail" }.count == 2 }
        let errors = feedEvents("listingsError")
        XCTAssertEqual(errors.count, 1)
        XCTAssertNotNil(errors.first?["action"])
    }

    func testDetailCountsTheListingsAndTheHouseCards() throws {
        try answerListings(listings(2))
        let (feed, delegate) = loadedFeed(try feedConfig(["MOBILE_EVENTS_DETAIL": true], col1: "GL"))
        let loaded = feedEvents("listingsLoaded")
        XCTAssertEqual(attributes(loaded.first)["count"], "2")
        XCTAssertNotNil(attributes(loaded.first)["ms"].flatMap(Int.init))

        let host = display(feed)
        let ad = try XCTUnwrap(adViews.first)
        XCTAssertEqual(ad.feedRow, 1)
        XCTAssertNil(ad.bannerPosition, "MOBILE_BANNER_POS is off")
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        XCTAssertTrue(delegate.calls.contains("house 43"))
        let house = feedEvents("houseAdImpression").first
        XCTAssertEqual(house?["action"] as? String, "listing")
        XCTAssertEqual(attributes(house)["row"], "1")
        XCTAssertEqual(attributes(house)["size"], "300x250")
        withExtendedLifetime(host) {}
    }

    // MARK: Ads before listings

    private func adsFirst(_ overrides: [String: Any] = [:]) throws -> SellwildConfig {
        let values: [String: Any] = ["MOBILE_FEED_ADS_BEFORE_LISTINGS": true, "MOBILE_BANNER_POS": true,
                                     "GPID_BASE": "/1/app"]
        return try feedConfig(values.merging(overrides) { $1 }, col1: "LLGLLGLLG")
    }

    /// A feed on screen that has not been asked to load.
    private func waitingFeed(in host: Host) throws -> (SellwildFeedView, FeedDelegateRecorder) {
        let feed = SellwildFeedView(config: try adsFirst())
        let delegate = FeedDelegateRecorder()
        feed.delegate = delegate
        host.add(feed)
        feed.frame = host.controller.view.bounds
        feed.tableView.layoutIfNeeded()
        return (feed, delegate)
    }

    func testTheFirstAdRowsAskBeforeTheListingsAndStayWhenTheyArrive() throws {
        try answerListings(listings(6))
        let host = Host()
        let (feed, delegate) = try waitingFeed(in: host)
        XCTAssertEqual(feed.tableView.numberOfRows(inSection: 0), 7, "header, 4 stand-ins and 2 ads")
        XCTAssertEqual(feedEvents("view").count, 1, "the surface asked for ads")
        let standIn = try XCTUnwrap(try shown(feed, 1) as? SellwildFeedPlaceholderCell)
        XCTAssertEqual(standIn.frame.height, SellwildFeedPlaceholderCell.height, accuracy: 1)
        let ad = try XCTUnwrap(adViews.first)
        XCTAssertEqual(ad.gpidOverride, "/1/app#1", "its GPID in the full feed")
        XCTAssertEqual(ad.bannerPosition, SellwildAdRules.posBelowTheFold)

        feed.load()
        spin { delegate.calls.contains("ready 6") }
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(feed.tableView.numberOfRows(inSection: 0), 10)
        XCTAssertFalse(feed.showsPlaceholders)
        XCTAssertNotNil(ad.window, "the ad on screen keeps its cell")
        XCTAssertEqual(ad.feedRow, 3)
        XCTAssertTrue(feedEvents("view").isEmpty, "load() is not another view")

        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        XCTAssertTrue(delegate.calls.contains("house 43"), "the kept row now has a listing to fall back on")
        withExtendedLifetime(host) {}
    }

    func testAFailedFetchDropsTheStandInsAndMovesTheAdUp() throws {
        let host = Host()
        let (feed, delegate) = try waitingFeed(in: host)
        let ad = try XCTUnwrap(adViews.first)
        feed.load()
        spin { delegate.calls.contains("fail") }
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(feed.tableView.numberOfRows(inSection: 0), 4, "header and 3 ads")
        XCTAssertNotNil(ad.window)
        XCTAssertEqual(ad.feedRow, 1)
        XCTAssertEqual(ad.bannerPosition, SellwildAdRules.posAboveTheFold)
        withExtendedLifetime(host) {}
    }

    func testAStandInOfTheWrongCellTypeIsReportedAndLeftBlank() throws {
        let feed = SellwildFeedView(config: try adsFirst())
        feed.tableView.register(UITableViewCell.self, forCellReuseIdentifier: SellwildFeedPlaceholderCell.reuseId)
        XCTAssertTrue(type(of: cell(feed, 1)) == UITableViewCell.self)
        XCTAssertNotNil(capture.only(.feedCellInvalid, label: .feed))
    }

    func testOnlyAnAdRowBindsAnAdCell() throws {
        let feed = SellwildFeedView(config: try adsFirst())
        let made = adViews.count
        feed.configureAdCell(SellwildFeedAdRowCell(), row: 0)
        XCTAssertEqual(adViews.count, made)
    }
}
