import XCTest
@testable import SellwildSDK

/// House cards from the car lane's extra files (spec/FEED-PARITY.md
/// section 3): the picks, the once-a-load loader, the loader's extra files
/// and their pf_cx counts.
final class SellwildHouseCarsTests: XCTestCase {

    typealias Pick = SellwildHouseCarsPick

    private func car(_ id: String, _ title: String, photo: Bool = true) throws -> SellwildListing {
        try makeListing(json: ["id": id, "title": title, "status": "1",
                           "photos": photo ? [["url": "https://img.example/\(id).jpg"]] : []])
    }

    // MARK: Pure picks

    func testNextSlicesWrapAndNeverRepeat() {
        XCTAssertEqual(Pick.nextSlices(15, slices: 80, count: 2), [16, 17])
        XCTAssertEqual(Pick.nextSlices(79, slices: 80, count: 2), [80, 1])
        XCTAssertEqual(Pick.nextSlices(2, slices: 2, count: 2), [1], "never the slice itself")
        XCTAssertEqual(Pick.nextSlices(nil, slices: 80, count: 2), [])
        XCTAssertEqual(Pick.nextSlices(1, slices: 1, count: 2), [])
        XCTAssertEqual(Pick.nextSlices(0, slices: 80, count: 2), [])
        XCTAssertEqual(Pick.nextSlices(81, slices: 80, count: 2), [])
    }

    func testTitleKeyAndCarKind() {
        XCTAssertEqual(Pick.titleKey("2027 Kia Carnival Hybrid EX"), "2027kiacarnivalhybridex")
        XCTAssertEqual(Pick.titleKey(nil), "")
        XCTAssertEqual(Pick.carKind("2027 Kia Carnival Hybrid EX"), "kia carnival")
        XCTAssertEqual(Pick.carKind("2022 Ford F-150 XLT"), "ford f-150")
        XCTAssertEqual(Pick.carKind("Tesla Model 3"), "tesla model", "no year: the first two words")
        XCTAssertEqual(Pick.carKind("1899 Benz"), "1899 benz", "not a year this century or last")
        XCTAssertEqual(Pick.carKind("  2024   Honda\tCivic!  "), "honda civic")
        XCTAssertEqual(Pick.carKind(""), "")
    }

    func testPickExtraCarPrefersAKindNoCardShows() throws {
        let cars = [try car("a", "2024 Kia Carnival LX"), try car("b", "2024 Ford Ranger"),
                    try car("c", "2024 Honda Civic")]
        var page = Pick.Page()
        page.kinds = ["kia carnival", "ford ranger"]
        XCTAssertEqual(Pick.pickExtraCar(cars, page: page)?.id, "c")
    }

    func testPickExtraCarElseOneUnlikeItsNeighbours() throws {
        let cars = [try car("a", "2024 Kia Carnival LX"), try car("b", "2024 Ford Ranger")]
        var page = Pick.Page()
        page.kinds = ["kia carnival", "ford ranger"]
        page.neighborKinds = ["kia carnival"]
        XCTAssertEqual(Pick.pickExtraCar(cars, page: page)?.id, "b")
        page.neighborKinds = ["kia carnival", "ford ranger"]
        XCTAssertNil(Pick.pickExtraCar(cars, page: page), "nothing adds variety: the feed's own pick")
    }

    func testPickExtraCarSkipsShownIdsTitlesAndPhotoless() throws {
        let cars = [try car("a", "2024 Kia Carnival LX"), try car("b", "2024 Kia Soul"),
                    try car("c", "2024 Mazda CX-5", photo: false), try car("d", "2024 Honda Civic")]
        var page = Pick.Page()
        page.ids = ["a"]
        page.titles = [Pick.titleKey("2024 Kia Soul")]
        XCTAssertEqual(Pick.pickExtraCar(cars, page: page)?.id, "d")
        XCTAssertNil(Pick.pickExtraCar([], page: page))
    }

