import XCTest
import UIKit
@testable import SellwildSDK

/// The listing an empty ad slot shows (spec/FEED-PARITY.md section 3.8): one
/// pick a load, unlike the cards on the page, and never an empty slot while
/// the feed has a listing.
final class SellwildFeedHouseCardsTests: FeedStepsTestCase {

    private func noFill(_ ad: SellwildAdView) {
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        drainMain()
    }

    private func houseCard(_ feed: SellwildFeedView, _ n: Int = 0) throws -> SellwildListingCardView {
        try XCTUnwrap(card(in: adCells(feed)[n]))
    }

    /// The house card's listing, or nil while the slot shows its ad.
    private func shownId(_ feed: SellwildFeedView, _ n: Int = 0) -> String? {
        adCells(feed)[n].shownHouseCard(in: feed)?.0.id
    }

    private func cars(_ cars: [(id: String, title: String)]) throws -> SellwildFetchOutcome {
        .json(["result": ["rs": try cars.map {
            try ListingFactory.make(["id": $0.id, "title": $0.title, "remote_url": Factory.remove])
        }]])
    }

    /// Answers the lane's manifest with one slice (its extras) more than the
    /// first, and the files: the reader's place in the two is random, so both
    /// hold the same.
    private func answerLane(_ extra: SellwildFetchOutcome) {
        answerFile("/states/tx.json", .json(["v": 1, "lane": "examplecars", "state": "TX",
                                              "slices": ["car-1", "car-2"]]))
        answerFile("/s/car-", extra)
        answerFile("/s/car-", extra)
    }

    /// A feed on screen, `listings` drawn, its cars out.
    private func feedWithCars(_ col1: String, _ count: Int) throws -> (SellwildFeedView, FeedDelegateRecorder) {
        let (feed, delegate) = loadingFeed(try carConfig(col1: col1))
        try answerFeed(listings(count))
        feed.tableView.layoutIfNeeded()
        return (feed, delegate)
    }

