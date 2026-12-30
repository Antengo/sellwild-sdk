import XCTest
@testable import SellwildSDK

/// The pure parity pieces' branches the vectors do not reach.
final class SellwildFeedParityUnitTests: XCTestCase {

    // MARK: JS values

    func testJSNumberAndFlag() {
        XCTAssertEqual(SellwildJSValue.number(nil), 0)
        XCTAssertEqual(SellwildJSValue.number(NSNull()), 0)
        XCTAssertEqual(SellwildJSValue.number(" 2 "), 2)
        XCTAssertEqual(SellwildJSValue.number(""), 0)
        XCTAssertTrue(SellwildJSValue.number("x").isNaN)
        XCTAssertTrue(SellwildJSValue.number([1]).isNaN)
        XCTAssertEqual(SellwildJSValue.number(true), 1)
        XCTAssertEqual(SellwildJSValue.number(NSNumber(value: false)), 0)
        XCTAssertNil(SellwildJSValue.numeric(true))
        XCTAssertNil(SellwildJSValue.numeric("x"))
        XCTAssertEqual(SellwildJSValue.numeric("12.5"), 12.5)

        XCTAssertTrue(SellwildJSValue.flag(true))
        XCTAssertTrue(SellwildJSValue.flag("true"))
        XCTAssertTrue(SellwildJSValue.flag(1))
        XCTAssertFalse(SellwildJSValue.flag(false))
        XCTAssertFalse(SellwildJSValue.flag(" Off "))
        XCTAssertFalse(SellwildJSValue.flag("0"))
        XCTAssertFalse(SellwildJSValue.flag(""))
        XCTAssertFalse(SellwildJSValue.flag(0))
        XCTAssertFalse(SellwildJSValue.flag(nil))
    }

    func testMatchesWholeStringOnly() {
        XCTAssertTrue(SellwildJSValue.matches("s-a1", "^s-[a-z0-9]{1,12}$"))
        XCTAssertFalse(SellwildJSValue.matches("s-a1\n", "^s-[a-z0-9]{1,12}$"))
        XCTAssertEqual(SellwildJSValue.urlFileName("https://x.example/slices/pubs/examplepub.json?a=1#b"),
                       "examplepub.json")
        XCTAssertEqual(SellwildJSValue.urlFileName("nofolder"), "nofolder")
    }

    // MARK: Hash

    func testBaseDigits() {
        XCTAssertEqual(SellwildFeedHash.baseDigits(0, base: 36, width: 6), "000000")
        XCTAssertEqual(SellwildFeedHash.baseDigits(255, base: 16, width: 1), "ff")
        XCTAssertEqual(SellwildFeedHash.baseDigits(255, base: 99, width: 0), "ff", "a base outside 2-36 reads as 16")
    }

    // MARK: Slices

    func testSlicesSwitchAndCount() {
        XCTAssertTrue(SellwildFeedSlices.isOn(["SLICES": true]))
        XCTAssertTrue(SellwildFeedSlices.isOn(["SLICES": "1"]))
        XCTAssertFalse(SellwildFeedSlices.isOn(["SLICES": "false"]))
        XCTAssertFalse(SellwildFeedSlices.isOn(nil))
        XCTAssertEqual(SellwildFeedSlices.sliceCountOf(-3), 1)
        XCTAssertTrue(SellwildFeedSlices.isPubCode("examplepub"))
        XCTAssertFalse(SellwildFeedSlices.isPubCode("bad code"))
        XCTAssertFalse(SellwildFeedSlices.isPubCode(""))
        XCTAssertEqual(SellwildFeedSlices.cacheBase("nofolder"), "")
        XCTAssertEqual(SellwildFeedSlices.cacheBase("https://cache.example/a/feed?x=/y"), "https://cache.example/a")
    }

