import XCTest
import UIKit
import GoogleMobileAds
@testable import SellwildSDK

/// Records every `SellwildFeedViewDelegate` call.
final class FeedDelegateRecorder: SellwildFeedViewDelegate {
    var calls: [String] = []
    var consumeTaps = false
    var heights: [CGFloat] = []

    func sellwildFeed(_ feed: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool {
        calls.append("tap \(listing.id)")
        return consumeTaps
    }
    func sellwildFeed(_ feed: SellwildFeedView, didRecordAdImpressionForZoneId zoneId: String) { calls.append("impression \(zoneId)") }
    func sellwildFeed(_ feed: SellwildFeedView, didRecordAdClickForZoneId zoneId: String) { calls.append("click \(zoneId)") }
    func sellwildFeedDidLoad(_ feed: SellwildFeedView) { calls.append("load") }
    func sellwildFeed(_ feed: SellwildFeedView, didBecomeReadyWithListingCount count: Int) { calls.append("ready \(count)") }
    func sellwildFeed(_ feed: SellwildFeedView, didFailWithError message: String) { calls.append("fail") }
    func sellwildFeed(_ feed: SellwildFeedView, didChangeContentHeight height: CGFloat) { heights.append(height) }
    func sellwildFeed(_ feed: SellwildFeedView, didRecordHouseAdImpressionForZoneId zoneId: String) { calls.append("house \(zoneId)") }
}

/// A delegate that takes every default.
final class DefaultFeedDelegate: SellwildFeedViewDelegate {}

/// The native feed shell: listings through a stub session, ad rows built
/// from `SellwildAdView` with the fake ad network, taps presented through a
/// recorder. Set-up is in FeedViewTestCase; the listing card photos are in
/// SellwildFeedViewMoreTests.
final class SellwildFeedViewTests: FeedViewTestCase {

    // MARK: Load

    func testLoadRendersTheScheduleWithUniqueGPIDs() throws {
        try answerListings(listings(2))
        var feedAndDelegate: (SellwildFeedView, FeedDelegateRecorder)?
        let lines = try debugLines { feedAndDelegate = loadedFeed(try feedConfig(["GPID_BASE": "/1/app"], col1: " lgglb ")) }
        let (feed, delegate) = try XCTUnwrap(feedAndDelegate)
        XCTAssertEqual(delegate.calls, ["load", "ready 2"])
        XCTAssertEqual(feed.tableView(feed.tableView, numberOfRowsInSection: 0), 6, "header, L, G, G, L, B")
        XCTAssertTrue(lines.contains { $0.contains("feed load() partner=minimal col1= lgglb ") }, "\(lines)")
        XCTAssertTrue(lines.contains("[Sellwild] feed rows=6 listings=2"), "\(lines)")

        for row in 0..<6 { _ = cell(feed, row) }
        XCTAssertEqual(adViews.map(\.zoneId), ["43", "43", "b1"])
        XCTAssertEqual(adViews.map(\.adSize), [.mrec300x250, .mrec300x250, .banner320x50])
        XCTAssertEqual(adViews.map(\.gpidOverride), ["/1/app#1", "/1/app#2", "/1/app#3"])
        XCTAssertEqual(network.bootstraps.count, 3, "each ad row loads its ad view")
        XCTAssertTrue(adViews.allSatisfy { $0.firstAdViewedGuard === adViews[0].firstAdViewedGuard }, "one guard per feed")
        capture.none()
    }

    func testAFailedFetchIsPassedOnAndReportedOnlyByTheClient() throws {
        listingsAnswer = { .init(status: 503) }
        let (_, delegate) = loadedFeed(try feedConfig())
        XCTAssertEqual(delegate.calls, ["fail"])
        XCTAssertEqual(capture.events.map(\.action), ["listings.fetch.http"], "the feed does not report it again")
    }

    func testRefreshFetchesAgain() throws {
        try answerListings(listings(1))
        let (feed, delegate) = loadedFeed(try feedConfig())
        delegate.calls = []
        feed.refresh()
        spin { delegate.calls.contains("ready 1") }
        XCTAssertEqual(delegate.calls, ["load", "ready 1"])
    }

    // MARK: Localized dispersion

