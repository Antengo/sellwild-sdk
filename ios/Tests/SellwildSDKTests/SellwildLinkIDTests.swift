import AppTrackingTransparency
import XCTest
@testable import SellwildSDK

/// The install ID stays off sellwild.com links for a person who refused
/// tracking (spec/FEED-PARITY.md section 5, rule 6).
final class SellwildLinkIDTests: XCTestCase {

    private let suite = "SellwildLinkIDTests"
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        SellwildLinkID.trackingStatus = { ATTrackingManager.trackingAuthorizationStatus }
        super.tearDown()
    }

    /// Apple's answers for each word of the table. There is no unknown one:
    /// iOS always answers.
    private let answers: [String: [ATTrackingManager.AuthorizationStatus]] = [
        "ok": [.authorized, .notDetermined], "refused": [.denied, .restricted]
    ]

    func testEachCaseOfTheSharedTable() throws {
        let file = FeedVectors.url.deletingLastPathComponent().appendingPathComponent("link-id.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        var checked = 0
        for row in try XCTUnwrap(json?["cases"] as? [[String: Any]]) {
            let answer = try XCTUnwrap(row["adTracking"] as? String)
            defaults.removePersistentDomain(forName: suite)
            for (key, name) in [("gdprApplies", "IABTCF_gdprApplies"), ("purposeConsents", "IABTCF_PurposeConsents")]
            where !(row[key] is NSNull) {
                defaults.set(row[key], forKey: name)
            }
            for status in answers[answer] ?? [] {
                XCTAssertEqual(SellwildLinkID.isAllowed(tracking: status, defaults: defaults),
                               row["linked"] as? Bool, "\(row)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 15)
    }

    func testLinksFollowApplesAnswer() throws {
        let listing = try makeListing("5")
        SellwildLinkID.trackingStatus = { .authorized }
        let uid = SellwildSession.shared.uid
        XCTAssertEqual(SellwildSession.shared.linkUid, uid)
        XCTAssertTrue(try XCTUnwrap(listing.tapURL(partnerCode: "p")).hasSuffix("&sw_wuid=\(uid)"))
        XCTAssertTrue(try XCTUnwrap(listing.tapURL(partnerCode: "p", linkRules: .none)).hasSuffix("&sw_wuid=\(uid)"))

        SellwildLinkID.trackingStatus = { .denied }
        XCTAssertNil(SellwildSession.shared.linkUid)
        for link in [listing.tapURL(partnerCode: "p"), listing.tapURL(partnerCode: "p", linkRules: .none)] {
            XCTAssertFalse(try XCTUnwrap(link).contains("sw_wuid"))
        }
        XCTAssertEqual(SellwildSession.shared.uid, uid, "events and slices keep the id")
    }
}
