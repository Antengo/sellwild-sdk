import XCTest
import UIKit
@testable import SellwildSDK

/// JSON files answered by hand: a fetch waits until the test answers its URL.
final class HeldFetcher: SellwildJSONFetching {
    private let lock = NSLock()
    private var waiting: [(url: String, done: SellwildFetchDone)] = []

    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool, completion: @escaping SellwildFetchDone) {
        lock.lock(); defer { lock.unlock() }
        waiting.append((url.absoluteString, completion))
    }

    var urls: [String] { lock.lock(); defer { lock.unlock() }; return waiting.map(\.url) }

    /// Answers the oldest fetch whose URL holds `part`.
    func answer(_ part: String, _ outcome: SellwildFetchOutcome) -> Bool {
        lock.lock()
        let at = waiting.firstIndex { $0.url.contains(part) }
        let held = at.map { waiting.remove(at: $0) }
        lock.unlock()
        held?.done(outcome, 5)
        return held != nil
    }
}

/// A feed on screen whose feed file and local files the tests answer by hand.
class FeedStepsTestCase: FeedViewTestCase {

    typealias Answer = (Data?, URLResponse?, Error?) -> Void

    private var files = HeldFetcher()
    /// The feed file's requests not answered yet, oldest first.
    private var asks: [Answer] = []
    private let askLock = NSLock()
    var host: Host!

    override func setUp() {
        super.setUp()
        files = HeldFetcher()
        asks = []
        host = Host()
        SellwildFeedView.environment.makeFeedFetcher = { [unowned self] in self.files }
        SellwildFeedView.environment.makeAPIClient = { [unowned self] in
            let client = SellwildAPIClient(session: StubURLProtocol.makeSession())
            client.feedRetryDelay = 0.01
            client.load = { [unowned self] _, done in
                self.askLock.lock(); defer { self.askLock.unlock() }
                self.asks.append(done)
            }
            return client
        }
        _ = SharedEventsQueue.drain()
    }

    override func tearDown() {
        host = nil
        super.tearDown()
    }

    // MARK: Answers

    /// Waits for the feed file's next request and answers it.
    func answerFeed(_ items: [[String: Any]]?) throws {
        spin { self.askLock.lock(); defer { self.askLock.unlock() }; return !self.asks.isEmpty }
        askLock.lock()
        let ask = asks.isEmpty ? nil : asks.removeFirst()
        askLock.unlock()
        let answer = try XCTUnwrap(ask, "the feed file was not asked for")
        if let items {
            answer(try ListingsResponseFactory.data(listings: items), nil, nil)
        } else {
            answer(nil, nil, URLError(.timedOut))
        }
        drainMain()
    }

    func answerFile(_ part: String, _ outcome: SellwildFetchOutcome) {
        var answered = false
        spin { answered = answered || self.files.answer(part, outcome); return answered }
        XCTAssertTrue(answered, "\(part) was not asked for: \(files.urls)")
        drainMain()
    }

    func file(_ ids: [String]) throws -> SellwildFetchOutcome {
        .json(["result": ["rs": try ids.map { try ListingFactory.make(["id": $0, "remote_url": Factory.remove]) }]])
    }

    /// Answers the car lane with these cars.
    func answerCars(_ ids: [String]) throws {
        answerFile("/states/tx.json", .json(["v": 1, "lane": "examplecars", "state": "TX", "slices": ["car-1"]]))
        answerFile("/s/car-1.json", try file(ids))
    }

    // MARK: The feed

    func carConfig(_ overrides: [String: Any] = [:], col1: String) throws -> SellwildConfig {
        SellwildGeoStore.current = SellwildGeo(state: "TX")
        let lanes: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
        return try feedConfig(lanes.merging(overrides) { $1 }, col1: col1)
    }

    /// A feed on screen, asked to load.
    func loadingFeed(_ config: SellwildConfig) -> (SellwildFeedView, FeedDelegateRecorder) {
        let feed = SellwildFeedView(config: config)
        let delegate = FeedDelegateRecorder()
        feed.delegate = delegate
        objc_setAssociatedObject(feed, &Self.delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN)
        host.add(feed)
        feed.frame = host.controller.view.bounds
        feed.tableView.layoutIfNeeded()
        feed.load()
        return (feed, delegate)
    }

    func adCells(_ feed: SellwildFeedView) -> [SellwildFeedAdRowCell] {
        feed.tableView.visibleCells.compactMap { $0 as? SellwildFeedAdRowCell }
    }

    func listingIds(_ feed: SellwildFeedView) -> [String] {
        feed.rows.compactMap { if case .listing(let listing) = $0 { return listing.id } else { return nil } }
    }

