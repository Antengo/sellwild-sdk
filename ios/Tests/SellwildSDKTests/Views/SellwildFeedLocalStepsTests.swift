import XCTest
import UIKit
@testable import SellwildSDK

/// The cards are drawn while the sports and cars are out, and those mix in
/// below what the reader has seen (spec/FEED-PARITY.md section 8.3).
final class SellwildFeedLocalStepsTests: FeedStepsTestCase {

    func testTheFeedIsDrawnWhileTheLocalFilesAreOutAndTheyMixInBelow() throws {
        let (feed, delegate) = loadingFeed(try carConfig(col1: "LGLLLLLLLLLL"))
        try answerFeed(listings(11))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(delegate.calls, ["load", "ready 11"], "the cars have not answered")
        XCTAssertEqual(feed.refreshControl.isRefreshing, false)
        XCTAssertEqual(listingIds(feed), (1...11).map(String.init))
        let seen = onScreen(feed)
        XCTAssertGreaterThan(seen.count, 2)
        let cells = feed.tableView.visibleCells
        let ads = adViews.count
        XCTAssertGreaterThan(ads, 0)

        try answerCars(["c1", "c2"])
        XCTAssertEqual(onScreen(feed), seen, "a row the reader has seen keeps its listing and its place")
        XCTAssertTrue(feed.tableView.visibleCells.elementsEqual(cells, by: ===), "and its cell")
        XCTAssertEqual(adViews.count, ads)
        let cars = feed.rowKeys.indices.filter { feed.rowKeys[$0].hasPrefix("listing:c") }
        XCTAssertEqual(cars.count, 2, "\(feed.rowKeys)")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(cars.first), seen.count)
        XCTAssertEqual(delegate.calls, ["load", "ready 11"], "one load")
    }

    /// The cars' read code alone does not use up the load's one feedView: it
    /// waits for the reader, and goes with the load when they never come.
    func testAReaderWhoLeavesBeforeSeeingAnythingKeepsTheFeedView() throws {
        let (feed, _) = loadingFeed(try carConfig(col1: "LLLL"))
        try answerFeed(listings(4))
        try answerCars(["c1"])
        func feedViews() -> [[String: String]] {
            events().filter { $0["event"] as? String == "feedView" }
                .compactMap { $0["attributes"] as? [String: String] }
        }
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(feedViews().count, 0)

        feed.apiClient.clearCache()
        feed.load()
        try answerFeed(listings(1))
        XCTAssertEqual(feedViews().map { $0["pf_cr"] }, ["ok"], "the end of the load says it")
    }

    func testRowsScrolledPastStayTooAndALocalCardCountsInTheOneFeedView() throws {
        let (feed, _) = loadingFeed(try carConfig(col1: String(repeating: "L", count: 20)))
        try answerFeed(listings(20))
        feed.tableView.layoutIfNeeded()
        feed.tableView.scrollToRow(at: IndexPath(row: 8, section: 0), at: .top, animated: false)
        let last = try XCTUnwrap(feed.tableView.indexPathsForVisibleRows?.last?.row)
        feed.tableView.layoutIfNeeded()
        feed.tableView.setContentOffset(.zero, animated: false)
        feed.tableView.layoutIfNeeded()
        let before = feed.rowKeys

        try answerCars(["c1"])
        XCTAssertEqual(Array(feed.rowKeys[0...last]), Array(before[0...last]))
        let car = try XCTUnwrap(feed.rowKeys.firstIndex(of: "listing:c1#1"))
        XCTAssertGreaterThan(car, last)

        feed.tableView.scrollToRow(at: IndexPath(row: car, section: 0), at: .top, animated: false)
        feed.tableView.layoutIfNeeded()
        spin(timeout: SellwildViewableTracker.duration + 1) { false }
        feed.removeFromSuperview()
        let views = events().filter { $0["event"] as? String == "feedView" }
        XCTAssertEqual(views.count, 1)
        let fields = views.first?["attributes"] as? [String: String]
        XCTAssertEqual(fields?["pf_cf"], "car-1")
        XCTAssertEqual(fields?["pf_cs"], "1")
        XCTAssertEqual(fields?["pf_cr"], "ok")
        XCTAssertEqual(fields?["pf_fx"], "base")
    }

    func testACarThatComesTooLateIsLeftOut() throws {
        let (feed, _) = loadingFeed(try carConfig(col1: String(repeating: "L", count: 20)))
        try answerFeed(listings(18))
        feed.tableView.layoutIfNeeded()
        let rows = feed.rowKeys
        clock.advance(to: 2)
        drainMain()
        XCTAssertEqual(files.urls, [])
        XCTAssertEqual(feed.rowKeys, rows)
        XCTAssertEqual(feed.exposure?.fields["pf_cr"], "mto")
    }

    /// A slot with no listing among the rows the reader has seen stays empty.
    func testACarDoesNotLandBetweenTheAdsTheReaderHasSeen() throws {
        var config = try carConfig(col1: "LGLGLGLL")
        config.mobileZids = ["43", "44", "45"]
        let (feed, _) = loadingFeed(config)
        try answerFeed(listings(2))
        feed.tableView.layoutIfNeeded()
        let before = feed.rowKeys
        XCTAssertEqual(before.suffix(3), ["listing:2#1", "ad:1:G:44", "ad:2:G:45"], "nothing between the last two")
        feed.tableView.scrollToRow(at: IndexPath(row: before.count - 1, section: 0), at: .bottom, animated: false)
        feed.tableView.layoutIfNeeded()

        try answerCars(["c1", "c2"])
        XCTAssertEqual(feed.rowKeys, before + ["listing:c1#1"], "below the last ad, not above it")
        XCTAssertEqual(adViews.count, 3)
    }

    // MARK: Slices

    func testTheSlicesAreDrawnAndTheFeedFileIsNotAskedFor() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(["SLICES": true], col1: "LGLLLGLLL"))
        XCTAssertEqual(delegate.calls, [])
        try answerSlices(["6", "1", "a"])
        XCTAssertEqual(listingIds(feed), ["6", "1", "a"])
        XCTAssertEqual(delegate.calls, ["load", "ready 3"])
        clock.advance(to: 60)
        XCTAssertEqual(feedAsks, 0)
        XCTAssertEqual(feed.exposure?.origin(of: "a"), .slice("s-a1"))

        // A tap names the slices, in its event and its link.
        _ = events()
        feed.handleListingTap(try makeListing("1"))
        XCTAssertEqual(feedArms("click", in: events(), "swr"), ["s-a1"])
        let link = presented.last.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        XCTAssertEqual(link?.queryItems?.first { $0.name == "sw" }?.value,
                       SellwildFeedTag(swx: "slices", swr: "s-a1", swv: "r1", swc: "minimal").clickTag)
    }

    /// The feed file may not be asked for at all: the manifest's reply names
    /// the reader's state (spec section 3.3).
    func testTheManifestsReplyBringsTheReadersCars() throws {
        let config = try carConfig(["SLICES": true], col1: "LLLL")
        SellwildGeoStore.current = nil
        let (feed, _) = loadingFeed(config)
        spin { !self.files.urls.isEmpty }
        XCTAssertEqual(files.urls.count, 1)
        XCTAssertTrue(files.answer("/slices/pubs/", .json(["slices": ["s-a1"]]), headers: [
            "CloudFront-Viewer-Country": "US", "CloudFront-Viewer-Country-Region": "TX"
        ]))
        try answerCars(["c1"])
        XCTAssertEqual(SellwildGeoStore.current?.state, "TX")
        answerFile("/slices/s-a1", try file(["a", "b"]))
        XCTAssertEqual(listingIds(feed), ["a", "c1", "b"])
        XCTAssertEqual(feedAsks, 0)
    }

    func testTheFeedFileStandsInAndSaysWhy() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(["SLICES": true], col1: "LL"))
        answerFile("/slices/pubs/", .http(404))
        try answerFeed(listings(4))
        XCTAssertEqual(delegate.calls, ["load", "ready 4"])
        feed.exposure?.noteViewable("1")
        feed.handleListingTap(try makeListing("1"))
        feed.removeFromSuperview()
        let sent = events()
        XCTAssertEqual(feedArms("click", in: sent, "swr"), ["fallback"])
        XCTAssertEqual(feedArms("click", in: sent, "swv"), ["manifest"])
        XCTAssertEqual(feedArms("feedView", in: sent, "pf_fr"), ["fallback"])
        XCTAssertEqual(feedArms("feedView", in: sent, "pf_fv"), ["manifest"])
        XCTAssertEqual(feedArms("feedView", in: sent, "pf_fk"), ["1"])
    }

    func testASliceLoadOvertakenByANewOneIsDropped() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(["SLICES": true], col1: "LL"))
        answerFile("/slices/pubs/", .json(["slices": ["s-old"]]))
        spin { self.files.urls.contains { $0.contains("s-old") } }
        feed.load()
        spin { self.files.urls.contains { $0.contains("/pubs/") } }
        XCTAssertEqual(files.urls.count, 1, "the older slice is called off: \(files.urls)")
        try answerSlices(["a"])
        XCTAssertEqual(listingIds(feed), ["a"])
        XCTAssertEqual(delegate.calls, ["load", "ready 1"])
    }

    private func feedArms(_ name: String, in events: [[String: Any]], _ field: String) -> [String?] {
        events.filter { $0["event"] as? String == name }.map { ($0["attributes"] as? [String: String])?[field] }
    }

    // MARK: What stays

    func testAHouseCardOnScreenStaysWhenTheLocalFilesAnswer() throws {
        let (feed, delegate) = loadingFeed(try carConfig(col1: "GLLLLLLLL"))
        try answerFeed(listings(12))
        feed.tableView.layoutIfNeeded()
        let ad = try XCTUnwrap(adViews.first)
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        let houseCard = try XCTUnwrap(card(in: try XCTUnwrap(adCells(feed).first)))
        clock.advance(by: SellwildHouseCarsPick.wait)
        XCTAssertFalse(houseCard.isHidden)
        try answerCars(["c1"])
        XCTAssertTrue(feed.rowKeys.contains("listing:c1#1"))
        XCTAssertFalse(houseCard.isHidden)
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 1, "not shown, or counted, again")
    }

    func testAFeedTheHostScrollsKeepsOnlyWhatWasInTheWindow() throws {
        let feed = SellwildFeedView(config: try carConfig(col1: String(repeating: "L", count: 12)))
        feed.scrollEnabled = false
        host.add(feed)
        // Every row fits in the table; the window shows the top of it.
        feed.frame = CGRect(x: 0, y: 0, width: 400, height: 8000)
        loading = feed
        feed.load()
        try answerFeed(listings(12))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(feed.tableView.visibleCells.count, 13)
        try answerCars(["c1"])
        let car = try XCTUnwrap(feed.rowKeys.firstIndex(of: "listing:c1#1"), "\(feed.rowKeys)")
        XCTAssertLessThan(car, 8)
        let above = feed.tableView.rectForRow(at: IndexPath(row: car - 1, section: 0))
        XCTAssertGreaterThan(above.maxY, 0)
        XCTAssertGreaterThanOrEqual(feed.tableView.rectForRow(at: IndexPath(row: car, section: 0)).minY,
                                    host.window.bounds.height)
    }
}
