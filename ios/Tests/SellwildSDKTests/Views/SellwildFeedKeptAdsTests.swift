import XCTest
import UIKit
@testable import SellwildSDK

/// An ad row that exists is kept, never torn down or asked for again, when
/// listings or local files join it (spec/FEED-PARITY.md section 8.3), and an ad
/// slot that stayed blank gets a card once there is a listing to show.
final class SellwildFeedKeptAdsTests: FeedStepsTestCase {

    private let zones = ["43", "44", "45"]

    /// A feed whose three ad rows, each of its own zone, are drawn alone.
    private func adsAlone(_ overrides: [String: Any] = [:]) throws -> (SellwildFeedView, FeedDelegateRecorder) {
        var config = try feedConfig(overrides, col1: "LLGLLGLLG")
        config.mobileZids = zones
        let (feed, delegate) = loadingFeed(config)
        if overrides["SLICES"] == nil {
            try answerFeed(nil)
        } else {
            clock.advance(to: SellwildFeedRun.adsAloneAfter)
        }
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(feed.rowKeys, ["header", "ad:0:G:43", "ad:1:G:44", "ad:2:G:45"])
        XCTAssertEqual(adViews.map(\.zoneId), zones)
        return (feed, delegate)
    }

    /// Scrolls down the whole feed, half a screen at a time.
    private func scrollThrough(_ feed: SellwildFeedView) {
        var y: CGFloat = 0
        while y < feed.tableView.contentSize.height - feed.tableView.bounds.height {
            y += 300
            feed.tableView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            feed.tableView.layoutIfNeeded()
        }
    }

    private func leave(_ feed: SellwildFeedView) {
        feed.removeFromSuperview()
        XCTAssertNil(feed.window)
    }

    private func comeBack(_ feed: SellwildFeedView) {
        host.add(feed)
        feed.tableView.layoutIfNeeded()
    }

    private func noFill(_ ad: SellwildAdView) {
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
    }

    /// The ad row that holds `ad`.
    private func row(of ad: SellwildAdView) throws -> SellwildFeedAdRowCell {
        try XCTUnwrap(sequence(first: ad as UIView, next: \.superview).lazy
            .compactMap { $0 as? SellwildFeedAdRowCell }.first)
    }

    // MARK: Listings that join

    func testAdsPushedOffScreenByTheListingsAreNotAskedForAgain() throws {
        let (feed, _) = try adsAlone()
        let ads = adViews
        let cells = try ads.map(row(of:))
        try answerFeed(listings(6))
        scrollThrough(feed)
        XCTAssertEqual(feed.rowKeys.last, "ad:2:G:45")
        XCTAssertEqual(adViews.map(\.zoneId), zones, "each zone is asked for once")
        XCTAssertTrue(try shown(feed, 9) === cells[2], "and is in its own row's cell")
        XCTAssertTrue(ads[2].isDescendant(of: cells[2]))
    }

    func testARefreshDuringTheRetryKeepsTheAdsDrawnAlone() throws {
        let (feed, delegate) = try adsAlone()
        let first = try row(of: adViews[0])
        feed.refresh()
        try answerFeed(listings(6))
        spin { delegate.calls.contains("ready 6") }
        feed.tableView.layoutIfNeeded()
        XCTAssertTrue(try shown(feed, 3) === first)
        scrollThrough(feed)
        XCTAssertEqual(adViews.map(\.zoneId), zones)
    }

    func testALoadAfterAFailedOneKeepsItsAds() throws {
        let (feed, delegate) = try adsAlone()
        try answerFeed(nil)
        spin { delegate.calls.contains("fail") }
        let first = try row(of: adViews[0])
        feed.load()
        try answerFeed(listings(6))
        spin { delegate.calls.contains("ready 6") }
        feed.tableView.layoutIfNeeded()
        XCTAssertTrue(try shown(feed, 3) === first)
        scrollThrough(feed)
        XCTAssertEqual(adViews.map(\.zoneId), zones)
    }

