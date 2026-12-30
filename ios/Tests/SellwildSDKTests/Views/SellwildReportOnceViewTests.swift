import XCTest
@testable import SellwildSDK

/// Config problems the views report once a launch each
/// (`SellwildReportOnce`): one that was reported must not hide another with
/// the same code.
final class SellwildReportOnceViewTests: FeedViewTestCase {

    func testAZoneMissingInOneStackDoesNotHideItInAnother() throws {
        let load = { (values: [String: Any]) in
            let values = ["AD_STACK": "both"].merging(values) { $1 }
            var config = try AppConfigFactory.config(values, partnerCode: "minimal")
            config.gamTag = "/1/app/mrec"
            let view = SellwildAdView(config: config, adSize: .mrec300x250, zoneId: "")
            view.load()
            view.load()
        }
        try load([:])
        try load(["AD_STACK": "prebidOnly"])
        try load(["AD_STACK": "prebidOnly", "NATIVE_ENABLED": true])
        try load([:])
        XCTAssertEqual(capture.events.map(\.action), Array(repeating: "ad.zone.missing", count: 3))
        XCTAssertEqual(capture.events.map(\.label), ["banner", "banner", "native"])
        XCTAssertEqual(capture.events.map { $0.attributes["severity"] }, ["warn", "error", "error"])
        XCTAssertEqual(capture.calls, 3, "once a launch for each stack")
    }

    func testEachUnknownTokenIsReportedOnceALaunch() throws {
        let feed = SellwildFeedView(config: try feedConfig())
        for col1 in ["LX", "LXX", "LY", "XYL"] { feed.update(config: try feedConfig(col1: col1)) }
        XCTAssertEqual(capture.events.map(\.action), ["feed.layout.invalid", "feed.layout.invalid"])
        XCTAssertEqual(capture.events.map { $0.attributes["msg"] },
                       ["X", "Y"].map { "COL1 holds the unknown token \"\($0)\"; it is ignored" })
        XCTAssertEqual(capture.calls, 2, "a token already reported is not logged again")
    }
}
