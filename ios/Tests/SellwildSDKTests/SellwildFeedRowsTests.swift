import XCTest
@testable import SellwildSDK

/// The feed's pure row builder (`SellwildFeedLayout`), from a config as the
/// feed view passes it. A listings failure renders the feed from the
/// schedule with zero listings — the ad rows must still be there.
final class SellwildFeedRowsTests: XCTestCase {

    private func build(_ schedule: String, _ config: SellwildConfig, listings: [SellwildListing] = [],
                       placeholders: Bool = false) -> [SellwildFeedLayout.Row] {
        SellwildFeedLayout.build(
            schedule: schedule, listings: listings,
            adZones: SellwildFeedLayout.adZones(config.mobileZids),
            bannerZone: SellwildFeedLayout.bannerZone(mobile: config.mobileBannerZid, banner: config.bannerZid,
                                                      bottom: config.bottomBannerZid),
            placeholders: placeholders
        ).rows
    }

    private func rows(_ schedule: String, _ config: SellwildConfig) -> [String] {
        describe(build(schedule, config))
    }

    private func placeholderRows(_ schedule: String, _ config: SellwildConfig) -> [SellwildFeedLayout.Row] {
        SellwildFeedLayout.placeholderRows(build(schedule, config, placeholders: true))
    }

    private func describe(_ rows: [SellwildFeedLayout.Row]) -> [String] {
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
        var config = SellwildConfig(partnerCode: "examplepub")
        config.mobileZids = ["101", "102"]
        config.mobileBannerZid = "201"

        // L tokens are skipped; G/D rotate through the zones; B uses the banner zone.
        XCTAssertEqual(rows("LLGLLDLLGB", config), ["header", "G:101", "D:102", "G:101", "B:201"])
    }

    func testZeroListingsAndNoZonesIsHeaderOnly() {
        // No cached/fetched config ⇒ no zones ⇒ nothing to show, and no crash.
        XCTAssertEqual(rows("LLGLLGB", SellwildConfig(partnerCode: "examplepub")), ["header"])
    }

    func testBlankBannerZoneFallsThroughToNextConfiguredZone() {
        var config = SellwildConfig(partnerCode: "examplepub")
        config.mobileBannerZid = ""
        config.bannerZid = "301"
        XCTAssertEqual(rows("B", config), ["header", "B:301"])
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
        let rows = placeholderRows("LLGLLGLLG", exampleConfig())
        XCTAssertEqual(describe(rows), ["header", "P0", "P1", "G:101", "P2", "P3", "G:102"])
    }

    func testPlaceholderRowsWithoutAnAdRowAreJustTheHeader() {
        XCTAssertEqual(describe(placeholderRows("LLLLLLG", exampleConfig())), ["header"])
        let noZones = SellwildConfig(partnerCode: "example")
        XCTAssertEqual(describe(placeholderRows("LLGLLG", noZones)), ["header"])
    }

    func testListingsReplaceTheirStandInsAndEveryAdRowStays() throws {
        let config = exampleConfig()
        let before = placeholderRows("LLGLLGLLG", config)
        let after = build("LLGLLGLLG", config, listings: try listings(6))

        let changes = try XCTUnwrap(SellwildFeedDiff.changes(
            old: SellwildFeedLayout.keys(before), new: SellwildFeedLayout.keys(after)
        ))

        // Out: the four stand-ins. In: six listings and the third ad row.
        XCTAssertEqual(changes.removed, [1, 2, 4, 5])
        XCTAssertEqual(changes.inserted, [1, 2, 4, 5, 7, 8, 9])
        XCTAssertEqual(before.count - changes.removed.count + changes.inserted.count, after.count)
    }

    func testFailedListingsFetchDropsTheStandInsAndKeepsTheAdRows() throws {
        let config = exampleConfig()
        let before = placeholderRows("LLGLLGLLG", config)
        let after = build("LLGLLGLLG", config)

        let changes = try XCTUnwrap(SellwildFeedDiff.changes(
            old: SellwildFeedLayout.keys(before), new: SellwildFeedLayout.keys(after)
        ))

        XCTAssertEqual(changes.removed, [1, 2, 4, 5])
        XCTAssertEqual(changes.inserted, [3])
    }

    func testARowsKeyNamesItsKindZoneAndPlaceAmongTheAds() throws {
        var config = exampleConfig()
        config.mobileBannerZid = "201"
        let same = try listings(1)
        XCTAssertEqual(SellwildFeedLayout.keys(build("LDLBG", config, listings: same + same)),
                       ["header", "listing:1#1", "ad:0:D:101", "listing:1#2", "ad:1:B:201", "ad:2:G:102"])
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
