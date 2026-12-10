import XCTest
@testable import SellwildSDK

/// `SellwildAdSizes.renderedSize`: a bid with no `w`/`h` reports 0×0 from the
/// prebidOnly render callback; the host must get the primary size instead.
final class SellwildAdSizesTests: XCTestCase {

    private let mrec = CGSize(width: 300, height: 250)

    func testKeepsReportedSize() {
        XCTAssertEqual(SellwildAdSizes.renderedSize(reported: CGSize(width: 320, height: 50), primary: mrec),
                       CGSize(width: 320, height: 50))
    }

    func testZeroSizeFallsBackToPrimary() {
        XCTAssertEqual(SellwildAdSizes.renderedSize(reported: .zero, primary: mrec), mrec)
    }

    func testHalfZeroSizeFallsBackToPrimary() {
        XCTAssertEqual(SellwildAdSizes.renderedSize(reported: CGSize(width: 300, height: 0), primary: mrec), mrec)
        XCTAssertEqual(SellwildAdSizes.renderedSize(reported: CGSize(width: 0, height: 250), primary: mrec), mrec)
    }

    // MARK: feedSlotSize — feed ad rows follow the rendered creative.

    func testFeedSlotGrowsToBiggerCreative() {
        XCTAssertEqual(SellwildAdSizes.feedSlotSize(rendered: CGSize(width: 300, height: 600), current: mrec),
                       CGSize(width: 300, height: 600))
        XCTAssertEqual(SellwildAdSizes.feedSlotSize(rendered: CGSize(width: 336, height: 280), current: mrec),
                       CGSize(width: 336, height: 280))
    }

    func testFeedSlotShrinksToSmallerCreative() {
        XCTAssertEqual(SellwildAdSizes.feedSlotSize(rendered: CGSize(width: 320, height: 50), current: mrec),
                       CGSize(width: 320, height: 50))
    }

    func testFeedSlotKeepsCurrentSizeOnEmptyReport() {
        let current = CGSize(width: 300, height: 600)
        XCTAssertEqual(SellwildAdSizes.feedSlotSize(rendered: .zero, current: current), current)
        XCTAssertEqual(SellwildAdSizes.feedSlotSize(rendered: CGSize(width: 300, height: 0), current: current), current)
        XCTAssertEqual(SellwildAdSizes.feedSlotSize(rendered: CGSize(width: -1, height: 250), current: current), current)
    }

    // MARK: resolve — tablet size keys

    private let tall = CGSize(width: 300, height: 600)
    private let banner = CGSize(width: 320, height: 50)
    private let remote: [String: Any] = [
        "BANNER_SIZES": ["320x50"],
        "BANNER_SIZES_BY_ZONE": ["acme-mobile-ios": ["728x90"]],
        "BANNER_SIZES_TABLET": ["300x600", "320x50"],
    ]

    func testPhoneIgnoresTabletKeys() {
        XCTAssertEqual(SellwildAdSizes.resolve(remoteValues: remote, zoneId: "1", primary: mrec, isTablet: false),
                       [mrec, banner])
    }

    func testTabletUsesTabletKeys() {
        XCTAssertEqual(SellwildAdSizes.resolve(remoteValues: remote, zoneId: "1", primary: mrec, isTablet: true),
                       [mrec, tall, banner])
    }

    func testTabletKeyWinsOverPerZone() {
        XCTAssertEqual(SellwildAdSizes.resolve(remoteValues: remote, zoneId: "acme-mobile-ios", primary: mrec, isTablet: true),
                       [mrec, tall, banner])
        XCTAssertEqual(SellwildAdSizes.resolve(remoteValues: remote, zoneId: "acme-mobile-ios", primary: mrec, isTablet: false),
                       [mrec, CGSize(width: 728, height: 90)])
    }

    func testTabletFallsBackToPhoneKeys() {
        let phoneOnly: [String: Any] = ["BANNER_SIZES_BY_ZONE": ["1": ["320x50"]], "BANNER_SIZES_TABLET": NSNull()]
        XCTAssertEqual(SellwildAdSizes.resolve(remoteValues: phoneOnly, zoneId: "1", primary: mrec, isTablet: true),
                       [mrec, banner])
    }
}
