import XCTest
@testable import SellwildSDK

/// Numbers remote config, a server file or old storage can hold and an Int
/// cannot: each is read as a sane value, and none of them stops the app.
final class SellwildRemoteNumberTests: XCTestCase {

    private let odd: [Any] = [
        1e19, 1e30, -1e30, 1e-18, -1e-18, Double.nan, Double.infinity, -Double.infinity, Int.max, Int.min, UInt64.max,
        "1e19", "1e30", "-1e30", "1e-18", "nan", "NaN", "inf", "-inf", "99999999999999999999",
        "-99999999999999999999", "9223372036854775807"
    ]

    // MARK: Timings

    func testABudgetIsAtMostTenMinutes() {
        typealias Timing = SellwildTimingCore
        let huge: [Any] = [1e19, 1e30, Int.max, UInt64.max, "99999999999999999999", "9223372036854775807", 600_001,
                           "600001", 600_000]
        for value in huge {
            XCTAssertEqual(Timing.parseBudgetMs(value), 600_000, "\(value)")
        }
        XCTAssertEqual(Timing.parseBudgetMs(599_999), 599_999)
        for value in [-1e30, 1e-18, Double.nan, Double.infinity, "nan", "inf", "-1", 0] as [Any] {
            XCTAssertNil(Timing.parseBudgetMs(value), "\(value)")
        }
    }

    // MARK: Slices

    func testRotationSliceTakesAnyNumberOfFiles() throws {
        for slices in [2, 80, 10_000, 10_001, Int.max - 1, Int.max] {
            for now in [0, 1_790_000_000_000, Int64.max, Int64.min + 3_600_000] {
                for reader in ["reader", nil] {
                    let n = try XCTUnwrap(SellwildFeedSlices.rotationSlice(
                        slices: slices, readerId: reader, nowMs: now, rng: { 0.999_999 }))
                    XCTAssertTrue((1...slices).contains(n), "\(slices) \(now): \(n)")
                }
            }
        }
    }

    func testAStoredStepOfAnySizeStillPicksASlice() {
        let store = MemoryStore()
        for raw in ["9223372036854774784", "9223372036854775807", "1e18", "1e30", "nan", "-1e30"] {
            store.values["_sw_slice_step:k"] = raw
            let steps = SellwildSliceSteps(store: store, reporter: nil)
            let file = steps.pickNumberedFile(key: "k", files: 10_000, readerId: "reader", fileId: { "f\($0)" },
                                              rng: { 0 })
            XCTAssertTrue((1...10_000).contains(file), raw)
            XCTAssertEqual(steps.pickSlices(key: "k", ids: ["a", "b"], readerId: "reader", n: 1, rng: { 0 }).count, 1)
            steps.increment("k")
        }
    }

    func testLocalizedSlicesAreAtMostTenThousand() throws {
        func slices(_ value: Any) throws -> Int? {
            var config = SellwildConfig(partnerCode: "examplepub")
            config.remoteJSON = try JSONSerialization.data(withJSONObject: ["LOCALIZED_LISTINGS": [
                "baseUrl": "https://cache.example/", "urlTemplate": "a-{state}.json", "slices": value
            ]])
            return SellwildLocalizedListings.resolve(config: config)?.slices
        }
        for value in [10_000, 10_001, 1e19, 1e30, Int.max, "99999999999999999999", "1e30"] as [Any] {
            XCTAssertEqual(try slices(value), 10_000, "\(value)")
        }
        XCTAssertEqual(try slices(9_999), 9_999)
        for value in [1, 1e-18, -1e30, "nan", "inf", "x"] as [Any] {
            XCTAssertNil(try slices(value), "\(value)")
        }
    }

    func testAnyPercentGivesAPlaceForLocalListings() {
        XCTAssertEqual(SellwildStateSlices.everyNth(1e-18), .max)
        XCTAssertEqual(SellwildStateSlices.everyNth(5e-324), .max, "100 divided by it is not finite")
        for value in odd {
            let every = SellwildStateSlices.everyNth(SellwildJSValue.number(value))
            XCTAssertGreaterThanOrEqual(every, 0, "\(value)")
            XCTAssertEqual(SellwildStateSlices.insertEveryNth(["1", "2"], ["2"], everyN: every, id: { $0 }), ["1", "2"])
            let cars = SellwildStateSlices.localCarsIntegration([["lane": "examplecars", "percent": value]], rng: { 0 })
            XCTAssertTrue((cars?.frequency ?? 0) >= 0)
        }
    }

    // MARK: Ads

    func testBoltiveCapsOfAnySize() throws {
        for value in odd {
            let policy = try XCTUnwrap(SellwildBoltive.policy(remoteValues: [
                "MOBILE_BOLTIVE_ENABLED": true, "MOBILE_BOLTIVE_CLIENT_ID": "abc", "MOBILE_BOLTIVE_SAMPLE_RATE": value,
                "MOBILE_BOLTIVE_MAX_PER_SESSION": value, "MOBILE_BOLTIVE_MAX_PER_SLOT": value
            ], zoneId: nil))
            XCTAssertTrue((0...1).contains(policy.sampleRate), "\(value)")
            XCTAssertGreaterThanOrEqual(policy.maxPerSession, 0)
            XCTAssertGreaterThanOrEqual(policy.maxPerSlot, 0)
        }
    }

    func testANativeHeightThatIsNotFiniteReadsAsUnset() {
        for value in odd {
            let height = SellwildNative.maxHeight(remoteValues: ["NATIVE_MAX_HEIGHT": value], zoneId: nil,
                                                  fallback: 250)
            XCTAssertTrue(height.isFinite && height > 0, "\(value)")
        }
        XCTAssertEqual(SellwildNative.maxHeight(remoteValues: ["NATIVE_MAX_HEIGHT": "inf"], zoneId: nil, fallback: 250),
                       250)
    }

    func testAPriceThatIsNotFiniteIsNotShown() throws {
        for price in ["inf", "-inf", "nan"] {
            XCTAssertNil(try makeListing("1", ["price": price]).displayPrice, price)
        }
    }

    // MARK: Config

    func testAppConfigNumbersOfAnySize() {
        for value in odd {
            let config = SellwildSDK.apply([
                "AD_REFRESH_MAX": value, "AD_REFRESH_MAX_MOBILE": value, "AD_REFRESH_INTERVAL": value,
                "MAX_FAILED_AUCTIONS": value, "MARGIN_BOTTOM": value, "INTERSTITIALS_PER_SESSION": value
            ], to: SellwildConfig(partnerCode: "examplepub"))
            XCTAssertTrue(config.adRefreshInterval.isFinite, "\(value)")
            XCTAssertNotNil(SellwildSDK.apply(["SLICE_COUNT": value], to: config))
            XCTAssertTrue((1...4).contains(SellwildFeedSlices.sliceCountOf(value)), "\(value)")
        }
    }

    func testACountOf403sOfAnySizeStillCounts() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SellwildRemoteNumberTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try XCTUnwrap(SellwildConfigCache.deniedURL(partnerCode: "p", slug: "s", directory: directory))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (raw, want) in [(String(Int.max), Int.max), ("99999999999999999999", 1), ("-5", 1), ("2", 3)] {
            try Data(raw.utf8).write(to: url)
            let count = SellwildConfigCache.recordDenied(partnerCode: "p", slug: "s", directory: directory)
            XCTAssertEqual(count, want, raw)
        }
    }
}
