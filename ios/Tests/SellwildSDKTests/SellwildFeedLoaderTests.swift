import XCTest
@testable import SellwildSDK

/// Fixtures for the feed loader tests: a stubbed network, store and
/// reporter, and `run`, which loads the feed once.
class SellwildFeedLoaderTestCase: XCTestCase {

    /// The vectors' first reader: sliceStart is 0 of 3, 1 of 2, 83 of 100.
    let uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    let feedUrl = "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub"
    let manifestUrl = "https://cache.sellwild.com/slices/pubs/examplepub.json"
    let cdn = "https://cache.sellwild.com/"

    let cars: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
    let sports: [String: Any] = ["LOCALIZED_LISTINGS": [
        "baseUrl": "https://cache.sellwild.com/", "urlTemplate": "sports-img-data-sm-{state}.json", "frequency": 50
    ]]

    var fetcher: StubFetcher!
    var store: MemoryStore!
    var reporter: CollectingReporter!

    override func setUp() {
        super.setUp()
        fetcher = StubFetcher()
        store = MemoryStore()
        reporter = CollectingReporter()
    }

    func run(_ remote: [String: Any], partnerCode: String = "examplepub",
             primary: [String] = (1...6).map(String.init),
             primaryConfig: [String: Any] = [:], geo: String? = "TX", rng: Double = 0,
             listingsUrl: String? = nil, seen: Int = 0) throws -> SellwildFeedLoad {
        let loader = SellwildFeedLoader(fetcher: fetcher, store: store, reporter: reporter, uid: uid, rng: { rng },
                                        nowMs: { 0 }, fileRetryDelay: 0.01, callbackQueue: .global())
        let response = SellwildListingsResponse(listings: try primary.map { try makeListing($0) },
                                                config: primaryConfig, widgetCacheVersionId: nil)
        let done = expectation(description: "loaded")
        var out: SellwildFeedLoad?
        let config = makeConfig(partnerCode: partnerCode, listingsUrl: listingsUrl ?? feedUrl, remote: remote)
        loader.load(primary: response, config: config, geoState: geo, keeping: { seen }, completion: {
            out = $0
            done.fulfill()
        })
        wait(for: [done], timeout: 5)
        return try XCTUnwrap(out)
    }
}

/// The feed loader end to end over a stubbed network: slices and sports,
/// each with its failure paths, every one failing open to the feed. Local
/// cars are in SellwildFeedLoaderCarsTests.
final class SellwildFeedLoaderTests: SellwildFeedLoaderTestCase {

    // MARK: Feed slices