    func testLocalizedListingsAreMergedIn() throws {
        try answerListings(listings(3))
        let secondary = try LocalizedListingsFactory.response(
            state: "AL", listings: [ListingFactory.make(["id": "s1", "title": "Local pick"])])
        let data = try Factory.data(secondary)
        localizedAnswer = { .init(status: 200, headers: ["Content-Type": "application/json"], body: data) }
        let config = try feedConfig(["LOCALIZED_LISTINGS": try LocalizedListingsFactory.config(["frequency": 50])], col1: "LLL")
        let (feed, delegate) = loadedFeed(config)
        XCTAssertEqual(delegate.calls.first, "load")
        spin { feed.listings.count == 4 }
        // It goes in at every 2nd slot; no feed listing is replaced (spec section 4).
        XCTAssertEqual(card(in: cell(feed, 2))?.titleLabel.text, "Local pick")
        XCTAssertEqual(card(in: cell(feed, 1))?.titleLabel.text, "2025 Example Truck Standard")
        XCTAssertTrue(StubURLProtocol.requests.contains { $0.url?.lastPathComponent == "sports-img-data-sm-webp-al.json" })
        capture.none()
    }

    func testAFailedLocalizedFetchRendersThePrimaryFeed() throws {
        try answerListings(listings(2))
        localizedAnswer = { .init(status: 404) }
        let (_, delegate) = loadedFeed(try feedConfig(["LOCALIZED_LISTINGS": try LocalizedListingsFactory.config()]))
        XCTAssertEqual(delegate.calls, ["load", "ready 2"])
    }

    func testLocalizedListingsWithoutAFrequencyOrAStateAreSkipped() throws {
        try answerListings(listings(2))
        let noFrequency = try feedConfig(["LOCALIZED_LISTINGS": try LocalizedListingsFactory.config(["frequency": 0])])
        XCTAssertEqual(loadedFeed(noFrequency).1.calls, ["load", "ready 2"])
        let noState = try feedConfig(["LOCALIZED_LISTINGS": try LocalizedListingsFactory.config(["forceState": Factory.remove])])
        XCTAssertEqual(loadedFeed(noState).1.calls, ["load", "ready 2"])
        XCTAssertFalse(StubURLProtocol.requests.contains { $0.url?.host?.contains("sellwild-sports-cache") == true })
    }

    // MARK: Schedule problems

    func testTokensThatCannotBecomeRowsAreReportedOnceALaunch() throws {
        let feed = SellwildFeedView(config: try feedConfig())
        var config = try feedConfig(col1: "GDBXL")
        config.mobileZids = [""]
        config.mobileBannerZid = nil
        feed.update(config: config)
        feed.update(config: config)
        XCTAssertEqual(feed.tableView(feed.tableView, numberOfRowsInSection: 0), 1, "only the header")
        XCTAssertEqual(capture.events.map(\.action), ["feed.ad_zone.missing", "feed.ad_zone.missing", "feed.layout.invalid"])
        XCTAssertEqual(capture.calls, 3, "once a launch each")
        XCTAssertEqual(capture.events.last?.attributes["msg"], "COL1 holds the unknown token \"X\"; it is ignored")
    }

    func testThemeFollowsTheBackground() throws {
        var config = try feedConfig()
        config.bgColor = "#000000"
        let feed = SellwildFeedView(config: config)
        XCTAssertEqual(feed.backgroundColor, UIColor(red: 0, green: 0, blue: 0, alpha: 1))
        XCTAssertEqual(feed.refreshControl.tintColor, .white)
        config.bgColor = nil
        feed.update(config: config)
        XCTAssertEqual(feed.refreshControl.tintColor, UIColor(white: 0.4, alpha: 1))
    }

    // MARK: Sizing

