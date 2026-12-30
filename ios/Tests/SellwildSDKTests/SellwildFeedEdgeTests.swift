import XCTest
@testable import SellwildSDK

/// Edge cases of the feed's pure pieces that the vectors and the end to end
/// tests do not reach: odd JSON, empty ids, a house car loader that goes away
/// before its files come back.
final class SellwildFeedEdgeTests: XCTestCase {

    // MARK: JS values

    func testNumericRefusesNonFiniteNumbersAndOtherTypes() {
        XCTAssertNil(SellwildJSValue.numeric(NSNumber(value: Double.nan)))
        XCTAssertNil(SellwildJSValue.numeric(NSNumber(value: Double.infinity)))
        XCTAssertNil(SellwildJSValue.numeric(["1"]))
        XCTAssertEqual(SellwildJSValue.numeric(NSNumber(value: 2.5)), 2.5)
        XCTAssertEqual(SellwildJSValue.number(true), 1, "a Swift Bool is a number")
        XCTAssertEqual(SellwildJSValue.number(false), 0)
    }

    func testListingIdIsNilForAnEmptyId() throws {
        XCTAssertNil(SellwildJSValue.listingId(try makeListing("")))
        XCTAssertEqual(SellwildJSValue.listingId(try makeListing("7")), "7")
    }

    // MARK: Feed files

    func testFeedFileResultIsTheResultObjectElseTheFile() {
        XCTAssertEqual(SellwildAPIClient.feedFileResult(["result": ["rs": []]])?.keys.sorted(), ["rs"])
        XCTAssertEqual(SellwildAPIClient.feedFileResult(["rs": [], "config": [:]])?.keys.sorted(), ["config", "rs"])
        XCTAssertNil(SellwildAPIClient.feedFileResult([1]))
        XCTAssertNil(SellwildAPIClient.feedFileResult(nil))
    }

    func testFeedFileListingsLeaveOutWhatDoesNotDecode() {
        XCTAssertEqual(ids(SellwildAPIClient.feedFileListings(["rs": [["id": "1", "title": "a"]]]) ?? []), ["1"],
                       "a file with no result object")
        XCTAssertNil(SellwildAPIClient.feedFileListings(["rs": [["id": "1", "title": 5]]]),
                     "nothing decodes: no listings")
        XCTAssertTrue(SellwildAPIClient.decodeListings([["id": "1", "when": Date()]]).isEmpty,
                      "not a JSON object: left out")
    }

    // MARK: Slices

    func testRotationSliceBeforeTheEpochCountsWholeHoursDown() {
        let hour: Int64 = 3_600_000
        let at0 = SellwildFeedSlices.rotationSlice(slices: 10, readerId: "r", nowMs: 0, rng: { 0 })
        let before = SellwildFeedSlices.rotationSlice(slices: 10, readerId: "r", nowMs: -1, rng: { 0 })
        let hourBefore = SellwildFeedSlices.rotationSlice(slices: 10, readerId: "r", nowMs: -hour, rng: { 0 })
        XCTAssertEqual(before, hourBefore, "-1 ms is in the hour before the epoch")
        XCTAssertNotEqual(before, at0)
    }

    func testFeedCodeOfAUrlWithNoPath() {
        XCTAssertEqual(SellwildFeedSlices.feedCode("https://cache.sellwild.com"), "")
        XCTAssertEqual(SellwildFeedSlices.feedCode(""), "")
    }

    func testCarFileIdTooLongIsNone() {
        let state = String(repeating: "a", count: 55)
        XCTAssertNotNil(SellwildStateSlices.localFileId(state: state, slice: 7), "the state file id fits")
        XCTAssertNil(SellwildStateSlices.localCarsFileId(lane: "examplecars", state: state, slice: 7),
                     "with the lane it is longer than a file id may be")
        XCTAssertEqual(SellwildStateSlices.localCarsFileId(lane: "examplecars", state: "TX", slice: 7),
                       "examplecars-tx-7")
    }

    // MARK: House cars

    func testCarKindOfNoTitle() {
        XCTAssertEqual(SellwildHouseCarsPick.carKind(nil), "")
    }

    func testHouseCarsGoneBeforeTheirFilesComeBackDropTheAnswer() throws {
        var answer: ((SellwildHouseCars.Files) -> Void)?
        var called = false
        autoreleasepool {
            let house = SellwildHouseCars(wait: 60) { answer = $0 }
            house.whenReady { _ in called = true }
        }
        let car = try makeListing("c1")
        try XCTUnwrap(answer)([(list: [car], arm: "examplecars-tx-1")])
        let settled = expectation(description: "main queue ran")
        DispatchQueue.main.async { settled.fulfill() }
        wait(for: [settled], timeout: 2)
        XCTAssertFalse(called, "nobody is left to tell")
    }

