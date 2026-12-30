import XCTest
@testable import SellwildSDK

/// One feed load step by step (spec/FEED-PARITY.md sections 2.7, 2.8, 3.3
/// and 8.3): every reply is given by hand and the clock is moved by hand, so
/// both sides of each time limit are seen.
class FeedRunTestCase: XCTestCase {

    /// The feed file's requests, answered by hand.
    final class HeldFeed {
        private(set) var asks: [(firstMiss: () -> Void, done: (Result<SellwildListingsResponse, Error>) -> Void)] = []
        private(set) var cancelled = 0

        func ask(_ firstMiss: @escaping () -> Void,
                 _ done: @escaping (Result<SellwildListingsResponse, Error>) -> Void) -> SellwildScheduled {
            asks.append((firstMiss, done))
            return SellwildCancel { [weak self] in self?.cancelled += 1 }
        }
    }

    /// The vectors' first reader: sliceStart is 0 of 3 and of 1, 1 of 2.
    let uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    let slices: [String: Any] = ["SLICES": true]
    let cars: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
    let sports: [String: Any] = ["LOCALIZED_LISTINGS": [
        "baseUrl": "https://cache.sellwild.com/", "urlTemplate": "sports-img-data-sm-{state}.json", "frequency": 50
    ]]
    let pubs = "/slices/pubs/examplepub.json"
    let carStates = "/vehicles/examplecars/states/tx.json"
    let sportsStates = "/sports-slices/states/tx.json"

    var files = HeldFetcher()
    var feed = HeldFeed()
    var clock = VirtualScheduler()
    var reporter = CollectingReporter()
    var store = MemoryStore()
    var geo: String?
    var loader: SellwildFeedLoader!
    var run: SellwildFeedRun?
    /// What was drawn, in order.
    var drawn: [String] = []
    var cards: SellwildFeedLoad?
    var reads: [String] = []

    override func setUp() {
        super.setUp()
        files = HeldFetcher()
        feed = HeldFeed()
        clock = VirtualScheduler()
        reporter = CollectingReporter()
        store = MemoryStore()
        geo = "TX"
        (drawn, cards, reads) = ([], nil, [])
    }

    override func tearDown() {
        run?.cancel()
        run = nil
        super.tearDown()
    }

    /// Starts a load.
    func start(_ remote: [String: Any], partnerCode: String = "examplepub", shareRoll: Double = 0,
               fileRetryDelay: TimeInterval = 0) {
        loader = SellwildFeedLoader(
            fetcher: files, store: store, reporter: reporter, uid: uid, rng: { 0 }, nowMs: { 0 },
            shareRoll: shareRoll,
            onManifestReply: { [unowned self] reply in
                self.geo = reply.value(forHTTPHeaderField: "CloudFront-Viewer-Country-Region")
            },
            fileRetryDelay: fileRetryDelay)
        let run = SellwildFeedRun(
            config: makeConfig(partnerCode: partnerCode,
                               listingsUrl: "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub",
                               remote: remote),
            loader: loader, scheduler: clock, geoState: { [unowned self] in self.geo },
            askFeed: { [unowned self] in self.feed.ask($0, $1) },
            draws: .init(
                adsAlone: { [unowned self] in self.drawn.append("ads") },
                cards: { [unowned self] load in
                    self.cards = load
                    self.drawn.append("cards " + ids(load.listings).joined(separator: " "))
                },
                mix: { [unowned self] files in
                    self.drawn.append("mix " + files.map { "\($0.kind)=" + ids($0.list).joined(separator: "+") }
                        .sorted().joined(separator: " "))
                },
                read: { [unowned self] in self.reads.append("\($0) \($1)") },
                failed: { [unowned self] _ in self.drawn.append("failed") }))
        self.run = run
        run.start()
        settle(loader)
    }

    /// Answers a file.
    func answer(_ part: String, _ outcome: SellwildFetchOutcome, headers: [String: String] = [:],
                line: UInt = #line) {
        XCTAssertTrue(files.answer(part, outcome, headers: headers), "\(part): \(files.urls)", line: line)
        settle(loader)
    }

    /// Answers the feed file's one request.
    func answerFeed(_ list: [String]?, line: UInt = #line) throws {
        XCTAssertEqual(feed.asks.count, 1, "asked for once", line: line)
        let response = try list.map {
            SellwildListingsResponse(listings: try $0.map { try makeListing($0) }, config: ["rv": "d0"],
                                     widgetCacheVersionId: nil)
        }
        feed.asks.last?.done(response.map { .success($0) } ?? .failure(URLError(.timedOut)))
        settle(loader)
    }

    func manifest(_ slices: [String]) -> SellwildFetchOutcome { .json(["rv": "r1", "slices": slices]) }