    func testContentHeightIsReportedAndDrivesTheIntrinsicSize() throws {
        try answerListings(listings(2))
        let (feed, delegate) = loadedFeed(try feedConfig(col1: "LL"))
        let host = display(feed)
        spin { !delegate.heights.isEmpty }
        XCTAssertEqual(delegate.heights.last, feed.contentHeight)
        XCTAssertEqual(feed.intrinsicContentSize.height, UIView.noIntrinsicMetric, "scrolling feeds do not self-size")
        feed.scrollEnabled = false
        XCTAssertNil(feed.tableView.refreshControl)
        XCTAssertEqual(feed.intrinsicContentSize.height, feed.contentHeight)
        let reported = delegate.heights.count
        feed.tableView.contentSize = feed.tableView.contentSize
        XCTAssertEqual(delegate.heights.count, reported, "an unchanged height is not reported again")
        feed.tableView.contentSize = CGSize(width: 400, height: feed.contentHeight + 10)
        XCTAssertEqual(delegate.heights.count, reported + 1)
        XCTAssertEqual(feed.intrinsicContentSize.height, feed.contentHeight)
        feed.scrollEnabled = true
        XCTAssertTrue(feed.tableView.refreshControl === feed.refreshControl)
        withExtendedLifetime(host) {}
    }

    // MARK: Taps

    func testATappedListingOpensInSafariFromTheHost() throws {
        try answerListings(listings(1))
        let (feed, delegate) = loadedFeed(try feedConfig(col1: "L"))
        let host = Host()
        host.add(feed)
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(delegate.calls.last, "tap 1")
        XCTAssertEqual(presented.map(\.absoluteString), ["https://sellwild.com/listing/1" + readerQuery])
        delegate.consumeTaps = true
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(presented.count, 1, "a consumed tap is not opened")
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual(delegate.calls.filter { $0.hasPrefix("tap") }.count, 2, "the header is not a listing")
        capture.none()
    }

    func testARefusedListingLinkOpensTheProductPageAndIsReported() throws {
        try answerListings([try ListingFactory.make(["id": "1", "url": "tel:5551234"])])
        let (feed, _) = loadedFeed(try feedConfig(col1: "L"))
        let host = Host()
        host.add(feed)
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(capture.only(.listingsItemUrlInvalid, label: .listings)?.attributes["msg"],
                       "listing url refused: not an http(s) link")
        XCTAssertEqual(presented.map { $0.absoluteString.components(separatedBy: "?")[0] },
                       ["https://sellwild.com/product/1"], "spec section 5: the product page opens instead")
    }

    func testAPartnerPageThatIsNotHTTPIsReported() throws {
        var config = try feedConfig(col1: "")
        config.partnerUrl = "tel:5551234"
        let feed = SellwildFeedView(config: config)
        let host = Host()
        host.add(feed)
        cell(feed, 0).perform(NSSelectorFromString("titleTapped"))
        XCTAssertEqual(capture.only(.feedOpenUrlInvalid, label: .feed)?.attributes["msg"], "the URL is not http(s)")
        XCTAssertEqual(presented, [])
    }

    func testATapOutsideAViewControllerIsReported() throws {
        try answerListings(listings(1))
        let (feed, _) = loadedFeed(try feedConfig(col1: "L"))
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(capture.only(.feedOpenUrlInvalid, label: .feed)?.attributes["msg"], "no view controller to present the page from")
        XCTAssertEqual(presented, [])
    }

    func testTheHeaderOpensThePartnerPageAndSellwild() throws {
        var config = try feedConfig(col1: "")
        config.partnerUrl = "https://partner.example"
        config.title = "Deals"
        let feed = SellwildFeedView(config: config)
        let host = Host()
        host.add(feed)
        let header = cell(feed, 0)
        let title = header.contentView.subviews.compactMap { $0 as? UILabel }.first
        XCTAssertEqual(title?.text, "Deals")
        header.perform(NSSelectorFromString("titleTapped"))
        header.perform(NSSelectorFromString("poweredByTapped"))
        XCTAssertEqual(presented.map(\.absoluteString), ["https://partner.example", "https://sellwild.com"])

        config.partnerUrl = nil
        config.title = nil
        feed.update(config: config)
        let bare = cell(feed, 0)
        XCTAssertEqual(bare.contentView.subviews.compactMap { $0 as? UILabel }.first?.text, "Marketplace")
        bare.perform(NSSelectorFromString("titleTapped"))
        XCTAssertEqual(presented.count, 2, "no partner page, nothing to open")
        capture.none()
    }

    // MARK: Ad rows

