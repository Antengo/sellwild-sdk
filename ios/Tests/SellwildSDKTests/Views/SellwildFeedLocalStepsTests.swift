import XCTest
import UIKit
@testable import SellwildSDK

/// The feed file is drawn while the slices, sports and cars are out, and they
/// mix in below what the reader has seen (spec/FEED-PARITY.md section 8.3).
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

        feed.load()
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

    func testSlicesTakeTheFeedsPlaceBelowWhatWasSeen() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(["SLICES": true], col1: "LGLLLGLLL"))
        try answerFeed(listings(8))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(delegate.calls, ["load", "ready 8"])
        XCTAssertEqual(feed.exposure?.tag.swr, "fallback", "the feed file is what the reader sees so far")
        let seen = onScreen(feed)
        let cells = feed.tableView.visibleCells
        let kept = listingIds(feed).prefix(seen.filter { $0.hasPrefix("listing") }.count)

        answerFile("/slices/pubs/", .json(["rv": "r1", "slices": ["s-a1"]]))
        // Listings the feed file also has, in another order.
        answerFile("/slices/s-a1", try file(["6", "1", "5", "a", "b", "c", "d", "e"]))
        XCTAssertEqual(onScreen(feed), seen)
        XCTAssertTrue(feed.tableView.visibleCells.elementsEqual(cells, by: ===), "no reload, though 5 and 6 swapped")
        let sliced = ["6", "1", "5", "a", "b", "c", "d", "e"].filter { !kept.contains($0) }
        XCTAssertEqual(listingIds(feed), Array((Array(kept) + sliced).prefix(7)))
        XCTAssertNil(feed.exposure?.origin(of: "1"), "the card on screen is the feed file's")
        XCTAssertEqual(feed.exposure?.origin(of: "a"), .slice("s-a1"))

        // Each tap names the feed its own card is from, in its event and link.
        _ = events()
        for id in ["1", "a", "1"] { feed.handleListingTap(try makeListing(id)) }
        let taps = events().filter { $0["event"] as? String == "click" }
        XCTAssertEqual(taps.map { ($0["attributes"] as? [String: String])?["swr"] }, ["fallback", "s-a1", "fallback"])
        let links = presented.map { url in
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "sw" }?.value
        }
        XCTAssertEqual(links, ["fallback", "s-a1", "fallback"].map { arm in
            SellwildFeedTag(swx: "slices", swr: arm, swv: arm == "s-a1" ? "r1" : "", swc: "minimal").clickTag
        })
    }

    func testASliceThatShowsNoCardIsNotCredited() throws {
        // Every row fits on the first screen, so the slice comes too late.
        let (feed, _) = loadingFeed(try feedConfig(["SLICES": true], col1: "LL"))
        try answerFeed(listings(4))
        feed.tableView.layoutIfNeeded()
        answerFile("/slices/pubs/", .json(["slices": ["s-a1"]]))
        answerFile("/slices/s-a1", try file(["a", "b", "c"]))
        XCTAssertEqual(listingIds(feed), ["1", "2"])
        spin(timeout: SellwildViewableTracker.duration + 1) { false }
        feed.handleListingTap(try makeListing("1"))
        feed.removeFromSuperview()
        let sent = events()
        XCTAssertEqual(feedArms("click", in: sent, "swr"), ["fallback"])
        XCTAssertEqual(feedArms("feedView", in: sent, "pf_fr"), ["fallback"])
        XCTAssertEqual(feedArms("feedView", in: sent, "pf_fk"), ["1"])
    }

    private func feedArms(_ name: String, in events: [[String: Any]], _ field: String) -> [String?] {
        events.filter { $0["event"] as? String == name }.map { ($0["attributes"] as? [String: String])?[field] }
    }

    func testAHouseCardFromTheFeedFileIsNotCreditedToASliceThatHasItToo() throws {
        let (feed, _) = loadingFeed(try feedConfig(["SLICES": true], col1: "GLLLLLLLL"))
        try answerFeed(listings(12))
        feed.tableView.layoutIfNeeded()
        let ad = try XCTUnwrap(adViews.first)
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        let id = try XCTUnwrap(feed.houseShown.keys.first)
        answerFile("/slices/pubs/", .json(["slices": ["s-a1"]]))
        answerFile("/slices/s-a1", try file(["a", "b", id]))
        XCTAssertEqual(feed.exposure?.origin(of: "a"), .slice("s-a1"))
        XCTAssertNil(feed.exposure?.origin(of: id))
        XCTAssertEqual(feed.exposure?.tag(of: id).swr, "fallback")
    }

    func testAHouseCardOnScreenStaysWhenTheLocalFilesAnswer() throws {
        let (feed, delegate) = loadingFeed(try carConfig(col1: "GLLLLLLLL"))
        try answerFeed(listings(12))
        feed.tableView.layoutIfNeeded()
        let ad = try XCTUnwrap(adViews.first)
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        let houseCard = try XCTUnwrap(card(in: try XCTUnwrap(adCells(feed).first)))
        XCTAssertFalse(houseCard.isHidden)
        try answerCars(["c1"])
        XCTAssertTrue(feed.rowKeys.contains("listing:c1#1"))
        XCTAssertFalse(houseCard.isHidden)
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 1, "not shown, or counted, again")
    }

    func testAnEmptyFeedSaysItIsReadyOnceItsSliceIsIn() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(["SLICES": true], col1: "LGL"))
        try answerFeed([])
        XCTAssertEqual(feed.rowKeys, ["header", "ad:0:G:43"], "the ads do not wait")
        XCTAssertEqual(delegate.calls, [])
        answerFile("/slices/pubs/", .json(["slices": ["s-a1"]]))
        answerFile("/slices/s-a1", try file(["a", "b"]))
        XCTAssertEqual(delegate.calls, ["load", "ready 2"])
    }

    func testAFeedTheHostScrollsKeepsOnlyWhatWasInTheWindow() throws {
        let feed = SellwildFeedView(config: try carConfig(col1: String(repeating: "L", count: 12)))
        feed.scrollEnabled = false
        host.add(feed)
        // Every row fits in the table; the window shows the top of it.
        feed.frame = CGRect(x: 0, y: 0, width: 400, height: 8000)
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