    func testARequestThatHasNothingToDropCanBeCancelledTwice() {
        let requests = SellwildRequests()
        let nothing = SellwildCancel()
        requests.add(nothing)
        requests.cancel()
        requests.cancel()
        nothing.cancel()
        XCTAssertTrue(requests.isCancelled)
    }

    // MARK: Events

    func testCompactLeavesOutNilAndEmpty() {
        XCTAssertEqual(SellwildFeedEvents.compact(["a": "1", "b": "", "c": nil]), ["a": "1"])
    }

    func testFeedFieldsDefaultTheMissingTagParts() {
        let load = SellwildFeedLoad(listings: [], tag: SellwildFeedTag(swx: nil, swr: nil, swv: nil, swc: nil, rv: nil),
                                    feedUrl: "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub",
                                    origins: [:], sliceReads: [:],
                                    steps: SellwildSliceSteps(store: MemoryStore(), reporter: nil))
        let exposure = SellwildFeedExposure(load: load, config: makeConfig())
        XCTAssertEqual(exposure.feedFields, [
            "pf_fx": SellwildFeedSlices.baseExperiment, "pf_fr": SellwildFeedSlices.controlArm, "pf_fv": "",
            "pf_fc": SellwildFeedSlices.feedCode(load.feedUrl)
        ])
        var blank = load
        blank.tag.swc = ""
        XCTAssertEqual(SellwildFeedExposure(load: blank, config: makeConfig()).feedFields["pf_fc"],
                       SellwildFeedSlices.feedCode(load.feedUrl), "an empty code is no code")
        exposure.addOrigins(["c1": .local(.cars, "examplecars-tx-1")])
        exposure.addOrigins(["c1": .local(.cars, "examplecars-tx-2")])
        XCTAssertEqual(exposure.origin(of: "c1"), .local(.cars, "examplecars-tx-1"), "the first file keeps a car")
    }

    // MARK: Links

    func testShopClickUrlKeepsALinkItCannotParse() throws {
        let shop = try XCTUnwrap(exampleLinkRules.shop)
        XCTAssertEqual(SellwildListingLinks.shopClickUrl("not a url", shop: shop),
                       "https://clicks.example/click?p=100001&a=2000002&url=not%20a%20url")
    }

    func testAQueryValueThatIsNotPercentEncodedStaysAsItIs() {
        XCTAssertEqual(SellwildListingLinks.setQueryParam("https://a.example/?a=%zz", name: "b", value: "é"),
                       "https://a.example/?a=%25zz&b=%C3%A9")
    }

    // MARK: Fetch

    func testAFreshFetchSkipsTheCache() throws {
        StubURLProtocol.reset()
        var policy: URLRequest.CachePolicy?
        StubURLProtocol.handler = { request in
            policy = request.cachePolicy
            return try .json(["rs": []])
        }
        defer { StubURLProtocol.reset() }
        let fetcher = SellwildURLSessionFetcher(session: StubURLProtocol.makeSession())
        let done = expectation(description: "fetched")
        _ = fetcher.fetchJSON(try XCTUnwrap(URL(string: "https://cache.sellwild.com/f.json")), timeout: 2,
                          fresh: true) { _, _ in done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(policy, .reloadIgnoringLocalCacheData)
    }

    // MARK: Loader

    /// Only what is mapped wrong here shows: the feed file's own photos stay.
    func testLightPhotosAreRewrittenBeforeTheListingIsDecoded() throws {
        let file: [String: Any] = ["rs": [
            ["id": "1", "title": "a", "photos": [["url": "x"], ["url": 5], "odd"]],
            ["id": "2", "title": "b"], ["id": "3", "title": "c", "photos": [["url": "x"], ["url": "y"]]]
        ]]
        let listings = try XCTUnwrap(SellwildAPIClient.feedFileListings(file, photoUrl: { "https://a.example/" + $0 }))
        XCTAssertEqual(listings.last?.photos?.map(\.url), ["https://a.example/x", "https://a.example/y"])
        XCTAssertNil(listings.first { $0.id == "2" }?.photos)
    }

    func testTheLoadersDefaultRandomIsAUnitFraction() {
        let loader = SellwildFeedLoader(fetcher: StubFetcher(), store: MemoryStore(), reporter: nil, uid: nil)
        for _ in 0..<20 {
            let r = loader.rng()
            XCTAssertTrue(r >= 0 && r < 1)
        }
    }
}
