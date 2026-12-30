import XCTest
@testable import SellwildSDK

/// The feed loader's local cars over a stubbed network: the state's car
/// slices, the numbered files they fall back to, and their failure paths,
/// every one failing open to the feed.
final class SellwildFeedLoaderCarsTests: SellwildFeedLoaderTestCase {

    // MARK: Local cars

    private var carManifest: String { cdn + "vehicles/examplecars/states/tx.json" }

    func testCarsFromTheStatesSliceInsertedEveryNth() throws {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "TX",
                                      "slices": ["examplecars-tx-1", "examplecars-tx-2", "examplecars-tx-3"]])
        let slice = feedFile(["c1", "c2", "3"], extra: ["locationText": "Dublin, OH"])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(slice)
        let load = try run(cars)
        XCTAssertEqual(ids(load.listings), ["1", "c1", "2", "c2", "3", "4", "5", "6"],
                       "inserted, never in place of a feed listing")
        XCTAssertEqual(load.origins["c1"], .local(.cars, "examplecars-tx-1"))
        XCTAssertNil(load.origins["3"], "a car already in the feed is the feed's")
        XCTAssertEqual(load.sliceReads, [.cars: "ok"])
        XCTAssertEqual(load.steps.picked, [
            "examplecars-tx-1": "examplecars:tx", "examplecars-tx-2": "examplecars:tx",
            "examplecars-tx-3": "examplecars:tx"
        ])
        XCTAssertEqual(load.listings[1].locationText, "Dublin, OH")
        XCTAssertTrue(reporter.failures.isEmpty)
        XCTAssertEqual(fetcher.timeouts, [1.0, 1.0])
    }

    /// A manifest of big slices: the light files are read in their place, with
    /// photo addresses, the bucket's own read from the CDN.
    func testBigSlicesAreReadFromTheirLightFiles() throws {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "tx", "perSlice": 15,
                                      "slices": ["examplecars-tx-1", "examplecars-tx-2"]])
        let bucket = "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/"
        let car = { (id: String, photo: String) -> [String: Any] in
            ["id": id, "title": id, "status": "1", "photos": [["url": photo]]]
        }
        // sliceStart(2) is 1: the second one first.
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-2-webp.json"] = .json(["result": ["rs": [
            car("c1", bucket + "v/c1.webp"), car("c2", "https://img.example/c2.webp")
        ]]])
        let load = try run(cars)
        XCTAssertEqual(ids(load.listings).filter { $0.hasPrefix("c") }, ["c1", "c2"])
        XCTAssertEqual(load.listings.filter { $0.id.hasPrefix("c") }.map { $0.photos?.first?.url },
                       [cdn + "v/c1.webp", "https://img.example/c2.webp"])
        XCTAssertEqual(load.origins["c1"], .local(.cars, "examplecars-tx-2"), "counted as the slice")
        XCTAssertEqual(load.sliceReads, [.cars: "ok"])
    }

    func testALightFileThatMissesIsASliceThatMissed() throws {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "tx", "perSlice": 15,
                                      "slices": ["examplecars-tx-1"]])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile(["heavy"]))
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(feedFile(["c9"]))
        let load = try run(cars)
        XCTAssertEqual(ids(load.listings), ["1", "c9", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.sliceReads, [.cars: "s404"])
        XCTAssertFalse(fetcher.requested.contains(cdn + "vehicles/examplecars/s/examplecars-tx-1.json"))
    }

    func testCarsFallBackToThisHoursNumberedFile() throws {
        // rotationSlice(80, the reader, 0) is 15 (vectors).
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(feedFile(["c9"]))
        let load = try run(cars)
        XCTAssertEqual(ids(load.listings), ["1", "c9", "2", "3", "4", "5", "6"])
        XCTAssertEqual(load.origins["c9"], .local(.cars, "examplecars-tx-15"))
        XCTAssertEqual(load.sliceReads, [.cars: "m404"])
        XCTAssertTrue(reporter.failures.isEmpty, "a missing manifest is a normal skip")
    }

    func testBrokenCarManifestIsReported() throws {
        fetcher[carManifest] = .http(503)
        XCTAssertEqual(try run(cars).sliceReads, [.cars: "m5xx"])
        XCTAssertEqual(reporter.codes, ["localized.slice.http"])
        XCTAssertEqual(reporter.failures.first?.context, ["kind": "cars", "stage": "manifest"])
        XCTAssertEqual(reporter.failures.first?.httpStatus, 503)
    }

    func testCarManifestNotJSONIsReported() throws {
        fetcher[carManifest] = .bad
        XCTAssertEqual(try run(cars).sliceReads, [.cars: "mbad"])
        XCTAssertEqual(reporter.codes, ["localized.slice.parse"])
    }

    func testCarManifestForAnotherStateReadsNone() throws {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "OR", "slices": ["examplecars-or-1"]])
        XCTAssertEqual(try run(cars).sliceReads, [.cars: "mnone"])
    }

    func testCarSliceMissingOrEmpty() throws {
        fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "tx", "slices": ["examplecars-tx-1"]])
        XCTAssertEqual(try run(cars).sliceReads, [.cars: "s404"])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .json(feedFile([]))
        XCTAssertEqual(try run(cars).sliceReads, [.cars: "sempty"])
        fetcher[cdn + "vehicles/examplecars/s/examplecars-tx-1.json"] = .network
        XCTAssertEqual(try run(cars).sliceReads, [.cars: "snet"])
        XCTAssertTrue(reporter.failures.isEmpty)
    }

    func testBrokenNumberedFileIsReportedAndTheFeedShown() throws {
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .http(500)
        XCTAssertEqual(ids(try run(cars).listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(reporter.codes, ["localized.fetch.http"])
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .bad
        _ = try run(cars)
        XCTAssertEqual(reporter.codes, ["localized.fetch.http", "localized.fetch.parse"])
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .network
        _ = try run(cars)
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .json(["result": ["nope": 1]])
        _ = try run(cars)
        fetcher[cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"] = .timeout
        XCTAssertEqual(ids(try run(cars).listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(reporter.codes, [
            "localized.fetch.http", "localized.fetch.parse", "localized.fetch.network", "localized.parse.invalid"
        ], "a slow file is a normal skip")
    }

    func testANumberedFileThatFailsIsTriedOnceMoreFresh() throws {
        let numbered = cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"
        for first: SellwildFetchOutcome in [.http(503), .network, .timeout, .bad] {
            setUp()
            fetcher.queue(numbered, [first])
            fetcher[numbered] = .json(feedFile(["c9"]))
            XCTAssertEqual(ids(try run(cars).listings), ["1", "c9", "2", "3", "4", "5", "6"])
            XCTAssertEqual(zip(fetcher.requested, fetcher.fresh).filter { $0.0 == numbered }.map { $0.1 },
                           [false, true])
            XCTAssertTrue(reporter.failures.isEmpty, "a retry that works reports nothing")
        }
    }

    func testANumberedFile4xxIsNotRetried() throws {
        let numbered = cdn + "vehicles/examplecars/vehicles-img-data-sm-tx-15.json"
        fetcher.queue(numbered, [.http(410)])
        fetcher[numbered] = .json(feedFile(["c9"]))
        XCTAssertEqual(ids(try run(cars).listings), ["1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(fetcher.requested.filter { $0 == numbered }.count, 1)
        XCTAssertEqual(reporter.codes, ["localized.fetch.http"])
    }

    /// Cars have no file without a number.
    func testALaneWithOneFileHasNoNumberedFileToFallBackOn() throws {
        var lane = try XCTUnwrap(SellwildStateSlices.localCarsIntegration(cars["LOCAL_CAR_LANES"], rng: { 0 }))
        lane.slices = 1
        let loader = SellwildFeedLoader(fetcher: fetcher, store: store, reporter: reporter, uid: uid)
        let done = expectation(description: "answered")
        _ = loader.askCars(lane, state: "TX", steps: SellwildSliceSteps(store: store, reporter: nil),
                           requests: SellwildRequests(), replies: SellwildLocalReplies(read: { _, _, _ in }, done: {
            XCTAssertEqual($0, .cars)
            XCTAssertNil($1)
            done.fulfill()
        }))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(fetcher.requested, [carManifest])
    }

    func testNoStateNoCars() throws {
        let load = try run(cars, geo: nil)
        XCTAssertTrue(fetcher.requested.isEmpty)
        XCTAssertTrue(load.sliceReads.isEmpty)
    }

    func testAStateThatNamesNoManifestReadsNone() throws {
        let load = try run(cars, geo: "XX1")
        XCTAssertEqual(load.sliceReads, [.cars: "mnone"])
        XCTAssertEqual(fetcher.requested, [cdn + "vehicles/examplecars/vehicles-img-data-sm-xx1-15.json"])
    }

    // MARK: Lists that change between loads

    /// A list of slices, how many the reader has seen, and the one a load shows.
    private struct ListRow {
        let list: [String]
        let seen: Int
        let want: String
    }

    func testSlicesFollowEachLoadsListItsOrderAndItsLength() throws {
        // The reader starts at 0 of 3 and of 1, at 1 of 2.
        let rows = [
            ListRow(list: ["a1", "b2", "c3"], seen: 0, want: "a1"),
            ListRow(list: ["c3", "a1", "b2"], seen: 0, want: "c3"),
            ListRow(list: ["b2", "a1"], seen: 0, want: "a1"),
            ListRow(list: ["z9"], seen: 0, want: "z9"),
            ListRow(list: ["b2", "a1"], seen: 1, want: "b2"),
            ListRow(list: ["z9"], seen: 250, want: "z9")
        ]
        let remote = cars.merging(sports) { $1 }.merging(["SLICES": true]) { $1 }
        for row in rows {
            fetcher = StubFetcher()
            for key in ["slices:examplepub", "examplecars:tx", "sports:tx"] {
                store.values["_sw_slice_step:" + key] = String(row.seen)
            }
            fetcher[manifestUrl] = .json(["slices": row.list.map { "s-" + $0 }])
            fetcher[carManifest] = .json(["v": 1, "lane": "examplecars", "state": "tx",
                                          "slices": row.list.map { "car-" + $0 }])
            fetcher[cdn + "sports-slices/states/tx.json"] = .json(["v": 1, "lane": "sports", "state": "tx",
                                                                   "slices": row.list.map { "sport-" + $0 }])
            fetcher[cdn + "slices/s-\(row.want)-avif"] = .json(feedFile(["10", "11", "12", "13"]))
            fetcher[cdn + "vehicles/examplecars/s/car-\(row.want).json"] = .json(feedFile(["c1"]))
            fetcher[cdn + "sports-slices/s/sport-\(row.want).json"] = .json(feedFile(["p1"]))
            let load = try run(remote)
            XCTAssertEqual(load.tag.swr, "s-" + row.want, "\(row)")
            XCTAssertEqual(load.sliceReads, [.cars: "ok", .local: "ok"], "\(row)")
        }
        XCTAssertTrue(reporter.failures.isEmpty)
    }
}