    func testStepSlicesEdges() {
        XCTAssertEqual(SellwildFeedSlices.stepSlices([], start: 3, step: 2, n: 2), [])
        XCTAssertEqual(SellwildFeedSlices.stepSlices(["s-a", "s-b"], start: 0, step: -5, n: 1), ["s-a"],
                       "a negative step reads as 0")
        XCTAssertEqual(SellwildFeedSlices.stepSlices(["s-a", "s-b"], start: -1, step: 0, n: 1), ["s-b"])
        XCTAssertEqual(SellwildFeedSlices.sliceStart(count: 0, readerId: "x", rng: { 0.5 }), 0)
        XCTAssertEqual(SellwildFeedSlices.sliceStart(count: 4, readerId: "   ", rng: { 0.5 }), 2, "a blank id is no id")
        XCTAssertEqual(SellwildFeedSlices.sliceStart(count: 4, readerId: nil, rng: { .nan }), 0)
        XCTAssertEqual(SellwildFeedSlices.sliceStart(count: 4, readerId: nil, rng: { -0.25 }), 3, "never below 0")
    }

    func testJoinSlicesLeavesOutOneThatIsNotIn() {
        typealias File = SellwildFeedSlices.SliceFile<String>
        let late = File(id: "s-1", listings: nil, rv: nil)
        let out = SellwildFeedSlices.joinSlices([late, File(id: "s-2", listings: ["a", "b"], rv: "7")], rv: nil,
                                                code: "examplepub", id: { $0 })
        XCTAssertEqual(out.listings, ["a", "b"])
        XCTAssertEqual(out.origins, ["a": "s-2", "b": "s-2"])
        XCTAssertEqual(out.tag.swr, "s-1", "the view is counted for the first")
        XCTAssertEqual(out.tag.swv, "", "which has no version")
    }

    func testRotationSliceEdges() {
        XCTAssertNil(SellwildFeedSlices.rotationSlice(slices: nil, readerId: "a", nowMs: 0, rng: { 0 }))
        XCTAssertEqual(SellwildFeedSlices.rotationSlice(slices: 10, readerId: nil, nowMs: 0, rng: { 0.35 }), 4)
        XCTAssertEqual(SellwildFeedSlices.rotationSlice(slices: 10, readerId: nil, nowMs: 3_600_000, rng: { 0.35 }), 5,
                       "one file on each hour")
    }

    func testFeedTagClickTag() {
        XCTAssertEqual(SellwildFeedTag.base(rv: "d0").clickTag,
                       SellwildFeedHash.feedTag(experiment: "base", arm: "control", rv: "d0"))
        XCTAssertEqual(SellwildFeedTag(rv: "d0").clickTag,
                       SellwildFeedHash.feedTag(experiment: "base", arm: "control", rv: "d0"),
                       "no experiment: the file's rv")
        XCTAssertEqual(SellwildFeedTag(swx: "slices", swr: "s-a1", swv: nil, rv: "ignored").clickTag,
                       SellwildFeedHash.feedTag(experiment: "slices", arm: "s-a1", rv: ""))
    }

    // MARK: State slices

    func testStateSliceUrls() {
        XCTAssertNil(SellwildStateSlices.carManifestUrl(lane: "Bad Lane", state: "TX"))
        XCTAssertNil(SellwildStateSlices.carManifestUrl(lane: "examplecars", state: "TEX"))
        XCTAssertNil(SellwildStateSlices.carSliceUrl(lane: "examplecars", id: "Bad Id"))
        XCTAssertNil(SellwildStateSlices.carSliceLightUrl(lane: "examplecars", id: "Bad Id"))
        let base = "https://cache.sellwild.com"
        let sports = SellwildStateSlices.sportsTemplate
        XCTAssertEqual(SellwildStateSlices.sportsManifestUrl(baseUrl: base, urlTemplate: sports, state: "OR"),
                       "https://cache.sellwild.com/sports-slices/states/or.json")
        XCTAssertEqual(SellwildStateSlices.sportsSliceUrl(baseUrl: base + "/", urlTemplate: sports, id: "sports-or-1"),
                       "https://cache.sellwild.com/sports-slices/s/sports-or-1.json")
        XCTAssertNil(SellwildStateSlices.sportsManifestUrl(baseUrl: base, urlTemplate: "other-{state}.json",
                                                           state: "OR"))
        XCTAssertNil(SellwildStateSlices.sportsSliceUrl(baseUrl: base, urlTemplate: sports, id: "-bad"))
        XCTAssertEqual(SellwildStateSlices.cacheUrl(baseUrl: "https://a.example/", urlTemplate: "/f-{STATE}.json",
                                                    state: "TX", slice: 7),
                       "https://a.example/f-tx-7.json")
        XCTAssertEqual(SellwildStateSlices.cacheUrl(baseUrl: "https://a.example", urlTemplate: "f-{state}.json",
                                                    state: "TX", slice: nil),
                       "https://a.example/f-tx.json")
        XCTAssertEqual(SellwildStateSlices.cacheUrl(baseUrl: "https://a.example/", urlTemplate: "f-{state}.json",
                                                    state: "TX", slice: nil),
                       "https://a.example/f-tx.json")
        XCTAssertNil(SellwildStateSlices.localFileId(state: "!!", slice: nil))
        XCTAssertNil(SellwildStateSlices.localCarsFileId(lane: "Bad", state: "tx", slice: 1))
    }