    func testSlicesOffKeepsTheFeedFileTaggedBase() throws {
        let load = try run([:], primaryConfig: ["rv": "d0"])
        XCTAssertEqual(ids(load.listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.tag, .base(rv: "d0"))
        XCTAssertTrue(fetcher.requested.isEmpty)
        XCTAssertTrue(load.origins.isEmpty)
    }

    func testSlicesJoinedInPickOrderWithRepeatsDropped() throws {
        fetcher[manifestUrl] = .json(["v": 2, "rv": "r12", "slices": [["s-a1", 3, 1], "s-b2", "s-c3"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a", "b", "c"], config: ["rv": "file"]))
        fetcher[cdn + "slices/s-b2-avif"] = .json(feedFile(["c", "d"]))
        let load = try run(["SLICES": true, "SLICE_COUNT": 2])
        XCTAssertEqual(ids(load.listings), ["a", "b", "c", "d"])
        XCTAssertEqual(load.tag, SellwildFeedTag(swx: "slices", swr: "s-a1", swv: "r12", swc: "examplepub"))
        XCTAssertEqual(load.origins["c"], .slice("s-a1"))
        XCTAssertEqual(load.origins["d"], .slice("s-b2"))
        XCTAssertEqual(load.steps.picked, ["s-a1": "slices:examplepub", "s-b2": "slices:examplepub"])
        XCTAssertTrue(store.values.isEmpty, "the step moves only when a card is seen")
        XCTAssertTrue(reporter.failures.isEmpty)
        XCTAssertEqual(Set(fetcher.timeouts), [1.5])
    }

    // MARK: What the reader has already seen (section 8.3)

    func testTheFirstDrawIsTheFeedFileAndSaysWhoSeesIt() throws {
        let loader = SellwildFeedLoader(fetcher: fetcher, store: store, reporter: reporter, uid: uid)
        let response = SellwildListingsResponse(listings: [try makeListing("1")], config: ["rv": "d0"],
                                                widgetCacheVersionId: nil)
        let plain = loader.firstDraw(primary: response, config: makeConfig())
        XCTAssertEqual(ids(plain.listings), ["1"])
        XCTAssertEqual(plain.tag, .base(rv: "d0"))
        XCTAssertEqual(plain.feedUrl, feedUrl)
        let sliced = loader.firstDraw(primary: response, config: makeConfig(partnerCode: " ExamplePub ",
                                                                            remote: ["SLICES": true]))
        XCTAssertEqual(sliced.tag, SellwildFeedTag(swx: "slices", swr: "fallback", swv: "", swc: "examplepub"))
        let noCode = loader.firstDraw(primary: response, config: makeConfig(partnerCode: "?",
                                                                            remote: ["SLICES": true]))
        XCTAssertEqual(noCode.tag.swc, "")
        XCTAssertTrue(fetcher.requested.isEmpty)
        XCTAssertTrue(reporter.failures.isEmpty, "nothing has failed yet")
    }

    func testListingsAlreadySeenStayFirstAndTheSliceGoesBelow() throws {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a", "2", "b"]))
        let load = try run(["SLICES": true], seen: 2)
        XCTAssertEqual(ids(load.listings), ["1", "2", "a", "b"], "2 is not shown twice")
        XCTAssertNil(load.origins["2"], "the reader saw the feed file's")
        XCTAssertEqual(load.origins["b"], .slice("s-a1"))
    }

    func testSlicesStartAtTheReadersStep() throws {
        store.values["_sw_slice_step:slices:examplepub"] = "1"
        fetcher[manifestUrl] = .json(["slices": ["s-a1", "s-b2", "s-c3"]])
        fetcher[cdn + "slices/s-b2-avif"] = .json(feedFile(["b"]))
        let load = try run(["SLICES": "true"])
        XCTAssertEqual(ids(load.listings), ["b"])
        XCTAssertEqual(load.tag.swr, "s-b2")
    }

    func testRvFromTheSliceFileWhenTheManifestHasNone() throws {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a"], config: ["rv": "file-rv"]))
        XCTAssertEqual(try run(["SLICES": true]).tag.swv, "file-rv")
    }

    func testAMissingExtraSliceIsLeftOutUnreported() throws {
        // sliceStart(2) is 1: s-b2 first, s-a1 the extra.
        fetcher[manifestUrl] = .json(["slices": ["s-a1", "s-b2"]])
        fetcher[cdn + "slices/s-b2-avif"] = .json(feedFile(["b"]))
        let load = try run(["SLICES": true, "SLICE_COUNT": "2"])
        XCTAssertEqual(ids(load.listings), ["b"])
        XCTAssertEqual(load.tag.swr, "s-b2")
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    private func assertFallback(_ load: SellwildFeedLoad, reason: String, file: String, ms: String?,
                                swc: String = "examplepub", line: UInt = #line) {
        XCTAssertEqual(ids(load.listings), ["1", "2", "3", "4", "5", "6"], line: line)
        XCTAssertEqual(load.tag, SellwildFeedTag(swx: "slices", swr: "fallback", swv: "", swc: swc), line: line)
        XCTAssertTrue(load.origins.isEmpty, line: line)
        XCTAssertEqual(reporter.codes, ["feed.slice.missing"], line: line)
        let failure = reporter.failures.first
        XCTAssertEqual(failure?.component, .feed, line: line)
        XCTAssertEqual(failure?.severity, .warn, line: line)
        XCTAssertEqual(failure?.context["reason"], reason, line: line)
        XCTAssertEqual(failure?.context["file"], file, line: line)
        XCTAssertEqual(failure?.context["ms"].flatMap { $0.isEmpty ? nil : $0 }, ms, line: line)
    }

    func testManifestMissingFallsBack() throws {
        assertFallback(try run(["SLICES": true]), reason: "manifest", file: "examplepub.json", ms: "7")
    }

    func testManifestTimeoutFallsBack() throws {
        fetcher[manifestUrl] = .timeout
        assertFallback(try run(["SLICES": true]), reason: "timeout", file: "examplepub.json", ms: "7")
    }

    func testManifestNotJSONFallsBack() throws {
        fetcher[manifestUrl] = .bad
        assertFallback(try run(["SLICES": true]), reason: "manifest", file: "examplepub.json", ms: "7")
    }

    func testNoPartnerCodeFallsBack() throws {
        assertFallback(try run(["SLICES": true], partnerCode: "bad code!"), reason: "no-code",
                       file: "listings-img-data-sm-avif-examplepub", ms: nil, swc: "")
        XCTAssertTrue(fetcher.requested.isEmpty)
    }

    func testManifestWithNoSlicesFallsBack() throws {
        fetcher[manifestUrl] = .json(["slices": ["BAD", 3]])
        assertFallback(try run(["SLICES": true]), reason: "no-slices", file: "examplepub.json", ms: nil)
    }

    func testFirstSliceMissingFallsBack() throws {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .http(500)
        assertFallback(try run(["SLICES": true]), reason: "fetch", file: "s-a1-avif", ms: "7")
    }

    func testFirstSliceTimeoutFallsBack() throws {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .timeout
        assertFallback(try run(["SLICES": true]), reason: "timeout", file: "s-a1-avif", ms: "7")
    }

    func testEmptyFirstSliceFallsBack() throws {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile([]))
        assertFallback(try run(["SLICES": true]), reason: "empty", file: "s-a1-avif", ms: nil)
    }

    // MARK: Sports

    private var sportsManifest: String { cdn + "sports-slices/states/tx.json" }

    func testSportsFromTheStatesSliceShuffledInNeverReplacing() throws {
        fetcher[sportsManifest] = .json(["v": 1, "lane": "sports", "state": "tx",
                                         "slices": ["sports-tx-1", "sports-tx-2"]])
        fetcher[cdn + "sports-slices/s/sports-tx-2.json"] = .json(feedFile(["p1", "p2", "1"]))
        let load = try run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "p2", "2", "p1", "3", "4", "5", "6"])
        XCTAssertEqual(Set(ids(load.listings)).count, load.listings.count, "no listing twice")
        XCTAssertEqual(load.origins["p1"], .local(.local, "sports-tx-2"))
        XCTAssertEqual(load.sliceReads, [.local: "ok"])
        XCTAssertEqual(load.steps.picked, ["sports-tx-2": "sports:tx"])
    }

    func testSportsFallBackToTheNumberedFileAtTheReadersPlace() throws {
        // sliceStart(100) is 83: file 84.
        fetcher[cdn + "sports-img-data-sm-tx-84.json"] = .json(feedFile(["p5"]))
        let load = try run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "p5", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["p5"], .local(.local, "tx-84"))
        XCTAssertEqual(load.steps.picked, ["tx-84": "sports:tx"])
        XCTAssertEqual(load.sliceReads, [.local: "m404"])
    }

    func testSportsFallBackToTheStateFileLast() throws {
        fetcher[cdn + "sports-img-data-sm-tx.json"] = .json(feedFile(["p7"]))
        let load = try run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "p7", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["p7"], .local(.local, "tx"))
        XCTAssertEqual(fetcher.requested, [
            sportsManifest, cdn + "sports-img-data-sm-tx-84.json", cdn + "sports-img-data-sm-tx.json"
        ])
    }

