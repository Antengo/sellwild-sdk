import XCTest
@testable import SellwildSDK

/// The feed on a system that cannot draw AVIF, against spec/webp-files.json,
/// which every platform's tests read.
final class SellwildWebpFilesTests: XCTestCase {

    private let cars = "https://cache.sellwild.com/vehicles/examplecars/s/examplecars-tx-1.json"
    private let feed = "https://cache.sellwild.com/listings-img-data-sm-avif"

    private func cases(_ name: String) throws -> [(url: String, webp: String)] {
        let file = FeedVectors.url.deletingLastPathComponent().appendingPathComponent("webp-files.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return try XCTUnwrap(json?[name] as? [[String: String]]).map {
            (try XCTUnwrap($0["in"]), try XCTUnwrap($0["out"]))
        }
    }

    /// What `fetcher` gives for `url`.
    private func outcome(_ fetcher: SellwildJSONFetching, _ url: String) throws -> SellwildFetchOutcome {
        let done = expectation(description: "fetchJSON")
        var got: SellwildFetchOutcome?
        let file = try XCTUnwrap(URL(string: url))
        _ = fetcher.fetchJSON(file, timeout: 2, fresh: true, onResponse: nil) { outcome, ms in
            XCTAssertEqual(ms, 7)
            got = outcome
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return try XCTUnwrap(got)
    }

    func testEachFileHasItsWebpCopyAndAnyOtherAddressIsAsItWas() throws {
        for (url, webp) in try cases("files") {
            XCTAssertEqual(SellwildWebpFiles.fileUrl(url), webp)
            XCTAssertEqual(SellwildWebpFiles.file(try XCTUnwrap(URL(string: url))).absoluteString, webp)
        }
    }

    func testACarPhotoHasItsWebpCopyFromTheCDNAndTheRestOfTheFileIsAsItWas() throws {
        for (url, webp) in try cases("carPhotos") {
            let file = { (photo: String) in
                ["result": ["rs": [["id": 7, "photos": [["url": photo]]], ["title": "A car"]]]]
            }
            XCTAssertEqual(SellwildWebpFiles.carPhotos(file(url)) as? NSDictionary, file(webp) as NSDictionary)
        }
    }

    func testTheFetcherAsksForTheWebpFilesOnlyWhereTheyAreNeeded() throws {
        let files = StubFetcher()
        XCTAssertTrue(SellwildWebpFiles.fetcher(files, webp: false) === files)

        guard case .http(404) = try outcome(SellwildWebpFiles.fetcher(files, webp: true), feed) else {
            return XCTFail("the inner fetcher's answer")
        }
        XCTAssertEqual(files.requested, ["https://cache.sellwild.com/listings-img-data-sm"])
        XCTAssertEqual(files.timeouts, [2])
        XCTAssertEqual(files.fresh, [true])
    }

    func testTheFetcherSwapsTheCarFilesPhotosOnly() throws {
        let (photo, webp) = try XCTUnwrap(cases("carPhotos").first)
        let files = StubFetcher()
        files["https://cache.sellwild.com/vehicles/examplecars/s/examplecars-tx-1-webp.json"] = .json([photo])
        files["https://cache.sellwild.com/listings-img-data-sm"] = .json([photo])
        let fetcher = SellwildWebpFiles.fetcher(files, webp: true)
        XCTAssertEqual(try outcome(fetcher, cars).json as? [String], [webp])
        XCTAssertEqual(try outcome(fetcher, feed).json as? [String], [photo])
    }

    func testTheListingsClientAsksForTheWebpFeedWhereItIsNeeded() throws {
        let session = StubURLProtocol.makeSession()
        defer { session.finishTasksAndInvalidate() }
        StubURLProtocol.handler = { _ in try .json(ListingsResponseFactory.make()) }
        for (needed, asked) in [(true, "https://cache.sellwild.com/listings-img-data-sm"), (false, feed)] {
            let client = SellwildAPIClient(session: session, eventTransport: .session(session), eventClock: .system,
                                           webpFiles: needed)
            let done = expectation(description: "fetchListings")
            client.fetchListings(config: SellwildConfig(partnerCode: "acme", listingsUrl: feed)) { _ in done.fulfill() }
            wait(for: [done], timeout: 10)
            XCTAssertEqual(StubURLProtocol.requests.last?.url?.absoluteString, asked)
        }
    }
}
