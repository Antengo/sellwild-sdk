import XCTest
@testable import SellwildSDK

/// A failed feed fetch is tried once more after a wait, ignoring caches
/// (spec/FEED-PARITY.md section 8).
final class SellwildFeedRetryTests: XCTestCase {

    override func setUp() {
        super.setUp()
        StubURLProtocol.reset()
    }

    private func fetch(_ url: String) -> Result<SellwildListingsResponse, Error> {
        let client = SellwildAPIClient(session: StubURLProtocol.session())
        client.feedRetryDelay = 0.01
        let done = expectation(description: "fetched")
        var out: Result<SellwildListingsResponse, Error>?
        client.fetchListings(config: SellwildConfig(partnerCode: "examplepub", listingsUrl: url)) {
            out = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return out!
    }

    private let feed = "{\"result\":{\"rs\":[{\"id\":\"1\",\"title\":\"a\"}],\"config\":{\"rv\":\"d0\"}}}"

    func testFirstTrySucceedsWithOneRequest() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-ok"
        StubURLProtocol.enqueue(url, status: 200, body: feed)
        let response = try fetch(url).get()
        XCTAssertEqual(ids(response.listings), ["1"])
        XCTAssertEqual(response.config["rv"] as? String, "d0")
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testServerErrorIsRetriedOnceIgnoringCaches() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-5xx"
        StubURLProtocol.enqueue(url, status: 503, body: "{}")
        StubURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertEqual(ids(try fetch(url).get().listings), ["1"])
        let requests = StubURLProtocol.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testBodyThatIsNotJSONIsRetried() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-bad"
        StubURLProtocol.enqueue(url, status: 200, body: "<html>")
        StubURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertEqual(ids(try fetch(url).get().listings), ["1"])
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testTwoFailuresFailWithOnlyOneRetry() {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-twice"
        StubURLProtocol.enqueue(url, status: 500, body: "{}")
        StubURLProtocol.enqueue(url, status: 502, body: "{}")
        StubURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertThrowsError(try fetch(url).get())
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testA4xxIsSettledAndNotRetried() {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-404"
        StubURLProtocol.enqueue(url, status: 404, body: "{}")
        StubURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertThrowsError(try fetch(url).get())
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testRetryableFeedReply() {
        let at = URL(string: "https://cache.sellwild.com/f")!
        func reply(_ status: Int) -> URLResponse? { HTTPURLResponse(url: at, statusCode: status, httpVersion: nil, headerFields: nil) }
        XCTAssertTrue(SellwildAPIClient.isRetryableFeedReply(response: nil), "no answer")
        XCTAssertTrue(SellwildAPIClient.isRetryableFeedReply(response: reply(200)), "a body that is not a feed")
        XCTAssertTrue(SellwildAPIClient.isRetryableFeedReply(response: reply(503)))
        for status in [400, 403, 404, 429] {
            XCTAssertFalse(SellwildAPIClient.isRetryableFeedReply(response: reply(status)), "\(status)")
        }
    }
}
