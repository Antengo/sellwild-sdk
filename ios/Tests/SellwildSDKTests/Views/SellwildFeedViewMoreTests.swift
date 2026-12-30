import XCTest
import UIKit
@testable import SellwildSDK

/// Set-up shared by the feed view tests: listings and local picks through a
/// stub session, ad views made with the fake ad network and kept, and taps
/// presented through a recorder.
class FeedViewTestCase: ViewTestCase {

    var adViews: [SellwildAdView] = []
    var presented: [URL] = []
    /// The feed loads' clock: it stands still unless a test moves it.
    var clock = VirtualScheduler()
    var listingsAnswer: () throws -> StubURLProtocol.Response = { .init(status: 503) }
    var localizedAnswer: () throws -> StubURLProtocol.Response = { .init(status: 404) }

    override func setUp() {
        super.setUp()
        adViews = []
        presented = []
        clock = VirtualScheduler()
        SellwildListingCardView.cache.removeAllObjects()
        SellwildFeedView.environment = SellwildFeedView.Environment(
            makeAPIClient: { SellwildAPIClient(session: StubURLProtocol.makeSession()) },
            makeAdView: { [weak self] config, size, zone in
                let view = SellwildAdView(config: config, adSize: size, zoneId: zone)
                self?.adViews.append(view)
                return view
            },
            present: { [weak self] url, _ in self?.presented.append(url) },
            imageSession: StubURLProtocol.makeSession(),
            makeFeedFetcher: { SellwildURLSessionFetcher(session: StubURLProtocol.makeSession()) },
            scheduler: clock
        )
        StubURLProtocol.handler = { [weak self] request in
            guard let self else { return .init(status: 500) }
            if request.url?.host?.contains("sellwild-sports-cache") == true { return try self.localizedAnswer() }
            if ["png", "jpg", "jpeg", "webp"].contains(request.url?.pathExtension ?? "") {
                return .init(status: 200, body: testPNG())
            }
            return try self.listingsAnswer()
        }
    }

    override func tearDown() {
        SellwildFeedView.environment = .live
        SellwildListingCardView.cache.removeAllObjects()
        super.tearDown()
    }

    func listings(_ count: Int) throws -> [[String: Any]] {
        try (1...count).map { try ListingFactory.make(["id": "\($0)", "url": "https://sellwild.com/listing/\($0)"]) }
    }

    func answerListings(_ items: [[String: Any]]) throws {
        let data = try ListingsResponseFactory.data(listings: items)
        listingsAnswer = { .init(status: 200, headers: ["Content-Type": "application/json"], body: data) }
    }

    func feedConfig(_ overrides: [String: Any] = [:], col1: String? = "LGLB") throws -> SellwildConfig {
        var config = try AppConfigFactory.config(overrides, partnerCode: "minimal")
        config.col1 = col1
        config.mobileZids = ["43"]
        config.mobileBannerZid = "b1"
        config.gamTag = "/1/app/feed"
        return config
    }

    /// A feed, loaded until its delegate hears `ready`.
    func loadedFeed(_ config: SellwildConfig) -> (SellwildFeedView, FeedDelegateRecorder) {
        let feed = SellwildFeedView(config: config)
        let delegate = FeedDelegateRecorder()
        feed.delegate = delegate
        objc_setAssociatedObject(feed, &Self.delegateKey, delegate, .OBJC_ASSOCIATION_RETAIN)
        feed.frame = CGRect(x: 0, y: 0, width: 400, height: 3000)
        feed.load()
        spin { delegate.calls.contains { $0.hasPrefix("ready") || $0 == "fail" } }
        return (feed, delegate)
    }

    static var delegateKey: UInt8 = 0

    /// `loadedFeed` for a feed with a car lane, once its cars have answered
    /// and are mixed in (they come after `ready`, spec section 8.3): the load
    /// has nothing left to wait for.
    func loadedCarFeed(_ config: SellwildConfig) -> (SellwildFeedView, FeedDelegateRecorder) {
        let (feed, delegate) = loadedFeed(config)
        spin { self.clock.pending.isEmpty }
        return (feed, delegate)
    }

    func cell(_ feed: SellwildFeedView, _ row: Int) -> UITableViewCell {
        feed.tableView(feed.tableView, cellForRowAt: IndexPath(row: row, section: 0))
    }

    func card(in cell: UITableViewCell) -> SellwildListingCardView? {
        cell.contentView.subviews.compactMap { $0 as? SellwildListingCardView }.first
    }

    /// Puts the feed on screen so the table makes (and later reuses) its
    /// cells itself.
    func display(_ feed: SellwildFeedView) -> Host {
        let host = Host()
        host.add(feed)
        feed.frame = host.controller.view.bounds
        feed.tableView.layoutIfNeeded()
        return host
    }

    func shown(_ feed: SellwildFeedView, _ row: Int) throws -> UITableViewCell {
        try XCTUnwrap(feed.tableView.cellForRow(at: IndexPath(row: row, section: 0)))
    }

    func cardView(_ overrides: [String: Any]) throws -> SellwildListingCardView {
        let card = SellwildListingCardView()
        card.configure(config: try feedConfig(), listing: try ListingFactory.decoded(ListingFactory.make(overrides)))
        return card
    }
}