    func testOtherLocalFilesReadTheStateFileOnly() throws {
        var other = sports
        other["LOCALIZED_LISTINGS"] = ["baseUrl": "https://cache.sellwild.com", "urlTemplate": "other-{state}.json",
                                       "frequency": "50", "slices": 4]
        // With `slices` set, this hour's numbered file (rotationSlice).
        let n = SellwildFeedSlices.rotationSlice(slices: 4, readerId: uid, nowMs: 0, rng: { 0 })!
        fetcher[cdn + "other-tx-\(n).json"] = .json(feedFile(["o1"]))
        let load = try run(other)
        XCTAssertEqual(ids(load.listings), ["1", "o1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["o1"], .local(.local, "tx-\(n)"))
        XCTAssertTrue(load.sliceReads.isEmpty)
    }

    func testSportsOffAtZeroFrequencyOrWithNoState() throws {
        var off = sports
        off["LOCALIZED_LISTINGS"] = ["baseUrl": "https://cache.sellwild.com/",
                                     "urlTemplate": "sports-img-data-sm-{state}.json", "frequency": 0]
        _ = try run(off)
        _ = try run(sports, geo: nil)
        XCTAssertTrue(fetcher.requested.isEmpty)
    }

    func testForcedStateWins() throws {
        var forced = sports
        forced["LOCALIZED_LISTINGS"] = ["baseUrl": "https://cache.sellwild.com/",
                                        "urlTemplate": "sports-img-data-sm-{state}.json",
                                        "frequency": 50, "forceState": "al"]
        _ = try run(forced)
        XCTAssertEqual(fetcher.requested.first, cdn + "sports-slices/states/al.json")
    }

    // MARK: Together

    func testSlicesThenSportsThenCars() throws {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a", "b", "c", "d"]))
        fetcher[cdn + "sports-img-data-sm-tx-84.json"] = .json(feedFile(["p1"]))
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(feedFile(["c1"]))
        var remote = sports.merging(cars) { $1 }
        remote["SLICES"] = true
        let load = try run(remote)
        XCTAssertEqual(ids(load.listings), ["a", "c1", "p1", "b", "c", "d"])
        XCTAssertEqual(load.origins["a"], .slice("s-a1"))
        XCTAssertEqual(load.origins["p1"], .local(.local, "tx-84"))
        XCTAssertEqual(load.origins["c1"], .local(.cars, "examplecars-tx-15"))
        XCTAssertEqual(load.sliceReads, [.cars: "m404", .local: "m404"])
    }
}

/// The real fetcher's own deadline, over a stubbed URLSession.
final class SellwildFeedFetchTests: XCTestCase {

    override func setUp() {
        super.setUp()
        QueuedURLProtocol.reset()
    }

    func testFetcherAnswersOnceWithTheReply() {
        QueuedURLProtocol.enqueue("https://cache.example/a.json", status: 200, body: "{\"slices\":[\"s-a1\"]}")
        let fetcher = SellwildURLSessionFetcher(session: QueuedURLProtocol.session())
        let done = expectation(description: "answered")
        fetcher.fetchJSON(URL(string: "https://cache.example/a.json")!, timeout: 2) { outcome, _ in
            XCTAssertEqual(SellwildFeedSlices.manifestSliceIds(outcome.json), ["s-a1"])
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    func testFetcherTimesOutAFileThatNeverAnswers() {
        let fetcher = SellwildURLSessionFetcher(session: QueuedURLProtocol.session())
        let done = expectation(description: "timed out")
        fetcher.fetchJSON(URL(string: "https://cache.example/slow.json")!, timeout: 0.1) { outcome, ms in
            if case .timeout = outcome {} else { XCTFail("expected a timeout, got \(outcome)") }
            XCTAssertGreaterThanOrEqual(ms, 90)
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    /// The session's own timeout only counts idle time, so a file that keeps
    /// trickling in is stopped by the fetcher's deadline.
    func testFetcherTimesOutAFileThatTricklesIn() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TricklingURLProtocol.self]
        let fetcher = SellwildURLSessionFetcher(session: URLSession(configuration: config))
        let done = expectation(description: "timed out")
        fetcher.fetchJSON(URL(string: "https://cache.example/trickle.json")!, timeout: 0.5) { outcome, ms in
            if case .timeout = outcome {} else { XCTFail("expected a timeout, got \(outcome)") }
            XCTAssertGreaterThanOrEqual(ms, 490)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testFetcherReportsHttpAndBadBodies() {
        QueuedURLProtocol.enqueue("https://cache.example/b.json", status: 500, body: "{}")
        QueuedURLProtocol.enqueue("https://cache.example/c.json", status: 200, body: "<html>")
        let fetcher = SellwildURLSessionFetcher(session: QueuedURLProtocol.session())
        let http = expectation(description: "http")
        let bad = expectation(description: "bad")
        fetcher.fetchJSON(URL(string: "https://cache.example/b.json")!, timeout: 2) { outcome, _ in
            if case .http(500) = outcome { http.fulfill() }
        }
        fetcher.fetchJSON(URL(string: "https://cache.example/c.json")!, timeout: 2) { outcome, _ in
            if case .bad = outcome { bad.fulfill() }
        }
        wait(for: [http, bad], timeout: 3)
    }
}

/// Answers with a byte every 50 ms and never finishes.
private final class TricklingURLProtocol: URLProtocol {
    private var timer: DispatchSourceTimer?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.client?.urlProtocol(self, didLoad: Data(" ".utf8))
        }
        self.timer = timer
        timer.resume()
    }

    override func stopLoading() {
        timer?.cancel()
        timer = nil
    }
}
