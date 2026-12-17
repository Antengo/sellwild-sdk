import XCTest
@testable import SellwildSDK

/// The feed's pure row builder (`SellwildFeedLayout`), from a config as the
/// feed view passes it. A listings failure renders the feed from the
/// schedule with zero listings — the ad rows must still be there.
final class SellwildFeedRowsTests: XCTestCase {

    private func rows(_ schedule: String, _ config: SellwildConfig) -> [String] {
        SellwildFeedLayout.build(
            schedule: schedule, listings: [],
            adZones: SellwildFeedLayout.adZones(config.mobileZids),
            bannerZone: SellwildFeedLayout.bannerZone(mobile: config.mobileBannerZid, banner: config.bannerZid,
                                                      bottom: config.bottomBannerZid)
        ).rows.map { row in
            switch row {
            case .header: return "header"
            case .listing: return "listing"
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
}