    func testAnMRECNoFillSwapsToAListingCardAndBack() throws {
        try answerListings(listings(2))
        let (feed, delegate) = loadedFeed(try feedConfig(col1: "GL"))
        let host = display(feed)
        let adCell = try shown(feed, 1)
        let ad = try XCTUnwrap(adViews.first)
        let adDelegate = try XCTUnwrap(ad.delegate)
        adDelegate.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
        let fallback = try XCTUnwrap(card(in: adCell))
        XCTAssertFalse(fallback.isHidden)
        XCTAssertTrue(ad.isHidden)
        XCTAssertEqual(fallback.titleLabel.text, "2025 Example Truck Standard")
        XCTAssertEqual(delegate.calls.last, "house 43")

        fallback.onTap?()
        XCTAssertEqual(delegate.calls.last, "tap 2", "the backfill is a listing not shown elsewhere")
        XCTAssertEqual(presented.map(\.absoluteString), ["https://sellwild.com/listing/2" + readerQuery])

        feed.tableView.reloadData()
        feed.tableView.layoutIfNeeded()
        XCTAssertTrue(try shown(feed, 1) === adCell, "the row reuses its cell")
        XCTAssertEqual(adViews.count, 1, "the same zone keeps its ad view")
        XCTAssertFalse(fallback.isHidden, "the fallback stays, refreshed")

        adDelegate.sellwildAdViewDidLoad?(ad)
        XCTAssertTrue(fallback.isHidden)
        XCTAssertFalse(ad.isHidden)
        adDelegate.sellwildAdViewDidLoad?(ad)

        adDelegate.sellwildAdView?(ad, didReceiveImpressionForZoneId: "43")
        adDelegate.sellwildAdView?(ad, didRecordHouseImpressionForZoneId: "43")
        adDelegate.sellwildAdViewDidRecordClick?(ad)
        XCTAssertEqual(Array(delegate.calls.suffix(3)), ["impression 43", "house 43", "click 43"])
        withExtendedLifetime(host) {}
    }

    func testAnAdRowMovedToAnotherZoneGetsANewAdView() throws {
        try answerListings(listings(1))
        let (feed, _) = loadedFeed(try feedConfig(col1: "G"))
        let host = display(feed)
        XCTAssertEqual(adViews.map(\.zoneId), ["43"])
        var config = try feedConfig(col1: "G")
        config.mobileZids = ["44"]
        feed.update(config: config)
        feed.tableView.layoutIfNeeded()
        XCTAssertEqual(adViews.map(\.zoneId), ["43", "44"])
        XCTAssertNil(adViews.first?.superview, "the old ad view is removed")
        withExtendedLifetime(host) {}
    }

    func testANoFillWithAHouseImageOrNoListingKeepsTheSlot() throws {
        try answerListings(listings(1))
        let (feed, _) = loadedFeed(try feedConfig(["MOBILE_HOUSE_AD_IMAGE": "https://cache.sellwild.com/house/a.png"], col1: "GB"))
        let host = display(feed)
        let mrecCell = try shown(feed, 1)
        let bannerCell = try shown(feed, 2)
        XCTAssertEqual(adViews.count, 2)
        for ad in adViews {
            ad.delegate?.sellwildAdView?(ad, didFailWithError: SellwildAdError.nativeNoFill)
            XCTAssertFalse(ad.isHidden)
        }
        XCTAssertEqual(card(in: mrecCell)?.isHidden, true, "the house image shows in the slot")
        XCTAssertEqual(card(in: bannerCell)?.isHidden, true, "a banner row never swaps to a card")
        try XCTUnwrap(card(in: bannerCell)).onTap?()
        XCTAssertEqual(presented, [], "a card with no listing opens nothing")
        withExtendedLifetime(host) {}
    }

    func testACellOfTheWrongTypeIsReportedAndLeftBlank() throws {
        try answerListings(listings(1))
        let (feed, _) = loadedFeed(try feedConfig(col1: "LGB"))
        for (row, id) in [(0, "SellwildFeedHeaderCell"), (1, "SellwildFeedListingCardCell"),
                          (2, "SellwildFeedAdRowCell"), (3, "SellwildFeedAdRowCell")] {
            newLaunch()
            feed.tableView.register(UITableViewCell.self, forCellReuseIdentifier: id)
            let blank = cell(feed, row)
            XCTAssertTrue(type(of: blank) == UITableViewCell.self, "row \(row)")
            XCTAssertEqual(capture.only(.feedCellInvalid, label: .feed)?.attributes["severity"], "fatal")
        }
    }

