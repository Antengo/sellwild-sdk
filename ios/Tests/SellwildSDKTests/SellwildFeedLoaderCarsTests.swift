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
}
