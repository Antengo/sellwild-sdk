import XCTest
@testable import SellwildSDK

/// The feed's pure row builder. A listings failure renders the feed from the
/// schedule with zero listings — the ad rows must still be there.
final class SellwildFeedRowsTests: XCTestCase {

    private func describe(_ rows: [SellwildFeedView.Row]) -> [String] {
        rows.map { row in
            switch row {
            case .header: return "header"
            case .listing: return "listing"
            case .placeholder(let n): return "P\(n)"
            case .gamAd(let z): return "G:\(z)"
            case .directAd(let z): return "D:\(z)"
            case .banner(let z): return "B:\(z)"
            }
        }
    }

    func testZeroListingsStillYieldsAdRows() {
        var config = SellwildConfig(partnerCode: "acme")
        config.mobileZids = ["101", "102"]
        config.mobileBannerZid = "201"

        let rows = SellwildFeedView.buildRows(schedule: "LLGLLDLLGB", listings: [], config: config)

        // L tokens are skipped; G/D rotate through the zones; B uses the banner zone.
        XCTAssertEqual(describe(rows), ["header", "G:101", "D:102", "G:101", "B:201"])
    }

    func testZeroListingsAndNoZonesIsHeaderOnly() {
        // No cached/fetched config ⇒ no zones ⇒ nothing to show, and no crash.
        let config = SellwildConfig(partnerCode: "acme")
        let rows = SellwildFeedView.buildRows(schedule: "LLGLLGB", listings: [], config: config)
        XCTAssertEqual(describe(rows), ["header"])
    }

    func testBlankBannerZoneFallsThroughToNextConfiguredZone() {
        var config = SellwildConfig(partnerCode: "acme")
        config.mobileBannerZid = ""
        config.bannerZid = "301"
        let rows = SellwildFeedView.buildRows(schedule: "B", listings: [], config: config)
        XCTAssertEqual(describe(rows), ["header", "B:301"])
    }

    // MARK: Ads before listings (MOBILE_FEED_ADS_BEFORE_LISTINGS)

    private func exampleConfig() -> SellwildConfig {
        var config = SellwildConfig(partnerCode: "example")
        config.mobileZids = ["101", "102"]
        return config
    }

    private func listings(_ count: Int) throws -> [SellwildListing] {
        let items = (1...count).map { ["id": "\($0)", "status": "active", "title": "Item \($0)"] }
        let data = try JSONSerialization.data(withJSONObject: items)
        return try JSONDecoder().decode([SellwildListing].self, from: data)
    }

    func testPlaceholderRowsAreTheTopOfTheScheduleWithStandIns() {
        let rows = SellwildFeedView.placeholderRows(schedule: "LLGLLGLLG", config: exampleConfig())
        XCTAssertEqual(describe(rows), ["header", "P0", "P1", "G:101", "P2", "P3", "G:102"])
    }

    func testPlaceholderRowsWithoutAnAdRowAreJustTheHeader() {
        XCTAssertEqual(describe(SellwildFeedView.placeholderRows(schedule: "LLLLLLG", config: exampleConfig())), ["header"])
        let noZones = SellwildConfig(partnerCode: "example")
        XCTAssertEqual(describe(SellwildFeedView.placeholderRows(schedule: "LLGLLG", config: noZones)), ["header"])
    }

    func testListingsReplaceTheirStandInsAndEveryAdRowStays() throws {
        let config = exampleConfig()
        let before = SellwildFeedView.placeholderRows(schedule: "LLGLLGLLG", config: config)
        let after = SellwildFeedView.buildRows(schedule: "LLGLLGLLG", listings: try listings(6), config: config)

        let changes = try XCTUnwrap(SellwildFeedDiff.changes(
            old: SellwildFeedView.keys(before), new: SellwildFeedView.keys(after)
        ))

        // Out: the four stand-ins. In: six listings and the third ad row.
        XCTAssertEqual(changes.removed, [1, 2, 4, 5])
        XCTAssertEqual(changes.inserted, [1, 2, 4, 5, 7, 8, 9])
        XCTAssertEqual(before.count - changes.removed.count + changes.inserted.count, after.count)
    }

    func testFailedListingsFetchDropsTheStandInsAndKeepsTheAdRows() throws {
        let config = exampleConfig()
        let before = SellwildFeedView.placeholderRows(schedule: "LLGLLGLLG", config: config)
        let after = SellwildFeedView.buildRows(schedule: "LLGLLGLLG", listings: [], config: config)

        let changes = try XCTUnwrap(SellwildFeedDiff.changes(
            old: SellwildFeedView.keys(before), new: SellwildFeedView.keys(after)
        ))

        XCTAssertEqual(changes.removed, [1, 2, 4, 5])
        XCTAssertEqual(changes.inserted, [3])
    }

    func testNoDiffWhenSharedRowsChangeOrderOrAKeyRepeats() {
        XCTAssertNil(SellwildFeedDiff.changes(old: ["a", "b", "c"], new: ["b", "a", "c"]))
        XCTAssertNil(SellwildFeedDiff.changes(old: ["a", "a"], new: ["a"]))
        XCTAssertNil(SellwildFeedDiff.changes(old: ["a"], new: ["b", "b"]))
        XCTAssertEqual(SellwildFeedDiff.changes(old: ["a", "b"], new: ["a", "b"]),
                       SellwildFeedDiff.Changes(removed: [], inserted: []))
        XCTAssertEqual(SellwildFeedDiff.changes(old: ["a", "b"], new: ["c"]),
                       SellwildFeedDiff.Changes(removed: [0, 1], inserted: [0]))
    }
}