    // MARK: Once-a-load loader

    func testExtraFilesFetchedOnceAndTaggedByFile() throws {
        var fetches = 0
        let file2 = [try car("x1", "a"), try car("x2", "b")]
        let file3 = [try car("x2", "b"), try car("y1", "c")]
        let house = SellwildHouseCars(wait: 5) { done in
            fetches += 1
            done([(file2, "examplecars-tx-2"), (file3, "examplecars-tx-3")])
        }
        let first = expectation(description: "first")
        let second = expectation(description: "second")
        house.whenReady { cars in
            XCTAssertEqual(ids(cars), ["x1", "x2", "y1"], "in file order, each once")
            first.fulfill()
        }
        house.whenReady { _ in second.fulfill() }
        wait(for: [first, second], timeout: 2)
        XCTAssertEqual(fetches, 1)
        XCTAssertEqual(house.origins["x2"], .local(.cars, "examplecars-tx-2"))
        XCTAssertEqual(house.origins["y1"], .local(.cars, "examplecars-tx-3"))
        var later: [SellwildListing]?
        house.whenReady { later = $0 }
        XCTAssertEqual(later.map(ids), ["x1", "x2", "y1"], "once loaded, answered at once")
        XCTAssertEqual(fetches, 1)
    }

    func testSlowFilesTimeOutAndStillServeLaterAsks() throws {
        var answer: ((SellwildHouseCars.Files) -> Void)?
        let clock = VirtualScheduler()
        let house = SellwildHouseCars(scheduler: clock) { answer = $0 }
        var first: [SellwildListing]?
        house.whenReady { first = $0 }
        clock.advance(to: 1.499)
        XCTAssertNil(first)
        clock.advance(to: 1.5)
        XCTAssertEqual(first.map(ids), [], "the slot stops waiting: the feed fills it")
        answer?([([try car("late", "2024 Kia Soul")], "examplecars-tx-2")])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        var later: [SellwildListing]?
        house.whenReady { later = $0 }
        XCTAssertEqual(later.map(ids), ["late"])
        XCTAssertEqual(first.map(ids), [], "answered once")
        XCTAssertTrue(clock.pending.isEmpty)
    }

    // MARK: The loader's extra files

    private let uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    private let cdn = "https://cache.sellwild.com/"
    private let lanes: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
    private let txManifest = SellwildFetchOutcome.json([
        "v": 1, "lane": "examplecars", "state": "tx",
        "slices": ["examplecars-tx-1", "examplecars-tx-2", "examplecars-tx-3"]
    ])

    private func load(_ fetcher: StubFetcher, reporter: CollectingReporter = CollectingReporter(),
                      remote: [String: Any]? = nil) throws -> SellwildFeedLoad {
        let remote = remote ?? lanes
        let loader = SellwildFeedLoader(fetcher: fetcher, store: MemoryStore(), reporter: reporter, uid: uid,
                                        rng: { 0 }, nowMs: { 0 }, onManifestReply: { _ in }, fileRetryDelay: 0.01)
        let response = SellwildListingsResponse(listings: try ["1", "2"].map { try makeListing($0) }, config: [:],
                                                widgetCacheVersionId: nil)
        let config = makeConfig(partnerCode: "examplepub", listingsUrl: cdn + "listings-img-data-sm-examplepub",
                                remote: remote)
        let clock = VirtualScheduler()
        var out: SellwildFeedLoad?
        let run = SellwildFeedRun(
            config: config, loader: loader, scheduler: clock, geoState: { "TX" },
            askFeed: { _, done in
                done(.success(response))
                return SellwildRequests()
            },
            draws: .init(adsAlone: {}, cards: { out = $0 }, mix: { out?.mix($0, kept: 0, rng: { 0 }) },
                         read: { out?.sliceReads[$0] = $1 }, failed: { XCTFail("\($0)") }))
        run.start()
        let end = Date(timeIntervalSinceNow: 5)
        while !clock.pending.isEmpty && Date() < end {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
        }
        return try XCTUnwrap(out)
    }

