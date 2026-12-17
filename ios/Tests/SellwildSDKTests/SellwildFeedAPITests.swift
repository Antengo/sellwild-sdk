import XCTest
@testable import SellwildSDK

/// The public API the feed parity changed: the reader id, the listing's
/// place and `tapURL`.
final class SellwildFeedAPITests: XCTestCase {

    // MARK: Reader id

    func testReaderIdIsLowerCaseAndKept() {
        let defaults = UserDefaults(suiteName: "sellwild.tests.\(UUID().uuidString)")!
        let made = SellwildSession.readerId(defaults: defaults)
        XCTAssertEqual(made, made.lowercased())
        XCTAssertNotNil(UUID(uuidString: made))
        XCTAssertEqual(SellwildSession.readerId(defaults: defaults), made)
    }

    func testUpperCaseReaderIdIsLowerCasedAndWrittenBack() {
        let defaults = UserDefaults(suiteName: "sellwild.tests.\(UUID().uuidString)")!
        defaults.set("2F1C6A0E-8F4B-4C3E-9D2A-1B7E5C9A3F10", forKey: "_sw_uid")
        XCTAssertEqual(SellwildSession.readerId(defaults: defaults), "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10")
        XCTAssertEqual(defaults.string(forKey: "_sw_uid"), "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10")
        XCTAssertEqual(SellwildSession.shared.uid, SellwildSession.shared.uid.lowercased())
    }

    // MARK: Listing tap URL (public API)

    func testTapURLUsesTheParityLinks() throws {
        let uid = SellwildSession.shared.uid
        XCTAssertEqual(try makeListing("5").tapURL(partnerCode: "ExamplePub"),
                       "https://sellwild.com/product/5?p=examplepub&utm_source=examplepub&sw=0lfjdj&sw_wuid=\(uid)")
        XCTAssertTrue(try makeListing("6").tapURL(partnerCode: nil)!.contains("p=sellwild&"))
        let own = try makeListing("7", ["url": "https://shop.example/a"])
        XCTAssertEqual(own.tapURL(partnerCode: "examplepub", bhTag: "bh-1"),
                       "https://shop.example/a?tag=bh-1")
        XCTAssertNil(try makeListing("").tapURL(partnerCode: "examplepub"))
    }

    func testListingDecodesLocationText() throws {
        XCTAssertEqual(try makeListing("1", ["locationText": "Dublin, OH"]).locationText, "Dublin, OH")
        XCTAssertNil(try makeListing("1", ["locationText": 3]).locationText)
    }
}
