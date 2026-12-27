import XCTest
@testable import SellwildSDK

final class SellwildFailedAuctionsTests: XCTestCase {

    func testAuctionFailuresCount() {
        for m in ["No bids: There are no bids or bids don't have required targeting keywords",
                  "Failed to load bids: No internet connection detected",
                  "Failed to load bids: timeout",
                  "SDK internal error: Invalid bid response: Initialization failed: No internet connection detected"] {
            XCTAssertTrue(SellwildFailedAuctions.isFailedAuction(m), m)
        }
        XCTAssertTrue(SellwildFailedAuctions.isFailedAuction(nil))
    }

    func testRenderFailuresDoNotCount() {
        XCTAssertFalse(SellwildFailedAuctions.isFailedAuction("SDK internal error: Creative factory Timeout"))
        XCTAssertFalse(SellwildFailedAuctions.isFailedAuction("SDK internal error: Creative Timeout"))
    }

    func testCap() {
        XCTAssertFalse(SellwildFailedAuctions.reachedCap(2, max: 3))
        XCTAssertTrue(SellwildFailedAuctions.reachedCap(3, max: 3))
        XCTAssertTrue(SellwildFailedAuctions.reachedCap(4, max: 3))
        XCTAssertFalse(SellwildFailedAuctions.reachedCap(100, max: 0))
        XCTAssertFalse(SellwildFailedAuctions.reachedCap(100, max: -1))
    }

    func testOnlyAStoppedSlotWithBudgetRestartsOnReattach() {
        XCTAssertTrue(SellwildFailedAuctions.restartsOnReattach(stoppedByFailures: true, hasRefreshBudget: true))
        // Still refreshing: a reattach must not add an auction.
        XCTAssertFalse(SellwildFailedAuctions.restartsOnReattach(stoppedByFailures: false, hasRefreshBudget: true))
        // Refresh cap spent: the last ad stays.
        XCTAssertFalse(SellwildFailedAuctions.restartsOnReattach(stoppedByFailures: true, hasRefreshBudget: false))
        XCTAssertFalse(SellwildFailedAuctions.restartsOnReattach(stoppedByFailures: false, hasRefreshBudget: false))
    }
}