    private func extras(_ load: SellwildFeedLoad) -> [SellwildListing] {
        let done = expectation(description: "extras")
        var out: [SellwildListing] = []
        load.houseCars!.whenReady {
            out = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return out
    }

    func testExtrasAreTheTwoSlicesPickedAfterTheFirst() throws {
        let fetcher = StubFetcher()
        fetcher[cdn + "vehicles/examplecars/states/tx.json"] = txManifest
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile(["c1"]))
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-2.json"] = .json(feedFile(["c2"]))
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-3.json"] = .json(feedFile(["c3"]))
        let l = try load(fetcher)
        XCTAssertEqual(fetcher.requested.count, 2, "no extra file until a house card asks")
        XCTAssertEqual(ids(extras(l)), ["c2", "c3"])
        XCTAssertEqual(l.houseCars?.origins["c3"], .local(.cars, "examplecars-tx-3"))
        XCTAssertEqual(l.sliceReads, [.cars: "ok"], "extras never change the load's read")
    }

    func testAMissingExtraSliceFallsToTheNextNumberedFileUnreported() throws {
        let fetcher = StubFetcher()
        let reporter = CollectingReporter()
        fetcher[cdn + "vehicles/examplecars/states/tx.json"] = txManifest
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile(["c1"]))
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-3.json"] = .json(feedFile([]))
        // This hour's file is 15 (vectors): the extras' numbered files are 16 and 17.
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-16.json"] = .json(feedFile(["n16"]))
        let l = try load(fetcher, reporter: reporter)
        XCTAssertEqual(ids(extras(l)), ["n16"], "slice 2 missing: file 16; slice 3 empty: file 17 missing too")
        XCTAssertEqual(l.houseCars?.origins["n16"], .local(.cars, "examplecars-tx-16"))
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testBrokenExtraSliceIsReported() throws {
        let fetcher = StubFetcher()
        let reporter = CollectingReporter()
        fetcher[cdn + "vehicles/examplecars/states/tx.json"] = txManifest
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile(["c1"]))
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-2.json"] = .http(500)
        let l = try load(fetcher, reporter: reporter)
        XCTAssertTrue(extras(l).isEmpty)
        XCTAssertEqual(reporter.codes, ["localized.slice.http"])
    }

    func testWithNoManifestTheExtrasAreTheNextNumberedFiles() throws {
        let fetcher = StubFetcher()
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(feedFile(["n15"]))
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-16.json"] = .json(feedFile(["n16"]))
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-17.json"] = .json(feedFile(["n17"]))
        let l = try load(fetcher)
        XCTAssertEqual(ids(l.listings), ["1", "n15", "2"])
        XCTAssertEqual(ids(extras(l)), ["n16", "n17"])
    }

    func testNoLaneNoHouseCars() throws {
        XCTAssertNil(try load(StubFetcher(), remote: [:]).houseCars)
    }

    func testTheExtrasOfBigSlicesAreTheirLightFiles() throws {
        let fetcher = StubFetcher()
        fetcher[cdn + "vehicles/examplecars/states/tx.json"] = .json([
            "v": 1, "lane": "examplecars", "state": "tx", "perSlice": 15,
            "slices": ["examplecars-tx-1", "examplecars-tx-2", "examplecars-tx-3"]
        ])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1-webp.json"] = .json(feedFile(["c1"]))
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-2-webp.json"] = .json(["rs": [
            ["id": "c2", "title": "c2", "photos": [[
                "url": "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/v/c2.webp"
            ]]]
        ]])
        let l = try load(fetcher)
        let cars = extras(l)
        XCTAssertEqual(ids(cars), ["c2"])
        XCTAssertEqual(cars.first?.photos?.first?.url, cdn + "v/c2.webp")
        XCTAssertEqual(l.houseCars?.origins["c2"], .local(.cars, "examplecars-tx-2"))
    }

    /// A house card can ask before the state's manifest has answered.
    func testExtrasAskedForEarlyWaitForTheManifest() throws {
        let fetcher = HeldFetcher()
        let loader = SellwildFeedLoader(fetcher: fetcher, store: MemoryStore(), reporter: nil, uid: uid,
                                        rng: { 0 }, nowMs: { 0 }, onManifestReply: { _ in })
        let cars = try XCTUnwrap(SellwildStateSlices.localCarsIntegration(lanes["LOCAL_CAR_LANES"], rng: { 0 }))
        let fetch = loader.askCars(cars, state: "TX", steps: SellwildSliceSteps(store: MemoryStore(), reporter: nil),
                                   requests: SellwildRequests(),
                                   replies: SellwildLocalReplies(read: { _, _, _ in }, done: { _, _ in }))
        var files: SellwildHouseCars.Files?
        fetch { got in DispatchQueue.main.async { files = got } }
        settle(loader)
        XCTAssertEqual(fetcher.urls.count, 1, "the manifest only")
        XCTAssertTrue(fetcher.answer("states/tx.json", txManifest))
        settle(loader)
        XCTAssertEqual(fetcher.urls.count, 3, "the first slice and the two extras")
        XCTAssertTrue(fetcher.answer("examplecars-tx-3", .json(feedFile(["c3"]))))
        XCTAssertTrue(fetcher.answer("examplecars-tx-2", .json(feedFile(["c2"]))))
        settle(loader)
        XCTAssertEqual(files?.flatMap { ids($0.list) }, ["c2", "c3"], "in file order")
    }

    // MARK: pf_cx

    func testExtraFilesCountInPfCx() {
        let store = MemoryStore()
        let l = SellwildFeedLoad(listings: [], tag: .base(rv: nil), feedUrl: cdn + "listings-img-data-sm-examplepub",
                                 origins: ["c1": .local(.cars, "examplecars-tx-1")], sliceReads: [.cars: "ok"],
                                 steps: SellwildSliceSteps(store: store, reporter: nil))
        let exposure = SellwildFeedExposure(load: l, config: makeConfig())
        var extra: [String: SellwildListingOrigin] = ["x1": .local(.cars, "examplecars-tx-2"),
                                                      "x2": .local(.cars, "examplecars-tx-3")]
        for n in 4...8 { extra["z\(n)"] = .local(.cars, "examplecars-tx-\(n)") }
        exposure.addOrigins(extra)
        exposure.addOrigins(["c1": .local(.cars, "other")])
        XCTAssertEqual(exposure.origin(of: "c1"), .local(.cars, "examplecars-tx-1"), "the load's own origin stays")

        exposure.notePainted("c1")
        exposure.notePainted("x1")
        exposure.notePainted("x2")
        exposure.noteViewable("x1")
        exposure.noteClick("x1", url: "https://dealer.example/x1")
        exposure.noteClick("x2", url: "https://sellwild.com/product/x2")
        var f = exposure.fields
        XCTAssertEqual(f["pf_cf"], "examplecars-tx-1")
        XCTAssertEqual(f["pf_cs"], "0")
        XCTAssertEqual(f["pf_cx"], "examplecars-tx-2:1:1:1,examplecars-tx-3:0:1:0")
        XCTAssertEqual(f["pf_fk"], "0", "a house car's click is its file's")

        // At most 4 files past the first.
        for n in 4...8 {
            exposure.notePainted("z\(n)")
            exposure.noteViewable("z\(n)")
        }
        f = exposure.fields
        XCTAssertEqual(f["pf_cx"]?.split(separator: ",").count, 4)
        XCTAssertFalse(f["pf_cx"]!.contains("examplecars-tx-7"))
    }
}
