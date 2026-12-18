import XCTest
@testable import SellwildSDK

final class SellwildCreativeTimeoutTests: XCTestCase {

    private func resolve(_ values: [String: Any]?) -> Int? {
        SellwildCreativeTimeout.resolveMs(remoteValues: values)
    }

    func testUnsetLeavesPrebidDefault() {
        XCTAssertNil(resolve(nil))
        XCTAssertNil(resolve([:]))
        for bad: Any in ["", "soon", 0, -5, NSNull(), true] {
            XCTAssertNil(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": bad]), "\(bad)")
        }
    }

    func testReadsNumbersAndNumericStrings() {
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": 12000]), 12000)
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": "12000"]), 12000)
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": 12500.7]), 12500)
    }

    func testIOSKeyWinsOverSharedKey() {
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": 8000, "MOBILE_CREATIVE_TIMEOUT_MS_IOS": 15000]), 15000)
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": 8000, "MOBILE_CREATIVE_TIMEOUT_MS_IOS": ""]), 8000)
        XCTAssertNil(resolve(["MOBILE_CREATIVE_TIMEOUT_MS_ANDROID": 15000]))
    }

    func testClampsToRange() {
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": 10]), SellwildCreativeTimeout.minMs)
        XCTAssertEqual(resolve(["MOBILE_CREATIVE_TIMEOUT_MS": 600000]), SellwildCreativeTimeout.maxMs)
    }
}