    func testTheSlotWaits1500MsForAnExtraCarThenTakesTheFeedsOwn() throws {
        let (feed, delegate) = try feedWithCars("GLL", 4)
        noFill(adViews[0])
        clock.advance(to: 1.499)
        XCTAssertNil(shownId(feed))
        clock.advance(to: 1.5)
        let id = try XCTUnwrap(shownId(feed))
        XCTAssertTrue(["3", "4"].contains(id), "a listing no card shows: \(id)")
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 1)
    }

    func testExtrasThatFailLeaveTheSlotToTheFeed() throws {
        let (feed, _) = try feedWithCars("GLL", 4)
        answerFile("/states/tx.json", .json(["v": 1, "lane": "examplecars", "state": "TX", "slices": ["car-1"]]))
        noFill(adViews[0])
        XCTAssertEqual(clock.now, 0)
        XCTAssertNotNil(shownId(feed), "no extra slice: no wait")

        SellwildGeoStore.current = nil
        let (second, _) = try feedWithCars("GLL", 4)
        answerFile("/states/tx.json", .http(500))
        for _ in 0..<6 { while files.answer("vehicles-img-data-sm-tx-", .http(404)) {}; drainMain() }
        noFill(try XCTUnwrap(adViews.last))
        for _ in 0..<6 { while files.answer("vehicles-img-data-sm-tx-", .http(404)) {}; drainMain() }
        XCTAssertNotNil(shownId(second), "\(files.urls)")
    }

    /// Two slots: the second car's kind is on the page once the first shows it.
    func testAnotherSlotsCardCountsAsOnThePage() throws {
        let (feed, _) = try feedWithCars("GLGLL", 6)
        noFill(adViews[0])
        noFill(adViews[1])
        answerLane(try cars([("c1", "2024 Kia Soul"), ("c1b", "2023 Kia Soul"), ("c2", "2024 Honda Civic")]))
        XCTAssertEqual(shownId(feed, 0), "c1")
        XCTAssertEqual(shownId(feed, 1), "c2", "another kind, though the other Kia comes first")
        XCTAssertNotEqual(feed.houseCards.count, 0)
    }

    func testDrawingTheRowAgainShowsTheSameCarAndCountsNothing() throws {
        let (feed, delegate) = try feedWithCars("GLL", 4)
        noFill(adViews[0])
        answerLane(try cars([("c1", "2024 Kia Soul"), ("c2", "2024 Honda Civic")]))
        let id = try XCTUnwrap(shownId(feed))
        let calls = delegate.calls
        _ = events()
        for _ in 0..<2 {
            feed.tableView.reloadData()
            feed.tableView.layoutIfNeeded()
            XCTAssertEqual(shownId(feed), id)
        }
        XCTAssertEqual(delegate.calls, calls)
        XCTAssertEqual(count("houseAdImpression", in: events()), 0)
        XCTAssertEqual(adViews.count, 1)
    }

    /// The table gives a cell to another row of its zone: the ad goes along,
    /// the GPID and the house card are the row's own.
    func testACellThatMovesToAnotherRowShowsThatRowsOwnCard() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(["GPID_BASE": "/1/app"], col1: "GLGL"))
        try answerFeed(listings(6))
        let cell = SellwildFeedAdRowCell()
        feed.configureAdCell(cell, row: 1)
        let ad = try XCTUnwrap(adViews.last)
        noFill(ad)
        let first = try XCTUnwrap(cell.shownHouseCard(in: feed)?.0.id)
        XCTAssertEqual(ad.gpidOverride, "/1/app#1")
        feed.configureAdCell(cell, row: 3)
        XCTAssertTrue(adViews.last === ad)
        XCTAssertEqual(ad.gpidOverride, "/1/app#2")
        XCTAssertEqual(ad.feedRow, 3)
        let second = try XCTUnwrap(cell.shownHouseCard(in: feed)?.0.id)
        XCTAssertNotEqual(first, second)
        feed.configureAdCell(cell, row: 1)
        XCTAssertEqual(cell.shownHouseCard(in: feed)?.0.id, first)
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 2, "once a row")
    }

    func testASlotThatIsGoneGetsNoCard() throws {
        let (feed, _) = try feedWithCars("GLL", 4)
        var answers: [String?] = []
        feed.resolveHouseListing(slot: "ad:9:G:43") { answers.append($0?.id) }
        clock.advance(by: 1.5)
        XCTAssertEqual(answers, [nil])
    }

    func testARefreshWhileTheExtraCarsLoadStillFillsTheSlot() throws {
        let (feed, delegate) = try feedWithCars("GLL", 4)
        noFill(adViews[0])
        XCTAssertNil(shownId(feed))
        feed.apiClient.clearCache()
        feed.load()
        try answerFeed(listings(5))
        feed.tableView.layoutIfNeeded()
        XCTAssertNil(shownId(feed), "the new load's cars have their time too")
        clock.advance(by: 1.5)
        XCTAssertNotNil(shownId(feed))
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 1, "the older load's card never shows")
        XCTAssertEqual(adViews.count, 1)
    }

    func testANewLoadPicksAgainAndCountsItsOwnCard() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(col1: "GLL"))
        try answerFeed(listings(4))
        feed.tableView.layoutIfNeeded()
        noFill(adViews[0])
        XCTAssertNotNil(shownId(feed))
        feed.apiClient.clearCache()
        feed.load()
        try answerFeed(try (11...14).map { try ListingFactory.make(["id": "\($0)"]) })
        feed.tableView.layoutIfNeeded()
        let id = try XCTUnwrap(shownId(feed))
        XCTAssertTrue(["13", "14"].contains(id), "a listing of the new load: \(id)")
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 2)
    }

    /// Its card counts for its file, though the mix brought the same car from
    /// another one, and is not one of the listings seen.
    func testAnExtraCarCountsForItsFileNotInPfIds() throws {
        let (feed, _) = try feedWithCars("GLL", 4)
        noFill(adViews[0])
        answerLane(try cars([("901", "2024 Kia Soul")]))
        XCTAssertEqual(shownId(feed), "901")
        feed.sampleViewable()
        spin(timeout: SellwildViewableTracker.duration + 0.5) { false }
        feed.sampleViewable()
        let fields = try XCTUnwrap(feed.exposure?.fields)
        XCTAssertEqual(fields["pf_ids"]?.contains("901"), false, "\(fields)")
        XCTAssertEqual(fields["pf_cs"], "1", "\(fields)")
    }
}
