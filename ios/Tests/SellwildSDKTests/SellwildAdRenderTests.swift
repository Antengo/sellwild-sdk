import XCTest
@testable import SellwildSDK

/// A Prebid render sends the winning bidder and its CPM, as the web widget
/// does, so the dash's render check can set app renders against what each SSP
/// billed. Before, the app sent the zone alone (380,016,196 WeatherBug renders
/// with no bidder and no price, 2026-11-23..12-06).
final class SellwildAdRenderTests: XCTestCase {

    private func json(_ event: SellwildEvent) throws -> [String: Any] {
        let data = try JSONEncoder().encode(event)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAPrebidRenderSendsTheBidderAndItsCpm() throws {
        let event = SellwildAdRender.event(zoneId: "weatherbug-43", bidder: "pubmatic", cpm: 2.35)
        XCTAssertEqual(event.event, "adRenderSucceeded")
        XCTAssertEqual(event.action, "pubmatic")
        XCTAssertEqual(event.label, "weatherbug-43")
        XCTAssertEqual(event.amount, 2.35)

        let sent = try json(event)
        XCTAssertEqual(sent["action"] as? String, "pubmatic")
        XCTAssertEqual(sent["amount"] as? Double, 2.35)
    }

    func testAZeroCpmIsStillSent() {
        XCTAssertEqual(SellwildAdRender.event(zoneId: "z", bidder: "rubicon", cpm: 0).amount, 0)
    }

    func testARenderWithNoBidderSendsTheZoneAloneAndNoKeysForTheRest() throws {
        for bidder in [nil, "", "   "] as [String?] {
            let event = SellwildAdRender.event(zoneId: "z", bidder: bidder, cpm: 1.5)
            XCTAssertNil(event.action)
            XCTAssertNil(event.amount, "a price with no bidder matches no SSP's bill")
            let sent = try json(event)
            XCTAssertNil(sent["action"])
            XCTAssertNil(sent["amount"])
            XCTAssertEqual(sent["label"] as? String, "z")
        }
    }

    func testABadCpmIsLeftOutButTheBidderKept() {
        for cpm in [nil, -1, .nan, .infinity] as [Double?] {
            let event = SellwildAdRender.event(zoneId: "z", bidder: " openx ", cpm: cpm)
            XCTAssertEqual(event.action, "openx")
            XCTAssertNil(event.amount)
        }
    }

    func testNoZoneSendsAnEmptyLabelAsBefore() {
        XCTAssertEqual(SellwildAdRender.event(zoneId: nil, bidder: nil, cpm: nil).label, "")
    }

    func testOtherEventsStillOmitAmount() throws {
        XCTAssertNil(try json(SellwildEvent(event: "click", label: "z"))["amount"])
    }
}