/// The feed's listing cards: the listing's text, and its photo downloaded,
/// cached, decoded or reported.
final class SellwildFeedViewMoreTests: FeedViewTestCase {

    // MARK: Listing card photos

    func testTheCardShowsTheListing() throws {
        let card = try cardView(["title": "Road bike", "price": "12.5", "currency": "GBP",
                                 "user": ["id": "95000012", "trustLevel": "3",
                                          "firstName": "Example", "lastName": "D"]])
        XCTAssertEqual(card.titleLabel.text, "Road bike")
        XCTAssertEqual(card.priceLabel.text, "£12.50")
        XCTAssertEqual(card.sellerLabel.text, "EXAMPLE D.  |  sellwild.com")
        spin { card.photoView.image != nil }
        XCTAssertNotNil(card.photoView.image)
        capture.none()
    }

    func testAPhotoIsDownloadedOnceThenCached() throws {
        let url = "https://cdn.example/photo-a.png"
        _ = try cardView(["photos": [["url": url]]])
        spin { SellwildListingCardView.cache.object(forKey: url as NSString) != nil }
        let second = try cardView(["photos": [["url": url]]])
        XCTAssertNotNil(second.photoView.image, "a memory hit shows at once")
        XCTAssertEqual(StubURLProtocol.requests.filter { $0.url?.absoluteString == url }.count, 1)
    }

    /// The light car files' photos are WebP, by address (spec section 3.4).
    func testAWebPPhotoIsShownByItsAddress() throws {
        let webP = try XCTUnwrap(Data(base64Encoded: "UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA"))
        StubURLProtocol.handler = { _ in .init(status: 200, headers: ["Content-Type": "image/webp"], body: webP) }
        let card = try cardView(["photos": [["url": "https://cdn.example/car.webp"]]])
        spin { card.photoView.image != nil }
        XCTAssertEqual(card.photoView.image?.size.width, 1)
        capture.none()
    }

    func testADataURIPhotoIsDecoded() throws {
        let card = try cardView(["photos": [["url": testPNGDataURI()]]])
        spin { card.photoView.image != nil }
        XCTAssertNotNil(card.photoView.image)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
        capture.none()
    }

    func testPhotosThatCannotShowAreReported() throws {
        _ = try cardView(["photos": [["url": "data:image/png;base64,bm90IGFuIGltYWdl"]]])
        spin { !self.capture.events.isEmpty }
        XCTAssertEqual(capture.only(.feedImageInvalid, label: .feed)?.attributes["msg"],
                       "listing photo: image data could not be decoded")

        resetCapture()
        _ = try cardView(["photos": [["url": "file:///etc/photo.png"]]])
        XCTAssertEqual(capture.only(.feedImageInvalid, label: .feed)?.attributes["msg"],
                       "listing photo URL is not http(s)")

        resetCapture()
        StubURLProtocol.handler = { _ in .init(status: 404) }
        _ = try cardView(["photos": [["url": "https://cdn.example/gone.jpg"]]])
        spin { !self.capture.events.isEmpty }
        let failed = capture.only(.feedImageNetwork, label: .feed)
        XCTAssertEqual(failed?.attributes["httpStatus"], "404")
        XCTAssertEqual(failed?.attributes["host"], "cdn.example")

        // Behavior change: an error answer is not shown even when its body is an image.
        resetCapture()
        StubURLProtocol.handler = { _ in .init(status: 500, body: testPNG()) }
        let errorPage = try cardView(["photos": [["url": "https://cdn.example/error.png"]]])
        spin { !self.capture.events.isEmpty }
        XCTAssertEqual(capture.only(.feedImageNetwork, label: .feed)?.attributes["httpStatus"], "500")
        XCTAssertNil(errorPage.photoView.image)

        resetCapture()
        StubURLProtocol.handler = { _ in .init(status: 200, body: Data("text".utf8)) }
        _ = try cardView(["photos": [["url": "https://cdn.example/text.jpg"]]])
        spin { !self.capture.events.isEmpty }
        XCTAssertEqual(capture.only(.feedImageInvalid, label: .feed)?.attributes["msg"],
                       "listing photo: image data could not be decoded")
    }

    func testAPhotoForAListingTheCardLeftIsDroppedAndACancelIsNotReported() throws {
        StubURLProtocol.handler = { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return .init(status: 200, body: testPNG())
        }
        let card = try cardView(["photos": [["url": "https://cdn.example/slow.png"]]])
        card.reset()
        XCTAssertNil(card.photoView.image)
        spin(timeout: 1) { false }
        XCTAssertNil(card.photoView.image)
        capture.none()

        let stale = try cardView(["photos": [["url": "https://cdn.example/stale.png"]]])
        let noPhotos = try ListingFactory.decoded(ListingFactory.make(["photos": [Any]()]))
        stale.configure(config: try feedConfig(), listing: noPhotos)
        spin(timeout: 1) { false }
        XCTAssertNil(stale.photoView.image, "the old photo does not land on the new listing")
    }

    func testTheFallbackCardTapIsOnlyOnWithAHandler() throws {
        let card = SellwildListingCardView()
        var taps = 0
        card.perform(NSSelectorFromString("tapped"))
        card.onTap = { taps += 1 }
        card.perform(NSSelectorFromString("tapped"))
        XCTAssertEqual(taps, 1)
    }
}