    // MARK: Defaults and lifetime

    func testTheDelegateDefaultsDoNothing() throws {
        try answerListings(listings(1))
        let feed = SellwildFeedView(config: try feedConfig(col1: "LGB"))
        let delegate = DefaultFeedDelegate()
        feed.delegate = delegate
        feed.load()
        spin { feed.tableView(feed.tableView, numberOfRowsInSection: 0) == 4 }
        let host = display(feed)
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(presented.count, 1, "the default does not consume the tap")
        XCTAssertFalse(adViews.isEmpty, "the ad rows on screen made their ad views")
        withExtendedLifetime(host) {}
        for ad in adViews {
            ad.delegate?.sellwildAdView?(ad, didReceiveImpressionForZoneId: "z")
            ad.delegate?.sellwildAdView?(ad, didRecordHouseImpressionForZoneId: "z")
            ad.delegate?.sellwildAdViewDidRecordClick?(ad)
        }
        delegate.sellwildFeed(feed, didFailWithError: "x")
        delegate.sellwildFeed(feed, didChangeContentHeight: 1)
        listingsAnswer = { .init(status: 503) }
        feed.refresh()
        spin(timeout: 1) { false }
    }

    func testTheLiveEnvironmentMakesItsOwnClientPerFeedAndRealAdViews() throws {
        let live = SellwildFeedView.Environment.live
        XCTAssertFalse(live.makeAPIClient() === live.makeAPIClient())
        XCTAssertTrue(live.imageSession === URLSession.shared)
        let ad = live.makeAdView(try feedConfig(), .mrec300x250, "43")
        XCTAssertEqual(ad.zoneId, "43")
        XCTAssertEqual(ad.adSize, .mrec300x250)
    }

    func testUnreadableColorsFallBackToTheDefaults() throws {
        var config = try feedConfig(col1: "L")
        config.titleColor = "nope"
        config.linkColor = "nope"
        config.title = "Deals"
        let feed = SellwildFeedView(config: config)
        let header = cell(feed, 0)
        let labels = header.contentView.subviews.compactMap { $0 as? UILabel }
        XCTAssertEqual(labels.first?.textColor, .white)
        XCTAssertEqual(labels.last?.textColor, UIColor(white: 0.7, alpha: 1))
        let card = SellwildListingCardView()
        card.configure(config: config, listing: try ListingFactory.decoded(ListingFactory.make()))
        XCTAssertEqual(card.priceLabel.textColor, UIColor(red: 0.15, green: 0.39, blue: 0.92, alpha: 1))
    }

    func testTheLoadTraceNamesAMissingLayout() throws {
        try answerListings(listings(1))
        var config = try feedConfig(col1: nil)
        config.mobileZids = ["43"]
        let lines = debugLines { _ = loadedFeed(config) }
        XCTAssertTrue(lines.contains { $0.contains("col1=(nil)") }, "\(lines)")
    }

    func testAFeedThatIsGoneStopsObserving() throws {
        weak var gone: SellwildFeedView?
        try autoreleasepool {
            let feed = SellwildFeedView(config: try feedConfig())
            gone = feed
        }
        XCTAssertNil(gone)
    }
}

extension SellwildFeedViewTests {

    func testATappedListingOpensWithoutTheReaderIdWhenTrackingWasRefused() throws {
        let live = SellwildLinkID.trackingStatus
        addTeardownBlock { SellwildLinkID.trackingStatus = live }
        SellwildLinkID.trackingStatus = { .denied }
        try answerListings(listings(1))
        let (feed, _) = loadedFeed(try feedConfig(col1: "L"))
        let host = Host()
        host.add(feed)
        feed.tableView(feed.tableView, didSelectRowAt: IndexPath(row: 1, section: 0))
        XCTAssertEqual(presented.map(\.absoluteString), ["https://sellwild.com/listing/1"])
        capture.none()
    }
}
