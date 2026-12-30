import XCTest
import UIKit
@testable import SellwildSDK

/// A feed on screen whose feed file and local files the tests answer by hand.
class FeedStepsTestCase: FeedViewTestCase {

    typealias Answer = (Data?, URLResponse?, Error?) -> Void

    private(set) var files = HeldFetcher()
    /// The feed file's requests not answered yet, oldest first.
    private var asks: [(id: Int, done: Answer)] = []
    private var askCount = 0
    /// The feed whose listings `answerFeed` answers.
    weak var loading: SellwildFeedView?
    private let askLock = NSLock()
    var host: Host!

    override func setUp() {
        super.setUp()
        files = HeldFetcher()
        asks = []
        askCount = 0
        host = Host()
        SellwildFeedView.environment.makeFeedFetcher = { [unowned self] in self.files }
        SellwildFeedView.environment.makeAPIClient = { [unowned self] in
            let client = SellwildAPIClient(session: StubURLProtocol.makeSession())
            client.feedRetryDelay = 0.01
            client.load = { [unowned self] _, done in
                self.askLock.lock(); defer { self.askLock.unlock() }
                self.askCount += 1
                let id = self.askCount
                self.asks.append((id, done))
                return SellwildCancel { [weak self] in
                    guard let self else { return }
                    self.askLock.lock(); defer { self.askLock.unlock() }
                    self.asks.removeAll { $0.id == id }
                }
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

    /// The feed file's requests nobody has answered or called off.
    var feedAsks: Int { askLock.lock(); defer { askLock.unlock() }; return asks.count }

    /// Waits for the feed file's next request, answers it, and waits until
    /// the feed has drawn the cards, or has asked again after a miss.
    func answerFeed(_ items: [[String: Any]]?) throws {
        spin { self.askLock.lock(); defer { self.askLock.unlock() }; return !self.asks.isEmpty }
        askLock.lock()
        let ask = asks.isEmpty ? nil : asks.removeFirst().done
        askLock.unlock()
        let answer = try XCTUnwrap(ask, "the feed file was not asked for")
        if let items {
            let old = loading?.exposure
            answer(try ListingsResponseFactory.data(listings: items), nil, nil)
            spin { self.loading == nil || self.loading?.exposure !== old }
        } else {
            answer(nil, nil, URLError(.timedOut))
            spin(timeout: 0.5) { self.feedAsks > 0 }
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

    /// Answers the pub's manifest and its one slice.
    func answerSlices(_ ids: [String]) throws {
        answerFile("/slices/pubs/", .json(["rv": "r1", "slices": ["s-a1"]]))
        answerFile("/slices/s-a1", try file(ids))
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
        loading = feed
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

/// The feed file's first try misses, or 1500 ms go by without cards
/// (spec/FEED-PARITY.md section 8.3.3): the ads are drawn alone, and the
/// listings join them.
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

    func testTheAdsAreDrawnAloneOnceTheCardsAreLate() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(col1: "LGLLGLLG"))
        clock.advance(to: 1.499)
        XCTAssertEqual(feed.rowKeys, ["header"])
        clock.advance(to: 1.5)
        XCTAssertEqual(feed.rowKeys, ["header", "ad:0:G:43", "ad:1:G:43", "ad:2:G:43"])
        feed.tableView.layoutIfNeeded()
        let ads = adViews
        XCTAssertEqual(ads.count, 3)
        XCTAssertEqual(feedAsks, 1, "the one request is still awaited")

        try answerFeed(listings(6))
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(listingIds(feed), ["1", "2", "3", "4", "5"])
        XCTAssertTrue(adViews.elementsEqual(ads, by: ===), "no ad is asked for twice")
        XCTAssertEqual(delegate.calls, ["load", "ready 6"])
        clock.advance(to: 60)
        XCTAssertEqual(delegate.calls, ["load", "ready 6"])
        XCTAssertEqual(count("view", in: events()), 1)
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

    func testANewLoadCallsTheOlderOneOff() throws {
        let (feed, _) = loadingFeed(try feedConfig(col1: "LG"))
        feed.load()
        spin { self.feedAsks == 1 }
        XCTAssertEqual(feedAsks, 1, "the older load's request is gone")
        clock.advance(to: 1.499)
        XCTAssertEqual(feed.rowKeys, ["header"])
        try answerFeed(listings(1))
        XCTAssertEqual(feed.rowKeys, ["header", "listing:1#1", "ad:0:G:43"])
    }

    /// A refresh that fails leaves the cards and their load alone: it can
    /// still send its feedView, with its own counts.
    func testARefreshThatMissesKeepsTheRowsAndTheirLoad() throws {
        let (feed, delegate) = loadingFeed(try feedConfig(col1: "LGL"))
        try answerFeed(listings(2))
        feed.tableView.layoutIfNeeded()
        let rows = feed.rowKeys
        feed.exposure?.noteViewable("1")
        _ = events()

        feed.apiClient.clearCache()
        feed.load()
        XCTAssertEqual(count("feedView", in: events()), 0, "nothing has taken its place yet")
        try answerFeed(nil)
        clock.advance(by: 5)
        XCTAssertEqual(feed.rowKeys, rows, "a refresh keeps the rows it has")
        try answerFeed(nil)
        spin { delegate.calls.contains("fail") }
        XCTAssertEqual(feed.rowKeys, rows)
        feed.exposure?.noteViewable("2")
        feed.handleListingTap(try makeListing("2"))
        feed.removeFromSuperview()
        let views = events().filter { $0["event"] as? String == "feedView" }
        XCTAssertEqual(views.count, 1)
        let fields = views.first?["attributes"] as? [String: String]
        XCTAssertEqual(fields?["pf_ids"], "1,2")
        XCTAssertEqual(fields?["pf_fk"], "1")
    }

    func testARefreshThatWorksEndsTheOldLoadsFeedView() throws {
        let (feed, _) = loadingFeed(try feedConfig(col1: "LGL"))
        try answerFeed(listings(2))
        feed.exposure?.noteViewable("1")
        feed.apiClient.clearCache()
        feed.load()
        _ = events()
        try answerFeed(listings(1))
        let views = events().filter { $0["event"] as? String == "feedView" }
        XCTAssertEqual(views.map { ($0["attributes"] as? [String: String])?["pf_ids"] }, ["1"])
        XCTAssertNil(feed.exposure?.takeFeedView(), "the new load has nothing to say yet")
    }

    /// A host that lets go of the feed ends its load too.
    func testAFeedThatIsDeallocatedSendsItsFeedView() throws {
        weak var gone: SellwildFeedView?
        try autoreleasepool {
            var feed: SellwildFeedView? = SellwildFeedView(config: try feedConfig(col1: "LL"))
            loading = feed
            feed?.load()
            try answerFeed(listings(2))
            feed?.exposure?.noteViewable("2")
            _ = events()
            gone = feed
            feed = nil
        }
        spin { gone == nil }
        XCTAssertNil(gone)
        let views = events().filter { $0["event"] as? String == "feedView" }
        XCTAssertEqual(views.map { ($0["attributes"] as? [String: String])?["pf_ids"] }, ["2"])
    }

    func testAFeedThatIsDeallocatedCallsItsLoadOff() throws {
        weak var gone: SellwildFeedView?
        try autoreleasepool {
            let feed = SellwildFeedView(config: try carConfig(["SLICES": true], col1: "LL"))
            feed.load()
            spin { self.files.urls.count == 2 }
            gone = feed
        }
        spin { gone == nil }
        XCTAssertNil(gone)
        XCTAssertEqual(files.urls, [], "\(files.cancelled)")
        clock.advance(to: 10)
        XCTAssertEqual(feedAsks, 0)
        capture.none()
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
