import XCTest
import UIKit
@testable import SellwildSDK

/// The feed view's web parity parts end to end: house cards from the car
/// lane's extra files, local car places, viewability sampling, the app's
/// lifecycle, slow and failed loads, and taps (spec/FEED-PARITY.md sections
/// 3, 5, 6 and 7).
final class SellwildFeedViewParityTests: FeedViewTestCase {

    private let lanes: [String: Any] = ["LOCAL_CAR_LANES": [["lane": "examplecars", "percent": 50]]]
    private let carCDN = "https://cache.sellwild.com/vehicles/examplecars/"

    /// A car listing with a photo, so a house card may show it.
    private func car(_ id: String, _ title: String, place: String? = nil) throws -> [String: Any] {
        var car = try ListingFactory.make(["id": id, "title": title, "url": "https://sellwild.com/listing/\(id)",
                                           "dataSourceId": "7", "remote_url": Factory.remove])
        if let place { car["locationText"] = place }
        return car
    }

    private func file(_ items: [[String: Any]]) throws -> StubURLProtocol.Response {
        try .json(["result": ["rs": items]])
    }

    /// The feed file, a state manifest with 3 car slices, and a car file for
    /// each: `cars[n]` for slice n.
    private func answerCars(_ cars: [Int: [[String: Any]]], feed: [[String: Any]],
                            hold: ((URLRequest) -> Void)? = nil) throws {
        let feedData = try ListingsResponseFactory.data(listings: feed)
        let manifest = ["v": 1, "lane": "examplecars", "state": "TX",
                        "slices": ["examplecars-tx-1", "examplecars-tx-2", "examplecars-tx-3"]] as [String: Any]
        let carCDN = self.carCDN
        StubURLProtocol.handler = { [weak self] request in
            hold?(request)
            let url = request.url?.absoluteString ?? ""
            if ["png", "jpg", "jpeg", "webp"].contains(request.url?.pathExtension ?? "") {
                return .init(status: 200, body: testPNG())
            }
            if url == carCDN + "states/tx.json" { return try .json(manifest) }
            for (n, list) in cars where url == carCDN + "s/examplecars-tx-\(n).json" {
                return try self?.file(list) ?? .init(status: 500)
            }
            if url.hasPrefix(carCDN) { return .init(status: 404) }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: feedData)
        }
    }

    private func carFeed(_ col1: String = "LGL") throws -> SellwildConfig {
        SellwildGeoStore.current = SellwildGeo(state: "TX")
        return try feedConfig(lanes, col1: col1)
    }

    // MARK: House cards

    func testAnEmptySlotShowsAnExtraCarAKindNoCardShows() throws {
        try answerCars([1: [try car("c1", "2024 Kia Soul", place: "Dublin, OH")],
                        2: [try car("c2", "2024 Honda Civic")],
                        3: [try car("c3", "2024 Mazda CX-5", place: "  ")]],
                       feed: try listings(3))
        let (feed, delegate) = loadedCarFeed(try carFeed())
        let host = display(feed)
        XCTAssertEqual(feed.listings.count, 4, "the slice's car is inserted")
        let ad = try XCTUnwrap(adViews.first)
        let adCell = try XCTUnwrap(ad.superview?.superview as? UITableViewCell)
        let adDelegate = try XCTUnwrap(ad.delegate)

        adDelegate.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        adDelegate.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        let houseCard = try XCTUnwrap(card(in: adCell))
        spin { !houseCard.isHidden }
        XCTAssertFalse(houseCard.isHidden)
        let carTitles = ["2024 Kia Soul", "2024 Honda Civic", "2024 Mazda CX-5"]
        XCTAssertTrue(carTitles.contains(houseCard.titleLabel.text ?? ""),
                      "an extra car, not the feed's own pick: \(houseCard.titleLabel.text ?? "")")
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 1, "the first answer was dropped")

        adDelegate.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        XCTAssertEqual(delegate.calls.filter { $0 == "house 43" }.count, 2, "another no-fill counts again")

        feed.sampleViewable()
        XCTAssertFalse(houseCard.isHidden, "sampling leaves the card as it is")
        withExtendedLifetime(host) {}
    }

    func testALocalCarShowsItsPlace() throws {
        // Every car file holds the same cars, so whichever is the local one has them.
        let slice = [try car("c1", "2024 Kia Soul", place: " Dublin, OH "),
                     try car("c4", "2024 Kia Rio", place: "Akron, OH"),
                     try car("c5", "2024 Kia K5", place: " "), try car("c6", "2024 Ford F-150")]
        try answerCars([1: slice, 2: slice, 3: slice], feed: try listings(6))
        let (feed, _) = loadedCarFeed(try carFeed("LLLLLLLLLL"))
        let decoded = { (id: String, place: String?) in
            try ListingFactory.decoded(try self.car(id, "2024 Kia", place: place))
        }
        XCTAssertEqual(feed.place(of: try decoded("c1", " Dublin, OH ")), "Dublin, OH")
        XCTAssertNil(feed.place(of: try decoded("c4", nil)), "no place")
        XCTAssertNil(feed.place(of: try decoded("c5", " ")), "a blank place")
        XCTAssertNil(feed.place(of: try decoded("1", "Here")), "a feed listing shows its seller, not a place")
        let places = (0..<feed.tableView(feed.tableView, numberOfRowsInSection: 0)).compactMap {
            card(in: cell(feed, $0))?.placeLabel.text
        }
        XCTAssertFalse(places.isEmpty, "a car's card shows its place")
        XCTAssertTrue(Set(places).isSubset(of: ["Dublin, OH", "Akron, OH"]), "\(places)")
    }

    func testNoExtraCarAndNoFeedListingKeepsTheSlot() throws {
        // No feed listing to spare, and every car file is missing.
        try answerCars([:], feed: [])
        let (feed, delegate) = loadedCarFeed(try carFeed("LGL"))
        XCTAssertTrue(feed.hasHouseCars, "the car lane is on: \(delegate.calls)")
        let host = display(feed)
        let ad = try XCTUnwrap(adViews.first)
        let adCell = try XCTUnwrap(ad.superview?.superview as? UITableViewCell)
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        spin(timeout: 2) { false }
        XCTAssertEqual(card(in: adCell)?.isHidden, true, "nothing new to show: the ad slot stays")
        XCTAssertFalse(ad.isHidden)
        XCTAssertFalse(delegate.calls.contains("house 43"))
        withExtendedLifetime(host) {}
    }

    func testAHouseCardAnswerForAnOlderLoadIsDropped() throws {
        try answerCars([1: [try car("c1", "2024 Kia Soul")], 2: [try car("c2", "2024 Honda Civic")]],
                       feed: try listings(3))
        let (feed, delegate) = loadedCarFeed(try carFeed())
        let host = display(feed)
        let ad = try XCTUnwrap(adViews.first)
        ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        feed.load()
        spin { delegate.calls.filter { $0.hasPrefix("ready") }.count == 2 }
        drainMain()
        XCTAssertFalse(delegate.calls.contains("house 43"), "the older load's house card never shows")
        withExtendedLifetime(host) {}
    }

    // MARK: Ad slot size

    func testTheSlotFollowsTheCreativesSize() throws {
        try answerListings(listings(2))
        let (feed, _) = loadedFeed(try feedConfig(col1: "GL"))
        let host = display(feed)
        let ad = try XCTUnwrap(adViews.first)
        let adDelegate = try XCTUnwrap(ad.delegate)
        let height = { ad.constraints.first { $0.firstAttribute == .height && $0.relation == .equal }?.constant }
        adDelegate.sellwildAdView?(ad, didRenderWithSize: CGSize(width: 300, height: 600))
        XCTAssertEqual(height(), 600)
        adDelegate.sellwildAdView?(ad, didRenderWithSize: CGSize(width: 300, height: 600))
        XCTAssertEqual(height(), 600, "the same size: nothing to do")
        adDelegate.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        adDelegate.sellwildAdView?(ad, didRenderWithSize: CGSize(width: 320, height: 50))
        adDelegate.sellwildAdViewDidLoad?(ad)
        XCTAssertEqual(height(), 50, "sized while the house card showed, kept once the ad fills")
        withExtendedLifetime(host) {}
    }

    // MARK: Viewability and lifecycle

    func testSamplingNeedsALoadAndAWindow() throws {
        try answerListings(listings(2))
        let fresh = SellwildFeedView(config: try feedConfig())
        fresh.sampleViewable()
        let (feed, _) = loadedFeed(try feedConfig(col1: "LGL"))
        feed.sampleViewable()
        let host = display(feed)
        feed.isHidden = true
        feed.sampleViewable()
        feed.isHidden = false
        feed.alpha = 0
        feed.sampleViewable()
        feed.alpha = 1
        feed.sampleViewable()
        XCTAssertNotNil(feed.window)
        withExtendedLifetime(host) {}
    }

    func testTheAppGoingInactiveStopsSampling() throws {
        try answerListings(listings(2))
        let (feed, _) = loadedFeed(try feedConfig())
        let center = NotificationCenter.default
        center.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(feed.appActive)
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(feed.appActive)
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertTrue(feed.appActive, "the background sends the feedView; the app is still active")
    }

    // MARK: Loads

    func testAFailedReloadKeepsTheRowsOnScreen() throws {
        try answerListings(listings(2))
        let (feed, delegate) = loadedFeed(try feedConfig(col1: "LGL"))
        let rows = feed.tableView.numberOfRows(inSection: 0)
        listingsAnswer = { .init(status: 404) }
        feed.load()
        spin { delegate.calls.contains("fail") }
        XCTAssertEqual(feed.tableView.numberOfRows(inSection: 0), rows)
    }

    func testOnlyTheNewestOfTwoLoadsRenders() throws {
        try answerListings(listings(2))
        let feed = SellwildFeedView(config: try feedConfig())
        let delegate = FeedDelegateRecorder()
        feed.delegate = delegate
        feed.load()
        feed.load()
        spin { delegate.calls.contains { $0.hasPrefix("ready") } }
        drainMain()
        XCTAssertEqual(delegate.calls.filter { $0.hasPrefix("ready") }.count, 1)
    }

    func testASlowSliceLoadOvertakenByANewOneIsDropped() throws {
        let feedData = try ListingsResponseFactory.data(listings: listings(2))
        let slice = try file([try car("late", "Late")])
        let lock = NSLock()
        var manifests = 0
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.contains("/slices/s-") { return slice }
            if path.contains("/slices/") {
                lock.lock()
                manifests += 1
                let first = manifests == 1
                lock.unlock()
                guard first else { return .init(status: 404) }
                Thread.sleep(forTimeInterval: 0.5)
                return try .json(["slices": ["s-a1"]])
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], body: feedData)
        }
        let feed = SellwildFeedView(config: try feedConfig(["SLICES": true]))
        let delegate = FeedDelegateRecorder()
        feed.delegate = delegate
        feed.load()
        spin { lock.lock(); defer { lock.unlock() }; return manifests == 1 }
        feed.load()
        spin { StubURLProtocol.requests.contains { $0.url?.path.contains("/slices/s-") == true } }
        spin(timeout: 0.5) { false }
        XCTAssertEqual(feed.listings.map(\.id), ["1", "2"], "the first load's slice is never mixed in")
        XCTAssertEqual(feed.exposure?.tag.swr, "fallback")
        XCTAssertEqual(delegate.calls.filter { $0.hasPrefix("ready") }.count, 2, "each load drew its feed file")
    }

    // MARK: Taps

    func testATapBeforeAnyLoadIsTaggedBase() throws {
        let feed = SellwildFeedView(config: try feedConfig())
        let host = display(feed)
        feed.handleListingTap(try makeListing("9"))
        withExtendedLifetime(host) {}
        XCTAssertEqual(presented.count, 1)
        XCTAssertTrue(presented.first?.absoluteString.contains("/product/9?") == true)
    }

    func testALinkThatCannotOpenIsReportedAndIsNotAClick() throws {
        try answerListings(listings(1))
        let (feed, _) = loadedFeed(try feedConfig())
        resetCapture()
        feed.handleListingTap(try makeListing("9", ["url": "https://[bad/x"]))
        XCTAssertEqual(presented, [])
        XCTAssertNotNil(capture.only(.feedOpenUrlInvalid, label: .feed))
    }
}
