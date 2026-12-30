import XCTest
@testable import SellwildSDK

/// When `configure` downloads and when it reuses: `SellwildConfigLoader` with a
/// fake CDN, a fake clock and a temp directory. The Android and JavaScript
/// tests check the same cases.
final class SellwildConfigLoaderTests: XCTestCase {

    /// A fake CDN and clock. Answers are used in order; the last one repeats.
    private final class Fake: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [SellwildSDK.FetchOutcome]
        private var _calls = 0
        private var _time: TimeInterval = 1000
        var delayNanos: UInt64 = 0

        init(_ answers: [SellwildSDK.FetchOutcome]) { self.answers = answers }
        var calls: Int { lock.withLock { _calls } }
        var time: TimeInterval { lock.withLock { _time } }
        func advance(_ seconds: TimeInterval) { lock.withLock { _time += seconds } }
        func answer() async -> SellwildSDK.FetchOutcome {
            let next: SellwildSDK.FetchOutcome = lock.withLock {
                _calls += 1
                return answers.count > 1 ? answers.removeFirst() : answers[0]
            }
            if delayNanos > 0 { try? await Task.sleep(nanoseconds: delayNanos) }
            return next
        }
    }

    private var dir: URL!

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SellwildConfigLoaderTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func titled(_ title: String) -> SellwildSDK.FetchOutcome {
        .payload(Data(#"{"TITLE":"\#(title)"}"#.utf8))
    }

    private func loader(_ fake: Fake) -> SellwildConfigLoader {
        SellwildConfigLoader(
            directory: dir, now: { fake.time }, fetch: { _, _, _, _ in await fake.answer() }
        )
    }

    private func load(
        _ loader: SellwildConfigLoader, slug: String = "main", timeout: TimeInterval = 5,
        cachedFirst: Bool = false
    ) async -> SellwildConfig {
        await loader.load(
            partnerCode: "acme", slug: slug, timeout: timeout,
            useCachedConfigFirst: cachedFirst, platform: "ios"
        )
    }

    func testReusesWithinFiveMinutesThenWaitsForANewDownload() async {
        let fake = Fake([titled("one"), titled("two")])
        let loader = loader(fake)
        let first = await load(loader)
        fake.advance(299)
        let second = await load(loader)
        XCTAssertEqual([first.title, second.title], ["one", "one"])
        XCTAssertEqual(fake.calls, 1)

        fake.advance(1)
        let third = await load(loader)
        XCTAssertEqual(third.title, "two")
        XCTAssertEqual(fake.calls, 2)
    }

    func testCallsMadeTogetherShareOneDownload() async {
        let fake = Fake([titled("one")])
        fake.delayNanos = 200_000_000
        let loader = loader(fake)
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<8 { group.addTask { await self.load(loader).title } }
            for await title in group { XCTAssertEqual(title, "one") }
        }
        XCTAssertEqual(fake.calls, 1)
    }

    func testAnotherSlugDownloadsItsOwn() async {
        let fake = Fake([titled("one"), titled("two")])
        let loader = loader(fake)
        _ = await load(loader)
        let other = await load(loader, slug: "other")
        XCTAssertEqual(other.title, "two")
    }

    func testAFailureUsesTheSavedCopyAndIsNotReused() async {
        let fake = Fake([titled("one"), .failed, titled("two")])
        let loader = loader(fake)
        _ = await load(loader)
        fake.advance(300)
        let offline = await load(loader)
        XCTAssertEqual(offline.title, "one")
        let next = await load(loader)
        XCTAssertEqual(next.title, "two")
        XCTAssertEqual(fake.calls, 3)
    }

    func testARemovedConfigIsNotReused() async {
        let fake = Fake([titled("one"), .gone, .failed])
        let loader = loader(fake)
        _ = await load(loader)
        fake.advance(300)
        let gone = await load(loader)
        XCTAssertNil(gone.remoteJSON)
        let after = await load(loader)
        XCTAssertNil(after.remoteJSON)
    }

    func testClearMakesTheNextCallDownload() async {
        let fake = Fake([titled("one"), titled("two")])
        let loader = loader(fake)
        _ = await load(loader)
        loader.clear()
        let next = await load(loader)
        XCTAssertEqual(next.title, "two")
    }

    func testADownloadClearedWhileItRunsAnswersItsCallerButIsNotKept() async throws {
        let fake = Fake([titled("one"), titled("two")])
        fake.delayNanos = 200_000_000
        let loader = loader(fake)
        async let first = load(loader)
        while fake.calls == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        loader.clear()
        let answered = await first
        XCTAssertEqual(answered.title, "one")
        XCTAssertNil(loader.takeDownloadMs(partnerCode: "acme", slug: "main"))
        let next = await load(loader)
        XCTAssertEqual(next.title, "two")
    }

    func testCachedFirstReturnsTheSavedCopyThenTheBackgroundDownload() async throws {
        let seed = Fake([titled("one")])
        _ = await load(loader(seed))

        let fake = Fake([titled("two")])
        fake.delayNanos = 100_000_000
        let relaunched = loader(fake)
        let atLaunch = await load(relaunched, cachedFirst: true)
        XCTAssertEqual(atLaunch.title, "one")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let next = await load(relaunched, cachedFirst: true)
        XCTAssertEqual(next.title, "two")
        XCTAssertEqual(fake.calls, 1)
    }
}
