import XCTest
@testable import SellwildSDK

final class SellwildPrebidGzipTests: XCTestCase {

    private let sellwild = "https://prebid.sellwild.com/openrtb2/auction"

    func testOnForSellwildPrebidServerByDefault() {
        XCTAssertTrue(SellwildPrebidGzip.isEnabled(endpoint: sellwild, remoteValues: nil))
        XCTAssertTrue(SellwildPrebidGzip.isEnabled(endpoint: sellwild, remoteValues: [:]))
    }

    func testOffForOtherEndpoints() {
        XCTAssertFalse(SellwildPrebidGzip.isEnabled(endpoint: "https://pbs.example.com/openrtb2/auction",
                                                    remoteValues: nil))
        XCTAssertFalse(SellwildPrebidGzip.isEnabled(endpoint: nil, remoteValues: nil))
        XCTAssertFalse(SellwildPrebidGzip.isEnabled(endpoint: "not a url", remoteValues: nil))
    }

    func testRemoteKillSwitch() {
        for off: Any in [false, NSNumber(value: false), "false", "0", "off", "NO"] {
            XCTAssertFalse(SellwildPrebidGzip.isEnabled(endpoint: sellwild, remoteValues: ["MOBILE_PBS_GZIP": off]),
                           "\(off)")
        }
        for on: Any in [true, NSNumber(value: true), "true", "1", NSNumber(value: 2), ["x": 1]] {
            XCTAssertTrue(SellwildPrebidGzip.isEnabled(endpoint: sellwild, remoteValues: ["MOBILE_PBS_GZIP": on]),
                          "\(on)")
        }
    }
}