    func events() -> [[String: Any]] {
        SharedEventsQueue.drain().flatMap { request -> [[String: Any]] in
            (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [[String: Any]] ?? []
        }
    }

    func count(_ name: String, in events: [[String: Any]]) -> Int {
        events.filter { $0["event"] as? String == name }.count
    }

    /// Keys of the rows on screen, top first.
    func onScreen(_ feed: SellwildFeedView) -> [String] {
        feed.tableView.layoutIfNeeded()
        return (feed.tableView.indexPathsForVisibleRows ?? []).map { feed.rowKeys[$0.row] }
    }
}

/// The feed file's first try misses (spec/FEED-PARITY.md section 8.3.3): the
/// ads are drawn alone, and the listings join them.
final class SellwildFeedStepsTests: FeedStepsTestCase {

    func testTheAdsAreDrawnAfterTheFirstMissAndTheListingsJoinThem() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(col1: "LGLLGLLG"))
        XCTAssertEqual(feed.rowKeys, ["header"])
        try answerFeed(nil)
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(feed.rowKeys, ["header", "ad:0:G:43", "ad:1:G:43", "ad:2:G:43"], "no wait for the retry")
        let ads = adViews
        XCTAssertFalse(ads.isEmpty)
        let first = try XCTUnwrap(adCells(feed).first)
        XCTAssertEqual(delegate.calls, [], "neither loaded nor failed yet")

        try answerFeed(listings(6))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(listingIds(feed), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(feed.rowKeys[2], "ad:0:G:43")
        XCTAssertTrue(try shown(feed, 2) === first, "the ad row on screen keeps its cell")
        XCTAssertNotNil(ads.first?.window)
        XCTAssertTrue(adViews.prefix(ads.count).elementsEqual(ads, by: ===))
        XCTAssertEqual(adViews.count, ads.count, "no ad is asked for twice")
        XCTAssertEqual(delegate.calls, ["load", "ready 6"])
        let sent = events()
        XCTAssertEqual(count("view", in: sent), 1)
        XCTAssertEqual(count("listingsError", in: sent), 0, "the retry answered")
        capture.none()
    }

    func testTheAdsStayWhenTheRetryMissesToo() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(col1: "LGLLG"))
        try answerFeed(nil)
        feed.tableView.layoutIfNeeded()
        let cells = adCells(feed)
        let ads = adViews.count
        XCTAssertEqual(cells.count, 2)
        XCTAssertEqual(count("listingsError", in: events()), 0, "only the last miss is an error")
        try answerFeed(nil)
        spin { delegate.calls.contains("fail") }
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(delegate.calls, ["fail"])
        XCTAssertTrue(adCells(feed).elementsEqual(cells, by: ===))
        XCTAssertEqual(adViews.count, ads)
        XCTAssertEqual(count("listingsError", in: events()), 1)
    }

    func testStandInsWaitForTheRetryWithTheirAds() throws {
        let config = try feedConfig(["MOBILE_FEED_ADS_BEFORE_LISTINGS": true], col1: "LLGLLGLLG")
        let (feed, _) = loadingFeed(config)
        let before = feed.rowKeys
        let first = try XCTUnwrap(adCells(feed).first)
        try answerFeed(nil)
        XCTAssertEqual(feed.rowKeys, before, "the ads are on screen already: nothing jumps")
        try answerFeed(listings(6))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(listingIds(feed), ["1", "2", "3", "4", "5", "6"])
        XCTAssertTrue(try shown(feed, 3) === first)
    }

    func testAMissOfAnOlderLoadOrWithRowsOnScreenDrawsNothing() throws {
        let (feed, _) = loadingFeed(try feedConfig(col1: "LG"))
        feed.load()
        try answerFeed(nil)
        XCTAssertEqual(feed.rowKeys, ["header"], "the older load's miss")
        try answerFeed(listings(1))
        let rows = feed.rowKeys
        XCTAssertEqual(rows, ["header", "listing:1#1", "ad:0:G:43"])
        feed.apiClient.clearCache()
        feed.load()
        // The older load's retry and the new load's first try.
        try answerFeed(nil)
        try answerFeed(nil)
        XCTAssertEqual(feed.rowKeys, rows, "a refresh keeps the rows it has")
    }

    func testListingsJoiningAboveDoNotPushTheAdTheReaderLooksAt() throws {
        var config = try feedConfig(col1: "LLGLLGLLGLLGLLG")
        config.mobileZids = ["43", "44", "45", "46", "47"]
        let (feed, _) = loadingFeed(config)
        try answerFeed(nil)
        feed.tableView.layoutIfNeeded()
        feed.tableView.setContentOffset(CGPoint(x: 0, y: 330), animated: false)
        feed.tableView.layoutIfNeeded()
        let cell = try shown(feed, 2)
        let ad = try XCTUnwrap(adViews.first { $0.zoneId == "44" })
        XCTAssertTrue(ad.isDescendant(of: cell))
        let top = cell.convert(cell.bounds, to: feed).minY
        let ads = adViews.count

        try answerFeed(listings(10))
        XCTAssertTrue(try shown(feed, 6) === cell, "two more cards above each ad; it keeps its cell")
        XCTAssertTrue(ad.isDescendant(of: cell))
        XCTAssertEqual(cell.convert(cell.bounds, to: feed).minY, top, accuracy: 1)
        XCTAssertEqual(adViews.count, ads, "no ad is asked for twice")
    }
}
