import XCTest
@testable import SellwildSDK

/// The feed loader with odd input: links that are not URLs and states that
/// make no file id. Each fails open to the feed.
final class SellwildFeedLoaderEdgeTests: SellwildFeedLoaderTestCase {

    func testAFeedUrlThatMakesNoManifestUrlKeepsTheFeed() throws {
        let load = try run(["SLICES": true], listingsUrl: "https://[bad/listings-img-data-sm-avif-examplepub")
        XCTAssertEqual(ids(load.listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.tag.swr, SellwildFeedSlices.fallbackArm)
        XCTAssertEqual(load.tag.swv, "manifest")
        XCTAssertTrue(fetcher.requested.isEmpty, "nothing to fetch")
        XCTAssertEqual(reporter.failures.first?.context["reason"], "manifest")
    }

    func testASportsBaseThatMakesNoUrlFetchesNothing() throws {
        let sports: [String: Any] = ["LOCALIZED_LISTINGS": [
            "baseUrl": "https://[bad/", "urlTemplate": "sports-img-data-sm-{state}.json", "frequency": 50
        ]]
        let load = try run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertTrue(fetcher.requested.isEmpty)
    }

    func testSportsForAStateWithNoFileIdAreShownButNotCounted() throws {
        let file = try XCTUnwrap(URL(string: cdn + "sports-img-data-sm-tx 1.json")).absoluteString
        fetcher[file] = .json(feedFile(["s1"]))
        let load = try run(sports, geo: "TX 1")
        XCTAssertTrue(ids(load.listings).contains("s1"), "inserted: \(ids(load.listings))")
        XCTAssertNil(load.origins["s1"], "no file id: the cards count for no file")
    }
}
