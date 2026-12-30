import XCTest
@testable import SellwildSDK

/// `SellwildSDK.configure` and the saved (last good) config: reused when a
/// fetch fails, deleted when the config is removed.
final class SellwildConfigureCacheTests: SellwildConfigureTestCase {

    // MARK: Saved config

    func testFailedFetchReusesTheSavedConfigAndIsStillReported() async throws {
        let raw = try AppConfigFactory.make()
        respond(raw)
        let fresh = await configure()
        XCTAssertTrue(capture.events.isEmpty)

        StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let saved = await configure()

        XCTAssertEqual(saved.listingsUrl, fresh.listingsUrl)
        XCTAssertEqual(saved.remoteJSON, fresh.remoteJSON, "the saved payload is applied as a fresh one")
        XCTAssertEqual(capture.events.map(\.action), ["config.fetch.network"])
    }

    func testRemovedConfigDeletesTheSavedOne() async throws {
        respond(try AppConfigFactory.make())
        _ = await configure()
        StubURLProtocol.handler = { _ in .init(status: 404) }
        bootstrapped = []
        let removed = await configure()
        assertDefaultsKept(removed)

        StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        bootstrapped = []
        let offline = await configure()
        assertDefaultsKept(offline)
        XCTAssertEqual(capture.events.map(\.action), ["config.fetch.http", "config.fetch.network"])
    }

    /// One 403 can be a CDN hiccup, so the saved config goes at the third in a row.
    func testTheThirdDeniedAnswerInARowDeletesTheSavedConfig() async throws {
        respond(try AppConfigFactory.make())
        let fresh = await configure()
        let body = try AppConfigFactory.missingBody()
        StubURLProtocol.handler = { _ in .init(status: 403, headers: ["Content-Type": "application/xml"], body: body) }
        for _ in 1..<SellwildSDK.deniedAnswersBeforeGone {
            let kept = await configure()
            XCTAssertEqual(kept.remoteJSON, fresh.remoteJSON)
        }
        bootstrapped = []
        assertDefaultsKept(await configure())
        XCTAssertEqual(Set(capture.events.map(\.action)), ["config.fetch.http"])
        XCTAssertEqual(capture.events.first?.attributes["httpStatus"], "403")
    }

    // MARK: Reuse

    func testASecondConfigureReusesTheDownloadAndTimesItOnce() async throws {
        var pushed: [SellwildTimingCore.Event] = []
        SellwildTiming.setDependencies(SellwildTiming.Dependencies(push: { pushed.append($0) }, now: { 1 },
                                                                   uid: { "u" }, monotonic: { 10 }))
        let raw = try AppConfigFactory.make(["TIMING_SAMPLE_RATE": 1])
        respond(raw)
        let environment = makeEnvironment()
        for _ in 0..<2 {
            let config = await configure(in: environment)
            XCTAssertEqual(config.listingsUrl, raw["LISTINGS"] as? String)
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
        XCTAssertEqual(bootstrapped.count, 2, "the rest of configure runs every time")
        XCTAssertEqual(pushed.map(\.action), ["config.fetch"], "a reused config is no download")
    }

    func testTheSavedConfigFirstDoesNotWaitForTheDownload() async throws {
        respond(try AppConfigFactory.make(["TITLE": "saved"]))
        _ = await configure()
        respond(try AppConfigFactory.make(["TITLE": "new"]))
        let environment = makeEnvironment()
        let config = await configure(in: environment, useCachedConfigFirst: true)
        XCTAssertEqual(config.title, "saved")
        // Joins the download still running, so it can't write after this test's folder is gone.
        let next = await configure(in: environment)
        XCTAssertEqual(next.title, "new")
    }

    func testRemoteConfigJSONSharesTheDownloadAndClearForcesANewOne() async throws {
        let saved = SellwildSDK.environment
        defer { SellwildSDK.environment = saved }
        SellwildSDK.environment = makeEnvironment()
        respond(try AppConfigFactory.make())

        let first = await SellwildSDK.remoteConfigJSON(partnerCode: "acme", slug: "acme-acme")
        XCTAssertNotNil(first)
        XCTAssertEqual(SellwildFailures.context.partnerCode, "acme", "a failed download carries the partner")
        _ = await SellwildSDK.remoteConfigJSON(partnerCode: "acme", slug: "acme-acme")
        XCTAssertEqual(StubURLProtocol.requests.count, 1)

        SellwildSDK.clearRemoteConfigCache()
        _ = await SellwildSDK.remoteConfigJSON(partnerCode: "acme", slug: "acme-acme")
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testRemoteConfigJSONTimesEachDownloadOnceUnderTheConfigsOwnFlags() async throws {
        let saved = SellwildSDK.environment
        defer { SellwildSDK.environment = saved }
        SellwildSDK.environment = makeEnvironment()
        var pushed: [SellwildTimingCore.Event] = []
        var clock: TimeInterval = 10
        SellwildTiming.setDependencies(SellwildTiming.Dependencies(
            push: { pushed.append($0) }, now: { 1 }, uid: { "u" },
            monotonic: { defer { clock += 3.5 }; return clock }
        ))
        respond(try AppConfigFactory.make(["TIMING_SAMPLE_RATE": 1, "FAILURES_SAMPLE_RATE": 1]))

        for _ in 0..<2 {
            _ = await SellwildSDK.remoteConfigJSON(partnerCode: "acme", slug: "acme-acme")
        }

        XCTAssertEqual(pushed.map(\.action), ["config.fetch"], "a reused config is no download")
        XCTAssertEqual(pushed.first?.attributes["ms"], "3500")
        XCTAssertEqual(capture.events.map(\.action), ["config.fetch.slow"])
        XCTAssertEqual(SellwildFailures.context.failuresSampleRate as? Int, 1)
    }
}
