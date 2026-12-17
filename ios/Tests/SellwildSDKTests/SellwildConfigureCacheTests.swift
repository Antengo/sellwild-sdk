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
        let body = try AppConfigFactory.missingBody()
        StubURLProtocol.handler = { _ in .init(status: 403, headers: ["Content-Type": "application/xml"], body: body) }
        bootstrapped = []
        let removed = await configure()
        assertDefaultsKept(removed)

        StubURLProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        bootstrapped = []
        let offline = await configure()
        assertDefaultsKept(offline)
        XCTAssertEqual(capture.events.map(\.action), ["config.fetch.http", "config.fetch.network"])
    }
}