    func testManifestSlicesRejects() {
        XCTAssertNil(SellwildStateSlices.manifestSlices(["v": true, "lane": "x", "state": "tx", "slices": ["a"]],
                                                        lane: "x", state: "tx"))
        XCTAssertNil(SellwildStateSlices.manifestSlices(["v": 1, "lane": "x", "state": "tx", "slices": ["Bad Id"]],
                                                        lane: "x", state: "tx"))
        XCTAssertNil(SellwildStateSlices.manifestSlices(["v": 1, "lane": "x", "state": "tx"], lane: "x", state: "tx"))
        XCTAssertNil(SellwildStateSlices.manifestSlices([["v": 1]], lane: "x", state: "tx"))
        XCTAssertEqual(SellwildStateSlices.manifestSlices(["v": 1, "lane": "x", "state": "TX", "slices": ["a-1", 3]],
                                                          lane: "x", state: "tx"),
                       ["a-1"])
    }

    func testCarPercentAndLanes() {
        XCTAssertEqual(SellwildStateSlices.localCarsPercent("true"), 10)
        XCTAssertEqual(SellwildStateSlices.localCarsPercent(false), 0)
        XCTAssertEqual(SellwildStateSlices.localCarsPercent(250), 100)
        XCTAssertEqual(SellwildStateSlices.localCarsPercent("x"), 0)
        XCTAssertEqual(SellwildStateSlices.localCarLanes("not json"), [])
        XCTAssertEqual(SellwildStateSlices.localCarLanes([["lane": "a", "percent": 80], ["lane": "a", "percent": 80],
                                                          "x"]),
                       [SellwildCarLane(lane: "a", percent: 100)])
        XCTAssertNil(SellwildStateSlices.localCarsIntegration([], rng: { 0 }))
        let one = SellwildStateSlices.localCarsIntegration([["lane": "examplecars", "percent": 20]], rng: {
            XCTFail("one lane: no draw")
            return 0
        })
        XCTAssertEqual(one?.lane, "examplecars")
        XCTAssertEqual(one?.frequency, 20)
    }

    func testInsertNeverReplacesNorRepeats() {
        let feed = (1...8).map(String.init)
        let out = SellwildStateSlices.insertEveryNth(feed, ["a", "a", "3", "b"], everyN: 3, id: { $0 })
        XCTAssertEqual(out, ["1", "2", "a", "3", "4", "b", "5", "6", "7", "8"])
        XCTAssertEqual(SellwildStateSlices.insertEveryNth([String](), ["a"], everyN: 1, id: { $0 }), [])
        XCTAssertEqual(SellwildStateSlices.insertEveryNth(["1"], [String](), everyN: 1, id: { $0 }), ["1"])
        // A secondary item with no id is left out.
        XCTAssertEqual(SellwildStateSlices.insertEveryNth(["1", "2"], ["", "b"], everyN: 1,
                                                          id: { $0.isEmpty ? nil : $0 }),
                       ["b", "1", "2"])
    }

    func testInsertShuffledShufflesThenInserts() {
        // rng 0 always swaps with index 0: [a, b, c] -> [b, c, a].
        let out = SellwildStateSlices.insertShuffled(["1", "2", "3", "4"], ["a", "b", "c"], everyN: 2,
                                                     rng: { 0 }, id: { $0 })
        XCTAssertEqual(out, ["1", "b", "2", "c", "3", "a", "4"])
        XCTAssertEqual(Set(out).count, out.count, "no listing twice")
        XCTAssertEqual(SellwildStateSlices.shuffle([1], rng: { 0.99 }), [1])
        XCTAssertEqual(SellwildStateSlices.shuffle(["a", "b", "c"], rng: { .nan }), ["b", "c", "a"], "as 0")
    }