    func testListingsThatAnswerOffTheWindowJoinTheAdsWhenTheFeedIsBack() throws {
        let (feed, delegate) = try adsAlone(["SLICES": true])
        let first = try row(of: adViews[0])
        leave(feed)
        try answerSlices(["a", "b", "c", "d", "e", "f"])
        XCTAssertEqual(delegate.calls, ["load", "ready 6"], "the host hears of them at once")
        comeBack(feed)
        XCTAssertEqual(listingIds(feed), ["a", "b", "c", "d", "e", "f"], "no listing had been seen")
        XCTAssertTrue(try shown(feed, 3) === first)
        scrollThrough(feed)
        XCTAssertEqual(adViews.map(\.zoneId), zones)
    }

    func testAdsSeenAloneDoNotHoldBackTheListingsBetweenThem() throws {
        SellwildGeoStore.current = SellwildGeo(state: "TX")
        let (feed, _) = try adsAlone(["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]])
        try answerFeed(listings(6))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(listingIds(feed), ["1", "2", "3", "4", "5", "6"])
        let seen = onScreen(feed)
        XCTAssertLessThan(seen.count, 7)
        try answerCars(["c1", "c2"])
        XCTAssertEqual(Array(feed.rowKeys.prefix(seen.count)), seen)
        XCTAssertTrue(feed.rowKeys.contains("listing:c1#1") || feed.rowKeys.contains("listing:c2#1"),
                      "above the ads seen alone, below the cards seen since: \(feed.rowKeys)")
        scrollThrough(feed)
        XCTAssertEqual(adViews.map(\.zoneId), zones)
    }

    // MARK: Local files that answer off the window

    func testLocalFilesThatAnswerOffTheWindowMixInWhenTheFeedIsBack() throws {
        var config = try carConfig(col1: "GGLLLLLLLL")
        config.mobileZids = zones
        let (feed, _) = loadingFeed(config)
        try answerFeed(listings(10))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(adViews.map(\.zoneId), ["43", "44"])
        noFill(adViews[0])
        let cells = feed.tableView.visibleCells
        clock.advance(by: SellwildHouseCarsPick.wait)
        let houseCard = try XCTUnwrap(card(in: try row(of: adViews[0])))
        let seen = onScreen(feed)
        leave(feed)
        try answerCars(["c1"])
        XCTAssertFalse(feed.rowKeys.contains("listing:c1#1"), "the table waits")

        comeBack(feed)
        XCTAssertTrue(feed.rowKeys.contains("listing:c1#1"), "\(feed.rowKeys)")
        XCTAssertEqual(onScreen(feed).prefix(3), seen.prefix(3))
        XCTAssertTrue(zip(feed.tableView.visibleCells, cells).prefix(3).allSatisfy { $0 === $1 }, "no reload")
        XCTAssertEqual(adViews.map(\.zoneId), ["43", "44"])
        XCTAssertFalse(houseCard.isHidden)
    }

    func testCardsAndCarsThatBothAnswerOffTheWindowJoinTheAdsTogether() throws {
        SellwildGeoStore.current = SellwildGeo(state: "TX")
        let (feed, delegate) = try adsAlone(["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]])
        leave(feed)
        try answerFeed(listings(6))
        try answerCars(["c1"])
        XCTAssertEqual(delegate.calls, ["load", "ready 6"])
        XCTAssertEqual(listingIds(feed), [], "the table waits")
        comeBack(feed)
        XCTAssertEqual(listingIds(feed), ["1", "c1", "2", "3", "4", "5"], "none had been seen")
        scrollThrough(feed)
        XCTAssertEqual(adViews.map(\.zoneId), zones)
    }

    func testANewLoadDropsTheChangeThatWaited() throws {
        let (feed, delegate) = loadingFeed(try carConfig(col1: "LLLLLLLLLL"))
        try answerFeed(listings(10))
        feed.tableView.layoutIfNeeded()
        leave(feed)
        try answerCars(["c1"])
        feed.apiClient.clearCache()
        feed.load()
        try answerFeed(listings(2))
        spin { delegate.calls.contains("ready 2") }
        comeBack(feed)
        XCTAssertEqual(listingIds(feed), ["1", "2"])
    }

    func testLocalFilesThatAnswerAfterTheFeedIsGoneDoNothing() throws {
        weak var gone: SellwildFeedView?
        var heard: FeedDelegateRecorder?
        try autoreleasepool {
            let (feed, delegate) = loadingFeed(try carConfig(col1: "LLL"))
            try answerFeed(listings(3))
            (gone, heard) = (feed, delegate)
            leave(feed)
        }
        spin { gone == nil }
        XCTAssertNil(gone)
        XCTAssertEqual(files.urls, [], "called off")
        clock.advance(to: 60)
        XCTAssertEqual(heard?.calls, ["load", "ready 3"])
        capture.none()
    }

    // MARK: Blank ad slots

    func testAnAdThatDidNotFillAloneShowsAListingOnceTheyJoin() throws {
        let (feed, delegate) = try adsAlone()
        noFill(adViews[0])
        noFill(adViews[2])
        let first = try XCTUnwrap(card(in: try row(of: adViews[0])))
        XCTAssertTrue(first.isHidden, "nothing to show yet")
        XCTAssertEqual(delegate.calls, [])

        try answerFeed(listings(8))
        feed.tableView.layoutIfNeeded()
        XCTAssertFalse(first.isHidden)
        XCTAssertTrue(adViews[0].isHidden)
        let cell = try row(of: adViews[0])
        XCTAssertEqual(cell.bounds.height, first.bounds.height + 16, accuracy: 1, "the row fits the card")
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 1)
        XCTAssertFalse(delegate.calls.contains("house 44"), "that ad has not answered")

        // The third ad was pushed off screen: its card is there on arrival.
        scrollThrough(feed)
        let last = try XCTUnwrap(card(in: try row(of: adViews[2])))
        XCTAssertFalse(last.isHidden)
        XCTAssertEqual(try row(of: adViews[2]).bounds.height, last.bounds.height + 16, accuracy: 1)
        XCTAssertEqual(delegate.calls.filter { $0 == "house 45" }.count, 1)
        XCTAssertEqual(adViews.count, 3)
    }

    func testAnAdThatFillsAfterAllGetsNoCard() throws {
        let (feed, delegate) = try adsAlone()
        noFill(adViews[0])
        adViews[0].delegate?.sellwildAdViewDidLoad?(adViews[0])
        try answerFeed(listings(6))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(card(in: try row(of: adViews[0]))?.isHidden, true)
        XCTAssertFalse(delegate.calls.contains("house 43"))
    }

    func testABlankSlotOfAnEmptyFeedShowsAnExtraCar() throws {
        let (feed, delegate) = loadingFeed(try carConfig(col1: "LG"))
        try answerFeed([])
        spin { !delegate.calls.isEmpty }
        XCTAssertEqual(delegate.calls, ["load", "ready 0"], "cars cannot fill an empty feed: no wait for them")
        feed.tableView.layoutIfNeeded()
        noFill(adViews[0])
        let houseCard = try XCTUnwrap(card(in: try row(of: adViews[0])))
        XCTAssertTrue(houseCard.isHidden)

        answerFile("/states/tx.json", .json(["v": 1, "lane": "examplecars", "state": "TX",
                                              "slices": ["car-1", "car-2"]]))
        // The reader's place in the two slices is random: either comes first.
        answerFile("/s/car-", try file(["c1"]))
        XCTAssertEqual(listingIds(feed), [])
        answerFile("/s/car-", try file(["c2"]))
        spin { !houseCard.isHidden }
        XCTAssertFalse(houseCard.isHidden)
        XCTAssertEqual(delegate.calls, ["load", "ready 0", "house 43"])
    }
}
