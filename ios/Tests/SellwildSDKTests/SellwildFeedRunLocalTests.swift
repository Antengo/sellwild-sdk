import XCTest
@testable import SellwildSDK

/// The sports and cars, mixed in once within 2000 ms of the cards.
final class SellwildFeedRunLocalTests: FeedRunTestCase {

    private var both: [String: Any] { cars.merging(sports) { $1 } }

    func testTheyAreAskedForTogetherAtTheStart() {
        start(both.merging(slices) { $1 })
        XCTAssertEqual(files.urls.count, 3, "\(files.urls)")
        XCTAssertEqual(files.asked.filter { !$0.url.contains(pubs) }.map(\.timeout), [1, 1])
    }

    func testTheyAreMixedInOnceAllOfThemAreIn() throws {
        start(both)
        try answerFeed(["1", "2"])
        XCTAssertEqual(drawn, ["cards 1 2"], "the cards do not wait")
        answerCars(["c1"])
        XCTAssertEqual(drawn.count, 1, "the sports have time left")
        clock.advance(to: 1.999)
        answerSports(["p1"])
        XCTAssertEqual(drawn, ["cards 1 2", "mix cars=c1 local=p1"])
        XCTAssertEqual(reads, ["cars ok", "local ok"])
        clock.advance(to: 60)
        XCTAssertEqual(drawn.count, 2, "once")
    }

    func testTheClockStartsWhenTheCardsComeAndALateFileIsLeftOut() throws {
        start(both)
        clock.advance(to: 4)
        try answerFeed(["1", "2"])
        answerCars(["c1"])
        answer(sportsStates, .json(["v": 1, "lane": "sports", "state": "tx", "slices": ["sport-1"]]))
        clock.advance(to: 5.999)
        XCTAssertEqual(drawn, ["ads", "cards 1 2"])
        clock.advance(to: 6)
        XCTAssertEqual(drawn, ["ads", "cards 1 2", "mix cars=c1"])
        XCTAssertEqual(reads, ["cars ok", "local sto"], "given up on its slice")
        XCTAssertEqual(files.urls, [], "called off")
        XCTAssertTrue(clock.pending.isEmpty)
    }

    func testNoneInTimeMixesNothing() throws {
        start(both)
        try answerFeed(["1"])
        clock.advance(to: 2)
        XCTAssertEqual(drawn, ["cards 1"])
        XCTAssertEqual(reads.sorted(), ["cars mto", "local mto"])
        XCTAssertEqual(files.urls, [])
    }

    func testTheOnesThatWereFasterThanTheCardsGoUpWithThem() throws {
        start(both)
        answerCars(["c1"])
        answerSports(["p1"])
        try answerFeed(["1", "2", "3"])
        XCTAssertEqual(drawn, ["cards 1 c1 p1 2 3"], "one draw")
        XCTAssertEqual(cards?.origins["c1"], .local(.cars, "car-1"))
        XCTAssertEqual(cards?.sliceReads, [.cars: "ok", .local: "ok"])
        XCTAssertEqual(reads, [])
        XCTAssertTrue(clock.pending.isEmpty)
    }

    /// The house cards' files are asked for by a card, not by the mix.
    func testTheHouseCarsComeWithTheCards() throws {
        start(both)
        try answerFeed(["1"])
        XCTAssertNotNil(cards?.houseCars)
        clock.advance(to: 2)
        var got: [SellwildListing]?
        cards?.houseCars?.whenReady { got = $0 }
        clock.advance(to: 3.5)
        XCTAssertEqual(got?.count, 0)
    }

    func testTheManifestsReplySaysWhereTheReaderIs() {
        geo = nil
        start(cars.merging(slices) { $1 })
        XCTAssertEqual(files.urls.count, 1, "no state yet: no cars")
        answer(pubs, manifest(["s-a1"]), headers: ["CloudFront-Viewer-Country-Region": "TX"])
        XCTAssertEqual(files.urls.count, 2, "\(files.urls)")
        answerCars(["c1"])
        answer("/slices/s-a1-avif", .json(feedFile(["a", "b"])))
        XCTAssertEqual(drawn, ["cards a c1 b"])
    }

    func testTheFeedsReplyCanSayItToo() throws {
        geo = nil
        start(cars)
        XCTAssertEqual(files.urls, [])
        geo = "TX"
        try answerFeed(["1", "2"])
        XCTAssertEqual(files.urls.count, 1)
        answerCars(["c1"])
        XCTAssertEqual(drawn, ["cards 1 2", "mix cars=c1"])
    }

    func testNoStateNoCars() throws {
        geo = nil
        start(cars)
        try answerFeed(["1"])
        XCTAssertEqual(files.urls, [])
        XCTAssertNil(cards?.houseCars)
        XCTAssertTrue(clock.pending.isEmpty)
    }

    func testALoadThatIsCalledOffSaysNothingMore() throws {
        let everything = both.merging(slices) { $1 }
        // Before the cards.
        start(everything)
        run?.cancel()
        settle(loader)
        XCTAssertEqual(files.urls, [])
        XCTAssertEqual(files.cancelled.count, 3)
        clock.advance(to: 60)
        XCTAssertTrue(feed.asks.isEmpty)
        XCTAssertEqual(drawn, [])

        // After them.
        setUp()
        start(both)
        try answerFeed(["1"])
        answerCars(["c1"])
        run?.cancel()
        settle(loader)
        clock.advance(to: 60)
        XCTAssertEqual(drawn, ["cards 1"])
        XCTAssertEqual(files.urls, [])
    }

    func testANumberedFilesRetryIsNotSentOnceTheLoadIsCalledOff() {
        start(cars, fileRetryDelay: 0.05)
        answer(carStates, .http(404))
        XCTAssertTrue(files.answer("vehicles-img-data-sm-tx-", .http(503)))
        loader.queue.sync {}
        run?.cancel()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        XCTAssertEqual(files.asked.count, 2)
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testAFileReadWhenTheLoadIsCalledOffIsDropped() throws {
        start(cars)
        try answerFeed(["1", "2"])
        answer(carStates, .http(404))
        XCTAssertTrue(files.answer("vehicles-img-data-sm-tx-", .json(feedFile(["c1"]))))
        loader.queue.sync {}
        run?.cancel()
        settle(loader)
        XCTAssertEqual(drawn, ["cards 1 2"])
    }

    func testAnAnswerOnItsWayWhenTheLoadIsCalledOffIsDropped() {
        start(both.merging(slices) { $1 })
        XCTAssertTrue(files.answer(pubs, .http(503)))
        XCTAssertTrue(files.answer(carStates, .http(503)))
        run?.cancel()
        settle(loader)
        XCTAssertEqual(drawn, [])
        XCTAssertEqual(reads, [])
        XCTAssertTrue(feed.asks.isEmpty)
    }
}
