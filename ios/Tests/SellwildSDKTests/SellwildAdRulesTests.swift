import XCTest
@testable import SellwildSDK

final class SellwildAdRulesTests: XCTestCase {

    private let keys = [
        SellwildAdRules.keyRetryNoFillOnReattach,
        SellwildAdRules.keyRenderRetry,
        SellwildAdRules.keyLazyFirstLoad,
        SellwildAdRules.keyBannerPos,
        SellwildAdRules.keyFeedAdsBeforeListings
    ]

    func testEverySwitchIsOffUnlessSet() {
        for key in keys {
            XCTAssertFalse(SellwildAdRules.flag(nil, key), key)
            XCTAssertFalse(SellwildAdRules.flag([:], key), key)
            XCTAssertFalse(SellwildAdRules.flag([key: NSNull()], key), key)
            XCTAssertFalse(SellwildAdRules.flag([key: false], key), key)
            XCTAssertFalse(SellwildAdRules.flag([key: 0], key), key)
            XCTAssertFalse(SellwildAdRules.flag([key: "false"], key), key)
            XCTAssertFalse(SellwildAdRules.flag([key: "example"], key), key)
            XCTAssertFalse(SellwildAdRules.flag([key: [true]], key), key)
        }
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec(nil), 0)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([:]), 0)
    }

    func testASwitchReadsTrueOneAndText() {
        let on: [Any] = [true, 1, "true", "TRUE", "1", "yes", "on", " true "]
        for key in keys {
            for value in on {
                XCTAssertTrue(SellwildAdRules.flag([key: value], key), "\(key)=\(value)")
            }
        }
    }

    func testSwitchesParseFromJSON() throws {
        let key = SellwildAdRules.keyRenderRetry
        let json = Data("{\"\(key)\":true,\"MOBILE_REFRESH_BUDGET_RESET_MINUTES\":\"30\"}".utf8)
        let values = try XCTUnwrap(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertTrue(SellwildAdRules.flag(values, key))
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec(values), 1800)
    }

    func testAdViewSwitchesReadInOnePass() {
        XCTAssertEqual(SellwildAdRules.switches(nil), SellwildAdRules.Switches())
        XCTAssertEqual(SellwildAdRules.switches([:]), SellwildAdRules.Switches())
        XCTAssertEqual(
            SellwildAdRules.switches([
                "MOBILE_REFRESH_BUDGET_RESET_MINUTES": "30",
                "MOBILE_RETRY_NOFILL_ON_REATTACH": "true",
                "MOBILE_RENDER_RETRY": 1,
                "MOBILE_LAZY_FIRST_LOAD": true
            ]),
            SellwildAdRules.Switches(
                refreshBudgetResetSec: 1800, retryNoFillOnReattach: true, renderRetry: true, lazyFirstLoad: true
            )
        )
        XCTAssertEqual(
            SellwildAdRules.switches(["MOBILE_RENDER_RETRY": true, "MOBILE_LAZY_FIRST_LOAD": "off"]),
            SellwildAdRules.Switches(renderRetry: true)
        )
    }

    func testResetMinutesReadAsNumberOrText() {
        let key = SellwildAdRules.keyRefreshBudgetResetMinutes
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: 30]), 1800)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: "30"]), 1800)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: 0.5]), 30)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: 0]), 0)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: -5]), 0)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: "example"]), 0)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: true]), 0)
        XCTAssertEqual(SellwildAdRules.refreshBudgetResetSec([key: 1e12]), 0)
    }

    func testRefreshCapStartsAgainOnlyAfterAnOldRender() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(SellwildAdRules.budgetResets(resetSec: 0, lastRenderAt: now.addingTimeInterval(-9999), now: now))
        XCTAssertFalse(SellwildAdRules.budgetResets(resetSec: 60, lastRenderAt: nil, now: now))
        XCTAssertFalse(SellwildAdRules.budgetResets(resetSec: 60, lastRenderAt: now.addingTimeInterval(-59), now: now))
        XCTAssertTrue(SellwildAdRules.budgetResets(resetSec: 60, lastRenderAt: now.addingTimeInterval(-60), now: now))
    }

    func testUnfilledSlotAsksAgainOnReattachOnlyWithRefreshOff() {
        XCTAssertTrue(SellwildAdRules.retriesNoFillOnReattach(enabled: true, refreshMax: 0, slotFailed: true))
        XCTAssertFalse(SellwildAdRules.retriesNoFillOnReattach(enabled: false, refreshMax: 0, slotFailed: true))
        XCTAssertFalse(SellwildAdRules.retriesNoFillOnReattach(enabled: true, refreshMax: 3, slotFailed: true))
        XCTAssertFalse(SellwildAdRules.retriesNoFillOnReattach(enabled: true, refreshMax: 0, slotFailed: false))
    }

    private func renderRetry(
        enabled: Bool = true, auctionFailed: Bool = false, wasRetry: Bool = false,
        attached: Bool = true, paused: Bool = false, inBackground: Bool = false,
        refreshMax: Int = 3, hasRefreshBudget: Bool = true
    ) -> Bool {
        SellwildAdRules.retriesAfterRenderFailure(
            enabled: enabled,
            failure: .init(auctionFailed: auctionFailed, wasRetry: wasRetry, attached: attached, paused: paused,
                           inBackground: inBackground),
            refreshMax: refreshMax, hasRefreshBudget: hasRefreshBudget
        )
    }

    func testRenderFailureGetsOneNewRequest() {
        XCTAssertTrue(renderRetry())
        XCTAssertFalse(renderRetry(enabled: false))
        XCTAssertFalse(renderRetry(auctionFailed: true))
        XCTAssertFalse(renderRetry(wasRetry: true))
        XCTAssertFalse(renderRetry(attached: false))
        XCTAssertFalse(renderRetry(paused: true))
        XCTAssertFalse(renderRetry(inBackground: true))
        XCTAssertFalse(renderRetry(hasRefreshBudget: false))
        // Refresh off: there is no cap to run out of.
        XCTAssertTrue(renderRetry(refreshMax: 0, hasRefreshBudget: false))
    }

    func testOnlyTheAdUnderTheHeaderIsAboveTheFold() {
        XCTAssertNil(SellwildAdRules.bannerPosition(enabled: false, rowIndex: 1))
        XCTAssertNil(SellwildAdRules.bannerPosition(enabled: true, rowIndex: nil))
        XCTAssertNil(SellwildAdRules.bannerPosition(enabled: true, rowIndex: -1))
        XCTAssertEqual(SellwildAdRules.bannerPosition(enabled: true, rowIndex: 1), 1)
        XCTAssertEqual(SellwildAdRules.bannerPosition(enabled: true, rowIndex: 2), 3)
        XCTAssertEqual(SellwildAdRules.bannerPosition(enabled: true, rowIndex: 40), 3)
    }

    func testNearTheViewportMeansWithinOneScreen() {
        let screen = 800.0
        XCTAssertTrue(SellwildAdRules.isNearViewport(top: 100, bottom: 350, screenHeight: screen))
        XCTAssertTrue(SellwildAdRules.isNearViewport(top: 1500, bottom: 1750, screenHeight: screen))
        XCTAssertFalse(SellwildAdRules.isNearViewport(top: 1700, bottom: 1950, screenHeight: screen))
        XCTAssertTrue(SellwildAdRules.isNearViewport(top: -1000, bottom: -750, screenHeight: screen))
        XCTAssertFalse(SellwildAdRules.isNearViewport(top: -1100, bottom: -850, screenHeight: screen))
        XCTAssertFalse(SellwildAdRules.isNearViewport(top: 0, bottom: 250, screenHeight: 0))
    }
}