    func answerCars(_ list: [String], line: UInt = #line) {
        answer(carStates, .json(["v": 1, "lane": "examplecars", "state": "tx", "slices": ["car-1"]]), line: line)
        answer("/s/car-1.json", .json(feedFile(list)), line: line)
    }

    func answerSports(_ list: [String], line: UInt = #line) {
        answer(sportsStates, .json(["v": 1, "lane": "sports", "state": "tx", "slices": ["sport-1"]]), line: line)
        answer("/s/sport-1.json", .json(feedFile(list)), line: line)
    }

    let sliced = { (reason: String) in
        SellwildFeedTag(swx: "slices", swr: "fallback", swv: reason, swc: "examplepub")
    }
}

/// The slices come first, and the feed file stands behind them.
final class SellwildFeedRunSlicesTests: FeedRunTestCase {

    func testTheSlicesAreShownAndTheFeedIsNotAskedFor() {
        start(slices)
        XCTAssertEqual(files.asked.map(\.timeout), [15], "the manifest, at the start")
        XCTAssertTrue(feed.asks.isEmpty)
        answer(pubs, manifest(["s-a1"]))
        answer("/slices/s-a1-avif", .json(feedFile(["a", "b"])))
        XCTAssertEqual(drawn, ["cards a b"])
        XCTAssertEqual(cards?.tag, SellwildFeedTag(swx: "slices", swr: "s-a1", swv: "r1", swc: "examplepub"))
        clock.advance(to: 60)
        XCTAssertTrue(feed.asks.isEmpty)
        XCTAssertEqual(drawn, ["cards a b"])
        XCTAssertTrue(clock.pending.isEmpty)
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testTheFeedIsAskedForAt1500MsAndStandsBy() throws {
        start(slices)
        clock.advance(to: 1.499)
        XCTAssertTrue(feed.asks.isEmpty)
        XCTAssertEqual(drawn, [])
        clock.advance(to: 1.5)
        XCTAssertEqual(feed.asks.count, 1)
        XCTAssertEqual(drawn, ["ads"])
        try answerFeed(["1", "2"])
        clock.advance(to: 2.999)
        XCTAssertEqual(drawn, ["ads"], "the slices still have their time")
        answer(pubs, manifest(["s-a1"]))
        answer("/slices/s-a1-avif", .json(feedFile(["a"])))
        XCTAssertEqual(drawn, ["ads", "cards a"])
        clock.advance(to: 60)
        XCTAssertEqual(drawn, ["ads", "cards a"], "the feed is dropped")
    }

    func testTheFeedThatIsInIsShownAt3000MsAndLateSlicesAreDropped() throws {
        start(slices)
        clock.advance(to: 1.5)
        try answerFeed(["1", "2"])
        answer(pubs, manifest(["s-a1"]))
        clock.advance(to: 3)
        XCTAssertEqual(drawn, ["ads", "cards 1 2"])
        XCTAssertEqual(cards?.tag, sliced("timeout"))
        XCTAssertEqual(files.cancelled.count, 1, "the slice is called off")
        XCTAssertFalse(files.answer("/slices/s-a1-avif", .json(feedFile(["a"]))))
        settle(loader)
        XCTAssertEqual(drawn, ["ads", "cards 1 2"])
        XCTAssertTrue(reporter.failures.isEmpty, "a slow slice is counted, not reported")
        XCTAssertTrue(store.values.isEmpty)
    }

    func testAfter3000MsWhicheverComesFirstIsShown() throws {
        start(slices)
        clock.advance(to: 5)
        XCTAssertEqual(drawn, ["ads"])
        answer(pubs, manifest(["s-a1"]))
        answer("/slices/s-a1-avif", .json(feedFile(["a"])))
        XCTAssertEqual(drawn, ["ads", "cards a"])
        XCTAssertEqual(feed.cancelled, 1)
        try answerFeed(["1"])
        XCTAssertEqual(drawn, ["ads", "cards a"])

        setUp()
        start(slices)
        clock.advance(to: 5)
        try answerFeed(["1"])
        XCTAssertEqual(drawn, ["ads", "cards 1"])
        XCTAssertEqual(cards?.tag, sliced("timeout"))
        XCTAssertEqual(files.urls, [])
    }

    func testAMissAsksForTheFeedAtOnceAndShowsItWhenItComes() throws {
        start(slices)
        clock.advance(to: 0.2)
        answer(pubs, .http(503))
        XCTAssertEqual(drawn, ["ads"], "no cards for a while: the ads go up alone")
        XCTAssertEqual(feed.asks.count, 1)
        clock.advance(to: 2)
        XCTAssertEqual(feed.asks.count, 1, "asked for once")
        try answerFeed(["1"])
        XCTAssertEqual(drawn.last, "cards 1", "nothing else to wait for")
        XCTAssertEqual(cards?.tag, sliced("manifest"))
        XCTAssertEqual(reporter.codes, ["feed.slice.missing"])
    }

    func testAMissAfterTheFeedIsInShowsItAtOnce() throws {
        start(slices)
        clock.advance(to: 1.6)
        try answerFeed(["1"])
        answer(pubs, manifest(["s-a1"]))
        answer("/slices/s-a1-avif", .json(feedFile([])))
        XCTAssertEqual(drawn.last, "cards 1")
        XCTAssertEqual(cards?.tag, sliced("empty"))
    }

    func testAFeedThatFailsIsNoReasonToStopWaitingForTheSlices() throws {
        start(slices)
        clock.advance(to: 1.5)
        try answerFeed(nil)
        clock.advance(to: 10)
        XCTAssertEqual(drawn, ["ads"])
        answer(pubs, manifest(["s-a1"]))
        answer("/slices/s-a1-avif", .json(feedFile(["a"])))
        XCTAssertEqual(drawn, ["ads", "cards a"])
    }

    func testBothMissingFailsTheLoadOnce() throws {
        start(slices)
        clock.advance(to: 1.5)
        try answerFeed(nil)
        answer(pubs, .http(404))
        XCTAssertEqual(drawn.filter { $0 == "failed" }.count, 1)
        clock.advance(to: 60)
        XCTAssertEqual(drawn.last, "failed")
        XCTAssertTrue(clock.pending.isEmpty)
    }

    func testTheExtrasGetWhatIsLeftOf3000Ms() throws {
        for late in [false, true] {
            setUp()
            start(slices.merging(["SLICE_COUNT": 2]) { $1 })
            answer(pubs, manifest(["s-a1", "s-b2", "s-c3"]))
            answer("/slices/s-a1-avif", .json(feedFile(["a", "b"])))
            clock.advance(to: 2.999)
            XCTAssertTrue(feed.asks.isEmpty, "the first slice is here: there will be cards")
            XCTAssertEqual(drawn, ["ads"])
            if late { clock.advance(to: 3); settle(loader) }
            if !late { answer("/slices/s-b2-avif", .json(feedFile(["c"]))) }
            XCTAssertEqual(drawn, ["ads", late ? "cards a b" : "cards a c b"])
            XCTAssertEqual(files.urls, [])
        }
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testAFirstSliceThatComesAfterTheExtrasTimeIsShownWithoutThem() {
        start(slices.merging(["SLICE_COUNT": 2]) { $1 })
        answer(pubs, manifest(["s-a1", "s-b2", "s-c3"]))
        clock.advance(to: 3.5)
        answer("/slices/s-a1-avif", .json(feedFile(["a"])))
        XCTAssertEqual(drawn, ["ads", "cards a"])
    }

    /// The first request of a load can meet a connection that died.
    func testNoAnswerIsAskedOnceMoreAtOncePastTheCache() {
        start(slices)
        answer(pubs, .network)
        XCTAssertEqual(files.asked.map(\.fresh), [false, true])
        XCTAssertEqual(clock.now, 0, "at once")
        XCTAssertEqual(drawn, [], "not missed yet")
        answer(pubs, .network)
        XCTAssertEqual(files.asked.count, 2)
        XCTAssertEqual(drawn, ["ads"])
        XCTAssertEqual(reporter.failures.map { $0.context["reason"] }, ["manifest"])
    }

    func testNoPartnerCodeIsAFallbackThatAsksForTheFeedAtOnce() throws {
        start(slices, partnerCode: "bad code!")
        XCTAssertEqual(files.urls, [])
        try answerFeed(["1"])
        XCTAssertEqual(drawn, ["cards 1"])
        XCTAssertEqual(cards?.tag, SellwildFeedTag(swx: "slices", swr: "fallback", swv: "no-code", swc: ""))
        XCTAssertEqual(reporter.failures.map { $0.context["reason"] }, ["no-code"])
    }

    func testAReaderWithoutSlicesGetsTheFeedAtOnce() throws {
        start(slices.merging(["SLICES_SHARE": 0]) { $1 })
        XCTAssertEqual(files.urls, [])
        clock.advance(to: 1.499)
        XCTAssertEqual(drawn, [])
        clock.advance(to: 1.5)
        XCTAssertEqual(drawn, ["ads"])
        clock.advance(to: 9)
        try answerFeed(["1"])
        XCTAssertEqual(drawn, ["ads", "cards 1"])
        XCTAssertEqual(cards?.tag, .base(rv: "d0"))
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testTheFeedsFirstMissDrawsTheAdsAndItsLastFails() throws {
        start([:])
        feed.asks.first?.firstMiss()
        XCTAssertEqual(drawn, ["ads"])
        try answerFeed(nil)
        XCTAssertEqual(drawn, ["ads", "failed"])
        feed.asks.first?.firstMiss()
        try answerFeed(["1"])
        XCTAssertEqual(drawn, ["ads", "failed"], "settled")
    }
}
