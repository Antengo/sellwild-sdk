import XCTest
@testable import SellwildSDK

/// The feed loader end to end over a stubbed network: slices, cars and
/// sports, each with its failure paths, every one failing open to the feed.
final class SellwildFeedLoaderTests: XCTestCase {

    /// The vectors' first reader: sliceStart is 0 of 3, 1 of 2, 83 of 100.
    private let uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    private let feedUrl = "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub"
    private let manifestUrl = "https://cache.sellwild.com/slices/pubs/examplepub.json"
    private let cdn = "https://cache.sellwild.com/"

    private var fetcher: StubFetcher!
    private var store: MemoryStore!
    private var reporter: CollectingReporter!

    override func setUp() {
        super.setUp()
        fetcher = StubFetcher()
        store = MemoryStore()
        reporter = CollectingReporter()
    }

    private func run(_ remote: [String: Any], partnerCode: String = "examplepub", primary: [String] = (1...6).map(String.init),
                     primaryConfig: [String: Any] = [:], geo: String? = "TX", rng: Double = 0) -> SellwildFeedLoad {
        let loader = SellwildFeedLoader(fetcher: fetcher, store: store, reporter: reporter, uid: uid, rng: { rng },
                                        nowMs: { 0 }, fileRetryDelay: 0.01, callbackQueue: .global())
        let response = SellwildListingsResponse(listings: primary.map { makeListing($0) }, config: primaryConfig, widgetCacheVersionId: nil)
        let done = expectation(description: "loaded")
        var out: SellwildFeedLoad?
        loader.load(primary: response, config: makeConfig(partnerCode: partnerCode, listingsUrl: feedUrl, remote: remote), geoState: geo) {
            out = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return out!
    }

    // MARK: Feed slices

    func testSlicesOffKeepsTheFeedFileTaggedBase() {
        let load = run([:], primaryConfig: ["rv": "d0"])
        XCTAssertEqual(ids(load.listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.tag, .base(rv: "d0"))
        XCTAssertTrue(fetcher.requested.isEmpty)
        XCTAssertTrue(load.origins.isEmpty)
    }

    func testSlicesJoinedInPickOrderWithRepeatsDropped() {
        fetcher[manifestUrl] = .json(["v": 2, "rv": "r12", "slices": [["s-a1", 3, 1], "s-b2", "s-c3"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a", "b", "c"], config: ["rv": "file"]))
        fetcher[cdn + "slices/s-b2-avif"] = .json(feedFile(["c", "d"]))
        let load = run(["SLICES": true, "SLICE_COUNT": 2])
        XCTAssertEqual(ids(load.listings), ["a", "b", "c", "d"])
        XCTAssertEqual(load.tag, SellwildFeedTag(swx: "slices", swr: "s-a1", swv: "r12", swc: "examplepub"))
        XCTAssertEqual(load.origins["c"], .slice("s-a1"))
        XCTAssertEqual(load.origins["d"], .slice("s-b2"))
        XCTAssertEqual(load.steps.picked, ["s-a1": "slices:examplepub", "s-b2": "slices:examplepub"])
        XCTAssertTrue(store.values.isEmpty, "the step moves only when a card is seen")
        XCTAssertTrue(reporter.failures.isEmpty)
        XCTAssertEqual(Set(fetcher.timeouts), [1.5])
    }

    func testSlicesStartAtTheReadersStep() {
        store.values["_sw_slice_step:slices:examplepub"] = "1"
        fetcher[manifestUrl] = .json(["slices": ["s-a1", "s-b2", "s-c3"]])
        fetcher[cdn + "slices/s-b2-avif"] = .json(feedFile(["b"]))
        let load = run(["SLICES": "true"])
        XCTAssertEqual(ids(load.listings), ["b"])
        XCTAssertEqual(load.tag.swr, "s-b2")
    }

    func testRvFromTheSliceFileWhenTheManifestHasNone() {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a"], config: ["rv": "file-rv"]))
        XCTAssertEqual(run(["SLICES": true]).tag.swv, "file-rv")
    }

    func testAMissingExtraSliceIsLeftOutUnreported() {
        // sliceStart(2) is 1: s-b2 first, s-a1 the extra.
        fetcher[manifestUrl] = .json(["slices": ["s-a1", "s-b2"]])
        fetcher[cdn + "slices/s-b2-avif"] = .json(feedFile(["b"]))
        let load = run(["SLICES": true, "SLICE_COUNT": "2"])
        XCTAssertEqual(ids(load.listings), ["b"])
        XCTAssertEqual(load.tag.swr, "s-b2")
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    private func assertFallback(_ load: SellwildFeedLoad, reason: String, file: String, ms: String?, swc: String = "examplepub",
                                line: UInt = #line) {
        XCTAssertEqual(ids(load.listings), ["1", "2", "3", "4", "5", "6"], line: line)
        XCTAssertEqual(load.tag, SellwildFeedTag(swx: "slices", swr: "fallback", swv: "", swc: swc), line: line)
        XCTAssertTrue(load.origins.isEmpty, line: line)
        XCTAssertEqual(reporter.codes, ["feed.slice.missing"], line: line)
        let failure = reporter.failures.first
        XCTAssertEqual(failure?.component, "feed", line: line)
        XCTAssertEqual(failure?.severity, "warn", line: line)
        XCTAssertEqual(failure?.context["reason"], reason, line: line)
        XCTAssertEqual(failure?.context["file"], file, line: line)
        XCTAssertEqual(failure?.context["ms"].flatMap { $0.isEmpty ? nil : $0 }, ms, line: line)
    }

    func testManifestMissingFallsBack() {
        assertFallback(run(["SLICES": true]), reason: "manifest", file: "examplepub.json", ms: "7")
    }

    func testManifestTimeoutFallsBack() {
        fetcher[manifestUrl] = .timeout
        assertFallback(run(["SLICES": true]), reason: "timeout", file: "examplepub.json", ms: "7")
    }

    func testManifestNotJSONFallsBack() {
        fetcher[manifestUrl] = .bad
        assertFallback(run(["SLICES": true]), reason: "manifest", file: "examplepub.json", ms: "7")
    }

    func testNoPartnerCodeFallsBack() {
        assertFallback(run(["SLICES": true], partnerCode: "bad code!"), reason: "no-code",
                       file: "listings-img-data-sm-avif-examplepub", ms: nil, swc: "")
        XCTAssertTrue(fetcher.requested.isEmpty)
    }

    func testManifestWithNoSlicesFallsBack() {
        fetcher[manifestUrl] = .json(["slices": ["BAD", 3]])
        assertFallback(run(["SLICES": true]), reason: "no-slices", file: "examplepub.json", ms: nil)
    }

    func testFirstSliceMissingFallsBack() {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .http(500)
        assertFallback(run(["SLICES": true]), reason: "fetch", file: "s-a1-avif", ms: "7")
    }

    func testFirstSliceTimeoutFallsBack() {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .timeout
        assertFallback(run(["SLICES": true]), reason: "timeout", file: "s-a1-avif", ms: "7")
    }

    func testEmptyFirstSliceFallsBack() {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile([]))
        assertFallback(run(["SLICES": true]), reason: "empty", file: "s-a1-avif", ms: nil)
    }

    // MARK: Local cars

    private let cars: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
    private var carManifest: String { cdn + "vehicles/examplecars/states/tx.json" }

    func testCarsFromTheStatesSliceInsertedEveryNth() {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "TX", "slices": ["examplecars-tx-1", "examplecars-tx-2", "examplecars-tx-3"]])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile(["c1", "c2", "3"], extra: ["locationText": "Dublin, OH"]))
        let load = run(cars)
        XCTAssertEqual(ids(load.listings), ["1", "c1", "2", "c2", "3", "4", "5", "6"], "inserted, never in place of a feed listing")
        XCTAssertEqual(load.origins["c1"], .local(.cars, "examplecars-tx-1"))
        XCTAssertNil(load.origins["3"], "a car already in the feed is the feed's")
        XCTAssertEqual(load.sliceReads, [.cars: "ok"])
        XCTAssertEqual(load.steps.picked, ["examplecars-tx-1": "examplecars:tx", "examplecars-tx-2": "examplecars:tx", "examplecars-tx-3": "examplecars:tx"])
        XCTAssertEqual(load.listings[1].locationText, "Dublin, OH")
        XCTAssertTrue(reporter.failures.isEmpty)
        XCTAssertEqual(fetcher.timeouts, [1.0, 1.0])
    }

    func testCarsFallBackToThisHoursNumberedFile() {
        // rotationSlice(80, the reader, 0) is 15 (vectors).
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(feedFile(["c9"]))
        let load = run(cars)
        XCTAssertEqual(ids(load.listings), ["1", "c9", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["c9"], .local(.cars, "examplecars-tx-15"))
        XCTAssertEqual(load.sliceReads, [.cars: "m404"])
        XCTAssertTrue(reporter.failures.isEmpty, "a missing manifest is a normal skip")
    }

    func testBrokenCarManifestIsReported() {
        fetcher[carManifest] = .http(503)
        XCTAssertEqual(run(cars).sliceReads, [.cars: "m5xx"])
        XCTAssertEqual(reporter.codes, ["localized.slice.http"])
        XCTAssertEqual(reporter.failures.first?.context, ["kind": "cars", "stage": "manifest"])
        XCTAssertEqual(reporter.failures.first?.httpStatus, 503)
    }

    func testCarManifestNotJSONIsReported() {
        fetcher[carManifest] = .bad
        XCTAssertEqual(run(cars).sliceReads, [.cars: "mbad"])
        XCTAssertEqual(reporter.codes, ["localized.slice.parse"])
    }

    func testCarManifestForAnotherStateReadsNone() {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "OR", "slices": ["examplecars-or-1"]])
        XCTAssertEqual(run(cars).sliceReads, [.cars: "mnone"])
    }

    func testCarSliceMissingOrEmpty() {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "tx", "slices": ["examplecars-tx-1"]])
        XCTAssertEqual(run(cars).sliceReads, [.cars: "s404"])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile([]))
        XCTAssertEqual(run(cars).sliceReads, [.cars: "sempty"])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .network
        XCTAssertEqual(run(cars).sliceReads, [.cars: "snet"])
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testBrokenNumberedFileIsReportedAndTheFeedShown() {
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .http(500)
        XCTAssertEqual(ids(run(cars).listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(reporter.codes, ["localized.fetch.http"])
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .bad
        _ = run(cars)
        XCTAssertEqual(reporter.codes, ["localized.fetch.http", "localized.fetch.parse"])
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .network
        _ = run(cars)
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(["result": ["nope": 1]])
        _ = run(cars)
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .timeout
        XCTAssertEqual(ids(run(cars).listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(reporter.codes, ["localized.fetch.http", "localized.fetch.parse", "localized.fetch.network", "localized.parse.invalid"],
                       "a slow file is a normal skip")
    }

    func testANumberedFileThatFailsIsTriedOnceMoreFresh() {
        let numbered = cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"
        for first: SellwildFetchOutcome in [.http(503), .network, .timeout, .bad] {
            setUp()
            fetcher.queue(numbered, [first])
            fetcher[numbered] = .json(feedFile(["c9"]))
            XCTAssertEqual(ids(run(cars).listings), ["1", "c9", "2", "3", "4", "5", "6"])
            XCTAssertEqual(zip(fetcher.requested, fetcher.fresh).filter { $0.0 == numbered }.map { $0.1 }, [false, true])
            XCTAssertTrue(reporter.failures.isEmpty, "a retry that works reports nothing")
        }
    }

    func testANumberedFile4xxIsNotRetried() {
        let numbered = cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"
        fetcher.queue(numbered, [.http(410)])
        fetcher[numbered] = .json(feedFile(["c9"]))
        XCTAssertEqual(ids(run(cars).listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(fetcher.requested.filter { $0 == numbered }.count, 1)
        XCTAssertEqual(reporter.codes, ["localized.fetch.http"])
    }

    func testNoStateNoCars() {
        let load = run(cars, geo: nil)
        XCTAssertTrue(fetcher.requested.isEmpty)
        XCTAssertTrue(load.sliceReads.isEmpty)
    }

    func testAStateThatNamesNoManifestReadsNone() {
        let load = run(cars, geo: "XX1")
        XCTAssertEqual(load.sliceReads, [.cars: "mnone"])
        XCTAssertEqual(fetcher.requested, [cdn + "vehicles/examplecars/vehicles-img-data-sm-xx1-15.json"])
    }

    // MARK: Sports

    private let sports: [String: Any] = ["LOCALIZED_LISTINGS": [
        "baseUrl": "https://cache.sellwild.com/", "urlTemplate": "sports-img-data-sm-{state}.json", "frequency": 50,
    ]]
    private var sportsManifest: String { cdn + "sports-slices/states/tx.json" }

    func testSportsFromTheStatesSliceShuffledInNeverReplacing() {
        fetcher[sportsManifest] = .json(["v": 1, "lane": "sports", "state": "tx", "slices": ["sports-tx-1", "sports-tx-2"]])
        fetcher[cdn + "sports-slices/s/sports-tx-2.json"] = .json(feedFile(["p1", "p2", "1"]))
        let load = run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "p2", "2", "p1", "3", "4", "5", "6"])
        XCTAssertEqual(Set(ids(load.listings)).count, load.listings.count, "no listing twice")
        XCTAssertEqual(load.origins["p1"], .local(.local, "sports-tx-2"))
        XCTAssertEqual(load.sliceReads, [.local: "ok"])
        XCTAssertEqual(load.steps.picked, ["sports-tx-2": "sports:tx"])
    }

    func testSportsFallBackToTheNumberedFileAtTheReadersPlace() {
        // sliceStart(100) is 83: file 84.
        fetcher[cdn + "sports-img-data-sm-tx-84.json"] = .json(feedFile(["p5"]))
        let load = run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "p5", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["p5"], .local(.local, "tx-84"))
        XCTAssertEqual(load.steps.picked, ["tx-84": "sports:tx"])
        XCTAssertEqual(load.sliceReads, [.local: "m404"])
    }

    func testSportsFallBackToTheStateFileLast() {
        fetcher[cdn + "sports-img-data-sm-tx.json"] = .json(feedFile(["p7"]))
        let load = run(sports)
        XCTAssertEqual(ids(load.listings), ["1", "p7", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["p7"], .local(.local, "tx"))
        XCTAssertEqual(fetcher.requested, [sportsManifest, cdn + "sports-img-data-sm-tx-84.json", cdn + "sports-img-data-sm-tx.json"])
    }

    func testOtherLocalFilesReadTheStateFileOnly() {
        var other = sports
        other["LOCALIZED_LISTINGS"] = ["baseUrl": "https://cache.sellwild.com", "urlTemplate": "other-{state}.json", "frequency": "50", "slices": 4]
        // With `slices` set, this hour's numbered file (rotationSlice).
        let n = SellwildFeedSlices.rotationSlice(slices: 4, readerId: uid, nowMs: 0, rng: { 0 })!
        fetcher[cdn + "other-tx-\(n).json"] = .json(feedFile(["o1"]))
        let load = run(other)
        XCTAssertEqual(ids(load.listings), ["1", "o1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["o1"], .local(.local, "tx-\(n)"))
        XCTAssertTrue(load.sliceReads.isEmpty)
    }

    func testSportsOffAtZeroFrequencyOrWithNoState() {
        var off = sports
        off["LOCALIZED_LISTINGS"] = ["baseUrl": "https://cache.sellwild.com/", "urlTemplate": "sports-img-data-sm-{state}.json", "frequency": 0]
        _ = run(off)
        _ = run(sports, geo: nil)
        XCTAssertTrue(fetcher.requested.isEmpty)
    }

    func testForcedStateWins() {
        var forced = sports
        forced["LOCALIZED_LISTINGS"] = ["baseUrl": "https://cache.sellwild.com/", "urlTemplate": "sports-img-data-sm-{state}.json",
                                        "frequency": 50, "forceState": "al"]
        _ = run(forced)
        XCTAssertEqual(fetcher.requested.first, cdn + "sports-slices/states/al.json")
    }

    // MARK: Together

    func testSlicesThenSportsThenCars() {
        fetcher[manifestUrl] = .json(["slices": ["s-a1"]])
        fetcher[cdn + "slices/s-a1-avif"] = .json(feedFile(["a", "b", "c", "d"]))
        fetcher[cdn + "sports-img-data-sm-tx-84.json"] = .json(feedFile(["p1"]))
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(feedFile(["c1"]))
        var remote = sports.merging(cars) { $1 }
        remote["SLICES"] = true
        let load = run(remote)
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
        StubURLProtocol.reset()
    }

    func testFetcherAnswersOnceWithTheReply() {
        StubURLProtocol.enqueue("https://cache.example/a.json", status: 200, body: "{\"slices\":[\"s-a1\"]}")
        let fetcher = SellwildURLSessionFetcher(session: StubURLProtocol.session())
        let done = expectation(description: "answered")
        fetcher.fetchJSON(URL(string: "https://cache.example/a.json")!, timeout: 2) { outcome, _ in
            XCTAssertEqual(SellwildFeedSlices.manifestSliceIds(outcome.json), ["s-a1"])
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    func testFetcherTimesOutAFileThatNeverAnswers() {
        let fetcher = SellwildURLSessionFetcher(session: StubURLProtocol.session())
        let done = expectation(description: "timed out")
        fetcher.fetchJSON(URL(string: "https://cache.example/slow.json")!, timeout: 0.1) { outcome, ms in
            if case .timeout = outcome {} else { XCTFail("expected a timeout, got \(outcome)") }
            XCTAssertGreaterThanOrEqual(ms, 90)
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    func testFetcherReportsHttpAndBadBodies() {
        StubURLProtocol.enqueue("https://cache.example/b.json", status: 500, body: "{}")
        StubURLProtocol.enqueue("https://cache.example/c.json", status: 200, body: "<html>")
        let fetcher = SellwildURLSessionFetcher(session: StubURLProtocol.session())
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
