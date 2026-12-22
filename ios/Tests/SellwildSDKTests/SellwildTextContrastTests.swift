import XCTest
@testable import SellwildSDK

/// Keeps the feed header readable on the feed's background.
final class SellwildTextContrastTests: XCTestCase {
    private func gray(_ v: CGFloat, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: v, green: v, blue: v, alpha: alpha)
    }

    func testContrastMatchesWCAGReferenceValues() {
        XCTAssertEqual(SellwildTextContrast.contrast(gray(0), gray(1)), 21, accuracy: 0.01)
        XCTAssertEqual(SellwildTextContrast.contrast(gray(1), gray(1)), 1, accuracy: 0.01)
    }

    func testBlackTitleOnDarkBackgroundBecomesLight() {
        XCTAssertEqual(SellwildTextContrast.readable(gray(0), on: gray(0.1)), SellwildTextContrast.lightText)
    }

    func testWhiteTitleOnLightBackgroundBecomesDark() {
        XCTAssertEqual(SellwildTextContrast.readable(gray(1), on: gray(0.96)), SellwildTextContrast.darkText)
    }

    func testReadableConfiguredColorIsKept() {
        XCTAssertEqual(SellwildTextContrast.readable(gray(0), on: gray(0.96)), gray(0))
    }

    func testSeeThroughBackgroundKeepsConfiguredColor() {
        XCTAssertEqual(SellwildTextContrast.readable(gray(0), on: gray(0, alpha: 0.2)), gray(0))
    }
}
