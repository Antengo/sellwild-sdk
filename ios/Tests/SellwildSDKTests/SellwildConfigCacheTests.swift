import XCTest
@testable import SellwildSDK

/// A config cache in a temp directory, for the tests below. Network-free.
class SellwildConfigCacheTestCase: FailureCapturingTestCase {

    private(set) var dir: URL!

    override func setUp() {
        super.setUp()
        // Deliberately not created up front: the cache must create it on demand.
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SellwildConfigCacheTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    func payload(_ object: [String: Any], file: StaticString = #filePath, line: UInt = #line) -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: object)
        } catch {
            XCTFail("payload did not encode: \(error)", file: file, line: line)
            return Data()
        }
    }
}

/// The last good remote config on disk.
final class SellwildConfigCacheTests: SellwildConfigCacheTestCase {

    // MARK: Cache

    func testStoreThenLoadRoundTripsRawBytes() {
        let data = payload(["CODE": "acme", "AD_STACK": "prebidOnly"])
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir))

        SellwildConfigCache.store(data, partnerCode: "acme", slug: "acme-main", directory: dir)

        XCTAssertEqual(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir), data)
        let name = SellwildConfigCache.fileName(partnerCode: "acme", slug: "acme-main")
        XCTAssertTrue(name.hasPrefix("config-acme-acme-main-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path))
    }

    func testCacheIsKeyedByPartnerAndSlug() {
        let data = payload(["CODE": "acme"])
        SellwildConfigCache.store(data, partnerCode: "acme", slug: "acme-main", directory: dir)
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-other", directory: dir))
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "other", slug: "acme-main", directory: dir))
    }

    func testStoreOverwritesPreviousPayload() {
        SellwildConfigCache.store(payload(["TITLE": "old"]), partnerCode: "acme", slug: "acme-main", directory: dir)
        let newer = payload(["TITLE": "new"])
        SellwildConfigCache.store(newer, partnerCode: "acme", slug: "acme-main", directory: dir)
        XCTAssertEqual(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir), newer)
    }

    func testFileNameSanitisesPartnerAndSlug() {
        XCTAssertEqual(SellwildConfigCache.sanitize("acme-main_2"), "acme-main_2")
        XCTAssertEqual(SellwildConfigCache.sanitize("../a b/c.json"), "___a_b_c_json")
        XCTAssertEqual(SellwildConfigCache.sanitize("caf\u{e9}"), "caf_")
        let name = SellwildConfigCache.fileName(partnerCode: "ac/me", slug: "../main")
        XCTAssertTrue(name.hasPrefix("config-ac_me-___main-"))
        XCTAssertTrue(name.hasSuffix(".json"))
        XCTAssertFalse(name.contains("/"))
        // A hostile slug can't escape the cache directory.
        let url = SellwildConfigCache.fileURL(partnerCode: "acme", slug: "../../etc/x", directory: dir)
        XCTAssertEqual(url?.deletingLastPathComponent().standardizedFileURL.path, dir.standardizedFileURL.path)
    }

    func testDiskErrorsAreSwallowed() {
        // A regular file where the directory should be: createDirectory fails.
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("SellwildConfigCacheTests-blocker-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: blocker.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: blocker) }

        SellwildConfigCache.store(payload(["CODE": "acme"]), partnerCode: "acme", slug: "acme-main", directory: blocker)
        let event = capture.only(.storageCacheDirException, label: .storage)
        XCTAssertEqual(event?.attributes["ctx.op"], "config_cache")
        XCTAssertNotNil(event?.attributes["errName"])

        resetCapture()
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: blocker))
        SellwildConfigCache.remove(partnerCode: "acme", slug: "acme-main", directory: blocker)
        capture.none()
    }

    func testUnwritableCacheFileIsReported() throws {
        // A directory where the cache file should be: the atomic write fails.
        let name = SellwildConfigCache.fileName(partnerCode: "acme", slug: "acme-main")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(name).appendingPathComponent("x"),
                                                withIntermediateDirectories: true)
        SellwildConfigCache.store(payload(["CODE": "acme"]), partnerCode: "acme", slug: "acme-main", directory: dir)
        XCTAssertNotNil(capture.only(.storageWriteException, label: .storage))

        resetCapture()
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir))
        XCTAssertNotNil(capture.only(.storageReadException, label: .storage))
    }

    func testTheDefaultDirectoryIsUnderApplicationSupport() throws {
        let url = try XCTUnwrap(SellwildConfigCache.fileURL(partnerCode: "acme", slug: "acme-main"))
        XCTAssertEqual(url.deletingLastPathComponent(), SellwildConfigCache.defaultDirectory)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "SellwildSDK")
        XCTAssertEqual(url.lastPathComponent, SellwildConfigCache.fileName(partnerCode: "acme", slug: "acme-main"))
    }

    func testACacheFileThatCannotBeDeletedIsReported() throws {
        SellwildConfigCache.store(payload(["CODE": "acme"]), partnerCode: "acme", slug: "acme-main", directory: dir)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        resetCapture()
        SellwildConfigCache.remove(partnerCode: "acme", slug: "acme-main", directory: dir)
        let event = capture.only(.storageWriteException, label: .storage)
        XCTAssertEqual(event?.attributes["ctx.op"], "config_cache")
    }

    /// A 403 count that cannot be kept is reported and reads as the first one,
    /// so a broken disk never deletes a saved config.
    func testADeniedCountThatCannotBeKeptIsReported() throws {
        let url = try XCTUnwrap(SellwildConfigCache.deniedURL(partnerCode: "acme", slug: "acme-main", directory: dir))
        try FileManager.default.createDirectory(at: url.appendingPathComponent("x"), withIntermediateDirectories: true)
        XCTAssertEqual(SellwildConfigCache.recordDenied(partnerCode: "acme", slug: "acme-main", directory: dir), 1)
        let event = capture.only(.storageWriteException, label: .storage)
        XCTAssertEqual(event?.attributes["ctx.op"], "config_cache")
    }

    func testMissingCacheFileIsNotAFailure() {
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir))
        SellwildConfigCache.remove(partnerCode: "acme", slug: "acme-main", directory: dir)
        capture.none()
    }

    // MARK: Collisions

    func testKeysThatSanitiseAlikeGetDifferentFiles() {
        XCTAssertNotEqual(
            SellwildConfigCache.fileName(partnerCode: "a-b", slug: "c"),
            SellwildConfigCache.fileName(partnerCode: "a", slug: "b-c")
        )
        XCTAssertNotEqual(
            SellwildConfigCache.fileName(partnerCode: "a/b", slug: "c"),
            SellwildConfigCache.fileName(partnerCode: "a_b", slug: "c")
        )
        let one = payload(["TITLE": "one"])
        let two = payload(["TITLE": "two"])
        SellwildConfigCache.store(one, partnerCode: "a-b", slug: "c", directory: dir)
        SellwildConfigCache.store(two, partnerCode: "a", slug: "b-c", directory: dir)
        XCTAssertEqual(SellwildConfigCache.load(partnerCode: "a-b", slug: "c", directory: dir), one)
        XCTAssertEqual(SellwildConfigCache.load(partnerCode: "a", slug: "b-c", directory: dir), two)
    }

    func testFileNameIsStableAndLengthCapped() {
        // Same key, same name (the hash must not vary between calls).
        XCTAssertEqual(
            SellwildConfigCache.fileName(partnerCode: "acme", slug: "acme-main"),
            SellwildConfigCache.fileName(partnerCode: "acme", slug: "acme-main")
        )
        let long = String(repeating: "x", count: 500)
        let name = SellwildConfigCache.fileName(partnerCode: long, slug: long)
        XCTAssertLessThan(name.count, 200)
        // Long keys that differ only past the cap still get different files.
        XCTAssertNotEqual(name, SellwildConfigCache.fileName(partnerCode: long, slug: long + "y"))
    }
}

