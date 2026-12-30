import XCTest
import UIKit
@testable import SellwildSDK

/// A local car's counts in the feedView when its cell was made for an earlier
/// feed load. MOBILE_FEED_ADS_BEFORE_LISTINGS keeps the cells of rows a reload
/// did not change, so the table does not ask for them again.
final class SellwildFeedKeptRowsTests: FeedViewTestCase {

    /// The feed file, and this hour's car file for Texas with the car `c1`.
    /// There is no state manifest, so each load in the hour has the same car.
    private func answerOneCar() throws {
        let car = try ListingFactory.make(["id": "c1", "title": "2024 Kia Soul", "remote_url": Factory.remove])
        let carFile = try StubURLProtocol.Response.json(["result": ["rs": [car]]])
        let feedFile = try ListingsResponseFactory.data(listings: listings(6))
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.contains("/states/") { return .init(status: 404) }
            if path.contains("/vehicles-img-data-sm-tx-") { return carFile }
            if path.hasSuffix(".jpg") || path.hasSuffix(".webp") { return .init(status: 200, body: testPNG()) }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: feedFile)
        }
        SellwildGeoStore.current = SellwildGeo(state: "TX")
    }

    private func carConfig(_ overrides: [String: Any] = [:]) throws -> SellwildConfig {
        let lanes: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
        return try feedConfig(lanes.merging(overrides) { $1 }, col1: "LLLLLLL")
    }

    private func tapTheCar(_ feed: SellwildFeedView) throws {
        feed.handleListingTap(try makeListing("c1", ["url": "https://dealer.example/c1"]))
    }

    /// The feedView of the feed's current load, which leaving the screen ends.
    private func endedFeedView(_ feed: SellwildFeedView) -> [String: String] {
        _ = SharedEventsQueue.drain()
        feed.removeFromSuperview()
        let sent = SharedEventsQueue.drain().flatMap { request -> [[String: Any]] in
            (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [[String: Any]] ?? []
        }.filter { $0["event"] as? String == "feedView" }
        XCTAssertEqual(sent.count, 1)
        return sent.first?["attributes"] as? [String: String] ?? [:]
    }

    func testACarCardKeptThroughAReloadCountsInTheNewLoad() throws {
        try answerOneCar()
        let (feed, delegate) = loadedFeed(try carConfig(["MOBILE_FEED_ADS_BEFORE_LISTINGS": true]))
        let row = try XCTUnwrap(SellwildFeedLayout.keys(feed.rows).firstIndex(of: "listing:c1#1"))
        let host = display(feed)
        feed.tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .top, animated: false)
        feed.tableView.layoutIfNeeded()
        let kept = try shown(feed, row)

        feed.load()
        spin { delegate.calls.filter { $0.hasPrefix("ready") }.count == 2 }
        feed.tableView.layoutIfNeeded()
        XCTAssertTrue(try shown(feed, row) === kept, "the row did not change: its cell stays")

        spin(timeout: SellwildViewableTracker.duration + 1) { false }
        try tapTheCar(feed)
        let fields = endedFeedView(feed)
        XCTAssertEqual(fields["pf_cf"]?.hasPrefix("examplecars-tx-"), true, "\(fields)")
        XCTAssertEqual(fields["pf_cs"], "1")
        XCTAssertEqual(fields["pf_ck"], "1")
        XCTAssertEqual(fields["pf_co"], "1")
        withExtendedLifetime(host) {}
    }

    /// UIKit can make a cell before the reload and first show it after.
    func testACellMadeEarlierCountsWhenItIsShown() throws {
        try answerOneCar()
        // Not on screen: the table has asked for no cell of this load.
        let (feed, _) = loadedFeed(try carConfig())
        for row in 0...feed.rows.count {
            feed.tableView(feed.tableView, willDisplay: UITableViewCell(), forRowAt: IndexPath(row: row, section: 0))
        }
        try tapTheCar(feed)
        let host = Host()
        host.add(feed)
        XCTAssertEqual(endedFeedView(feed)["pf_ck"], "1")
        withExtendedLifetime(host) {}
    }
}