    func testReadCodes() {
        XCTAssertNil(SellwildStateSlices.readCode(.json([:]), stage: "m"))
        XCTAssertEqual(SellwildStateSlices.readCode(.timeout, stage: "m"), "mto")
        XCTAssertEqual(SellwildStateSlices.readCode(.network, stage: "s"), "snet")
        XCTAssertEqual(SellwildStateSlices.readCode(.bad, stage: "s"), "sbad")
        XCTAssertEqual(SellwildStateSlices.readCode(.http(403), stage: "m"), "m404")
        XCTAssertEqual(SellwildStateSlices.readCode(.http(404), stage: "s"), "s404")
        XCTAssertEqual(SellwildStateSlices.readCode(.http(503), stage: "m"), "m5xx")
        XCTAssertEqual(SellwildStateSlices.readCode(.http(410), stage: "s"), "s4xx")
    }

    // MARK: Fetch outcomes

    func testFetchOutcomeOfAReply() {
        let url = URL(string: "https://cache.example/x")!
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
        let fetcher = SellwildURLSessionFetcher.self
        XCTAssertNotNil(fetcher.outcome(data: Data("{\"a\":1}".utf8), response: ok, error: nil).json)
        if case .http(404) = fetcher.outcome(data: Data(), response: missing, error: nil) {} else { XCTFail("404") }
        if case .bad = fetcher.outcome(data: Data("<html>".utf8), response: ok, error: nil) {} else { XCTFail("bad") }
        if case .bad = fetcher.outcome(data: nil, response: ok, error: nil) {} else { XCTFail("empty") }
        let offline = URLError(.notConnectedToInternet)
        if case .network = fetcher.outcome(data: nil, response: nil, error: offline) {} else { XCTFail("net") }
        let timedOut = URLError(.timedOut)
        if case .timeout = fetcher.outcome(data: nil, response: nil, error: timedOut) {} else { XCTFail("timeout") }
    }

    func testABodyShorterThanItsContentLengthWasCutOff() throws {
        let url = try XCTUnwrap(URL(string: "https://cache.example/x"))
        func outcome(_ body: String?, _ headers: [String: String]) -> SellwildFetchOutcome {
            SellwildURLSessionFetcher.outcome(
                data: body.map { Data($0.utf8) },
                response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers),
                error: nil)
        }
        XCTAssertTrue(outcome("{\"a\":", ["Content-Length": "9"]).isUnanswered)
        XCTAssertTrue(outcome("", ["Content-Length": "9"]).isUnanswered)
        XCTAssertTrue(outcome(nil, ["Content-Length": "9", "Content-Encoding": "identity"]).isUnanswered)
        XCTAssertNotNil(outcome("{\"a\": 1}", ["Content-Length": "8"]).json)
        XCTAssertNotNil(outcome("{}", ["Content-Length": "900", "Content-Encoding": "gzip"]).json,
                        "a compressed body's own length")
        XCTAssertNotNil(outcome("{}", ["Content-Length": "x"]).json)
        if case .bad = outcome("{\"a\":", [:]) {} else { XCTFail("not JSON, and nothing says it was cut off") }
    }

    func testRequestsAreCancelledTogetherAndALateOneAtOnce() {
        var cancelled: [String] = []
        let requests = SellwildRequests()
        requests.add(SellwildCancel { cancelled.append("a") })
        requests.add(SellwildCancel { cancelled.append("b") })
        XCTAssertFalse(requests.isCancelled)
        requests.cancel()
        requests.cancel()
        XCTAssertEqual(cancelled, ["a", "b"], "each once")
        requests.add(SellwildCancel { cancelled.append("late") })
        XCTAssertEqual(cancelled, ["a", "b", "late"])
        XCTAssertTrue(requests.isCancelled)
    }

    func testOnceClaimsOnce() {
        let once = SellwildOnce()
        XCTAssertTrue(once.claim())
        XCTAssertFalse(once.claim())
    }
}