/// The fetched-vs-cached decision in `SellwildSDK.resolveConfig`.
final class SellwildResolveConfigTests: SellwildConfigCacheTestCase {

    // MARK: resolveConfig

    func testFetchedPayloadIsAppliedAndPersisted() {
        let data = payload(["MOBILE_ZID": ["101", "102"], "AD_STACK": "prebidOnly"])
        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: data, cacheDirectory: dir
        )
        XCTAssertEqual(config.mobileZids, ["101", "102"])
        XCTAssertEqual(config.remoteJSON, data)
        XCTAssertEqual(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir), data)
    }

    func testFallsBackToCacheWhenFetchFails() {
        let data = payload([
            "MOBILE_ZID": ["101"],
            "MOBILE_BANNER_ZID": "201",
            "AD_STACK": "prebidOnly",
            "FUTURE_KEY": "kept"
        ])
        // A good launch populates the cache…
        _ = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: data, cacheDirectory: dir
        )
        // …and a later failed fetch is configured exactly the same way.
        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: nil, cacheDirectory: dir
        )
        XCTAssertEqual(config.mobileZids, ["101"])
        XCTAssertEqual(config.mobileBannerZid, "201")
        XCTAssertEqual(config.remoteJSON, data)
        XCTAssertEqual(config.remoteValues?["FUTURE_KEY"] as? String, "kept")
        XCTAssertEqual(
            SellwildAdStack.resolve(remoteValues: config.remoteValues, zoneId: "101"),
            .prebidOnly
        )
    }

    func testNoFetchAndNoCacheKeepsDefaults() {
        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: nil, cacheDirectory: dir
        )
        XCTAssertEqual(config.partnerCode, "acme")
        XCTAssertTrue(config.mobileZids.isEmpty)
        XCTAssertNil(config.remoteJSON)
        // Unknown stack never resolves to one that requests GAM.
        XCTAssertEqual(
            SellwildAdStack.resolve(remoteValues: config.remoteValues, zoneId: nil),
            .prebidOnly
        )
    }

    func testNonObjectPayloadIsTreatedAsFailureAndDoesNotClobberCache() {
        let good = payload(["MOBILE_ZID": ["101"]])
        SellwildConfigCache.store(good, partnerCode: "acme", slug: "acme-main", directory: dir)

        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: Data("[1,2]".utf8), cacheDirectory: dir
        )
        XCTAssertEqual(config.mobileZids, ["101"])
        XCTAssertEqual(SellwildConfigCache.load(partnerCode: "acme", slug: "acme-main", directory: dir), good)
    }

    func testCorruptCacheFallsBackToDefaults() {
        SellwildConfigCache.store(Data("not json".utf8), partnerCode: "acme", slug: "acme-main", directory: dir)
        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: nil, cacheDirectory: dir
        )
        XCTAssertTrue(config.mobileZids.isEmpty)
        XCTAssertNil(config.remoteJSON)
        XCTAssertEqual(capture.only(.storageReadException, label: .storage)?.attributes["msg"],
                       "saved config is not a JSON object")
    }

    func testFreshFetchReplacesCachedPayload() {
        _ = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main",
            fetched: payload(["MOBILE_ZID": ["101"]]), cacheDirectory: dir
        )
        _ = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main",
            fetched: payload(["MOBILE_ZID": ["999"]]), cacheDirectory: dir
        )
        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", fetched: nil, cacheDirectory: dir
        )
        XCTAssertEqual(config.mobileZids, ["999"])
    }

    // MARK: Removed config (404 / 410, or repeated 403)

    func testFetchOutcomeClassification() {
        let good = payload(["CODE": "acme"])
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 200, body: good), .payload(good))
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 200, body: Data("[1]".utf8)), .failed)
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 403, body: Data()), .denied)
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 404, body: Data()), .gone)
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 410, body: Data()), .gone)
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 500, body: good), .failed)
        XCTAssertEqual(SellwildSDK.fetchOutcome(statusCode: 429, body: Data()), .failed)
    }

    func testGoneDiscardsSavedConfigAndReturnsDefaults() {
        _ = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main",
            outcome: .payload(payload(["MOBILE_ZID": ["101"]])), cacheDirectory: dir
        )
        let gone = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", outcome: .gone, cacheDirectory: dir
        )
        XCTAssertTrue(gone.mobileZids.isEmpty)
        XCTAssertNil(gone.remoteJSON)
        // The saved copy is gone for good: a later plain failure has nothing to reuse.
        let later = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", outcome: .failed, cacheDirectory: dir
        )
        XCTAssertTrue(later.mobileZids.isEmpty)
    }

    // MARK: Saved config first (useCachedConfigFirst)

    func testSavedConfigIsNilUntilADownloadSucceeds() {
        XCTAssertNil(SellwildSDK.savedConfig(partnerCode: "example", slug: "example-main", cacheDirectory: dir))
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main", outcome: .failed, cacheDirectory: dir
        )
        XCTAssertNil(SellwildSDK.savedConfig(partnerCode: "example", slug: "example-main", cacheDirectory: dir))
    }

    func testSavedConfigIsTheLastGoodDownload() {
        let body = payload(["MOBILE_ZID": ["101"]])
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main", outcome: .payload(body), cacheDirectory: dir
        )
        let saved = SellwildSDK.savedConfig(partnerCode: "example", slug: "example-main", cacheDirectory: dir)
        XCTAssertEqual(saved?.mobileZids, ["101"])
        XCTAssertEqual(saved?.remoteJSON, body)
        // Another slug has nothing saved.
        XCTAssertNil(SellwildSDK.savedConfig(partnerCode: "example", slug: "example-other", cacheDirectory: dir))
    }

    func testSavedConfigFollowsTheBackgroundDownload() {
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main",
            outcome: .payload(payload(["MOBILE_ZID": ["101"]])), cacheDirectory: dir
        )
        // The background download brings a new config: the next call gets it.
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main",
            outcome: .payload(payload(["MOBILE_ZID": ["202"]])), cacheDirectory: dir
        )
        XCTAssertEqual(
            SellwildSDK.savedConfig(partnerCode: "example", slug: "example-main", cacheDirectory: dir)?.mobileZids,
            ["202"]
        )
        // And a removed one leaves nothing to return first.
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main", outcome: .gone, cacheDirectory: dir
        )
        XCTAssertNil(SellwildSDK.savedConfig(partnerCode: "example", slug: "example-main", cacheDirectory: dir))
    }

    func testOneDeniedAnswerKeepsSavedConfig() {
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main",
            outcome: .payload(payload(["MOBILE_ZID": ["101"]])), cacheDirectory: dir
        )
        let denied = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main", outcome: .denied, cacheDirectory: dir
        )
        XCTAssertEqual(denied.mobileZids, ["101"])
        // Still there for the next launch.
        let later = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main", outcome: .failed, cacheDirectory: dir
        )
        XCTAssertEqual(later.mobileZids, ["101"])
    }

    func testRepeatedDeniedAnswersRemoveSavedConfig() {
        _ = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main",
            outcome: .payload(payload(["MOBILE_ZID": ["101"]])), cacheDirectory: dir
        )
        var last = SellwildConfig(partnerCode: "example")
        for _ in 0..<SellwildSDK.deniedAnswersBeforeGone {
            last = SellwildSDK.resolveConfig(
                partnerCode: "example", slug: "example-main", outcome: .denied, cacheDirectory: dir
            )
        }
        XCTAssertTrue(last.mobileZids.isEmpty)
        XCTAssertNil(SellwildConfigCache.load(partnerCode: "example", slug: "example-main", directory: dir))
    }

    func testGoodAnswerRestartsTheDeniedCount() {
        let good = SellwildSDK.FetchOutcome.payload(payload(["MOBILE_ZID": ["101"]]))
        _ = SellwildSDK.resolveConfig(partnerCode: "example", slug: "example-main", outcome: good, cacheDirectory: dir)
        for _ in 0..<(SellwildSDK.deniedAnswersBeforeGone - 1) {
            _ = SellwildSDK.resolveConfig(
                partnerCode: "example", slug: "example-main", outcome: .denied, cacheDirectory: dir
            )
        }
        _ = SellwildSDK.resolveConfig(partnerCode: "example", slug: "example-main", outcome: good, cacheDirectory: dir)
        let denied = SellwildSDK.resolveConfig(
            partnerCode: "example", slug: "example-main", outcome: .denied, cacheDirectory: dir
        )
        XCTAssertEqual(denied.mobileZids, ["101"])
    }

    func testDeniedMeansGoneOnlyAtTheLimit() {
        XCTAssertFalse(SellwildSDK.deniedMeansGone(count: 1))
        XCTAssertFalse(SellwildSDK.deniedMeansGone(count: SellwildSDK.deniedAnswersBeforeGone - 1))
        XCTAssertTrue(SellwildSDK.deniedMeansGone(count: SellwildSDK.deniedAnswersBeforeGone))
    }

    func testFailedOutcomeReusesSavedConfig() {
        _ = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main",
            outcome: .payload(payload(["MOBILE_ZID": ["101"]])), cacheDirectory: dir
        )
        let config = SellwildSDK.resolveConfig(
            partnerCode: "acme", slug: "acme-main", outcome: .failed, cacheDirectory: dir
        )
        XCTAssertEqual(config.mobileZids, ["101"])
    }
}
