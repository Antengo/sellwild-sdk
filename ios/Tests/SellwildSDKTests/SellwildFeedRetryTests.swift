import XCTest
@testable import SellwildSDK

/// A failed feed fetch is tried once more after a wait, ignoring caches
/// (spec/FEED-PARITY.md section 8).
final class SellwildFeedRetryTests: XCTestCase {

    override func setUp() {
        super.setUp()
        QueuedURLProtocol.reset()
    }

    /// What happened, in order: a first miss, then the answer.
    private var steps: [String] = []

    private func fetch(_ url: String) -> Result<SellwildListingsResponse, Error> {
        let client = SellwildAPIClient(session: QueuedURLProtocol.session())
        client.feedRetryDelay = 0.01
        let done = expectation(description: "fetched")
        var out: Result<SellwildListingsResponse, Error>?
        steps = []
        let missed = { [unowned self] in
            XCTAssertTrue(Thread.isMainThread)
            self.steps.append("missed")
        }
        client.fetchListings(config: SellwildConfig(partnerCode: "examplepub", listingsUrl: url),
                             onFirstMiss: missed) { [unowned self] in
            self.steps.append("answered")
            out = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return out!
    }

    private let feed = "{\"result\":{\"rs\":[{\"id\":\"1\",\"title\":\"a\"}],\"config\":{\"rv\":\"d0\"}}}"

    func testFirstTrySucceedsWithOneRequest() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-ok"
        QueuedURLProtocol.enqueue(url, status: 200, body: feed)
        let response = try fetch(url).get()
        XCTAssertEqual(ids(response.listings), ["1"])
        XCTAssertEqual(response.config["rv"] as? String, "d0")
        XCTAssertEqual(steps, ["answered"])
        XCTAssertEqual(QueuedURLProtocol.requests.count, 1)
    }

    func testServerErrorIsRetriedOnceIgnoringCaches() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-5xx"
        QueuedURLProtocol.enqueue(url, status: 503, body: "{}")
        QueuedURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertEqual(ids(try fetch(url).get().listings), ["1"])
        let requests = QueuedURLProtocol.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(steps, ["missed", "answered"], "the feed hears of the miss before the retry")
    }

    func testBodyThatIsNotJSONIsRetried() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-bad"
        QueuedURLProtocol.enqueue(url, status: 200, body: "<html>")
        QueuedURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertEqual(ids(try fetch(url).get().listings), ["1"])
        XCTAssertEqual(QueuedURLProtocol.requests.count, 2)
    }

    func testTwoFailuresFailWithOnlyOneRetry() {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-twice"
        QueuedURLProtocol.enqueue(url, status: 500, body: "{}")
        QueuedURLProtocol.enqueue(url, status: 502, body: "{}")
        QueuedURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertThrowsError(try fetch(url).get())
        XCTAssertEqual(QueuedURLProtocol.requests.count, 2)
        XCTAssertEqual(steps, ["missed", "answered"], "one miss, however many tries")
    }

    func testA4xxIsSettledAndNotRetried() {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-404"
        QueuedURLProtocol.enqueue(url, status: 404, body: "{}")
        QueuedURLProtocol.enqueue(url, status: 200, body: feed)
        XCTAssertThrowsError(try fetch(url).get())
        XCTAssertEqual(QueuedURLProtocol.requests.count, 1)
        XCTAssertEqual(steps, ["answered"], "nothing to wait for")
    }

    func testAClientGoneBeforeItsRetryDeliversTheFirstAnswer() throws {
        let url = "https://cache.sellwild.com/listings-img-data-sm-retry-gone"
        QueuedURLProtocol.enqueue(url, status: 503, body: "{}")
        QueuedURLProtocol.enqueue(url, status: 200, body: feed)
        let done = expectation(description: "fetched")
        var out: Result<SellwildListingsResponse, Error>?
        weak var gone: SellwildAPIClient?
        autoreleasepool {
            let client = SellwildAPIClient(session: QueuedURLProtocol.session())
            client.feedRetryDelay = 0.5
            gone = client
            client.fetchListings(config: SellwildConfig(partnerCode: "examplepub", listingsUrl: url)) {
                out = $0
                done.fulfill()
            }
            let first = expectation(description: "first answer in")
            DispatchQueue.global().async {
                while QueuedURLProtocol.requests.isEmpty { Thread.sleep(forTimeInterval: 0.01) }
                Thread.sleep(forTimeInterval: 0.1)
                first.fulfill()
            }
            wait(for: [first], timeout: 5)
        }
        wait(for: [done], timeout: 5)
        XCTAssertNil(gone, "the client went away before the retry")
        XCTAssertThrowsError(try XCTUnwrap(out).get(), "the first answer (a 503) stands")
        XCTAssertEqual(QueuedURLProtocol.requests.count, 1, "no retry was sent")
    }

    func testRetryableFeedReply() {
        let at = URL(string: "https://cache.sellwild.com/f")!
        func reply(_ status: Int) -> URLResponse? {
            HTTPURLResponse(url: at, statusCode: status, httpVersion: nil, headerFields: nil)
        }
        XCTAssertTrue(SellwildAPIClient.isRetryableFeedReply(response: nil), "no answer")
        XCTAssertTrue(SellwildAPIClient.isRetryableFeedReply(response: reply(200)), "a body that is not a feed")
        XCTAssertTrue(SellwildAPIClient.isRetryableFeedReply(response: reply(503)))
        for status in [400, 403, 404, 429] {
            XCTAssertFalse(SellwildAPIClient.isRetryableFeedReply(response: reply(status)), "\(status)")
        }
    }
}
