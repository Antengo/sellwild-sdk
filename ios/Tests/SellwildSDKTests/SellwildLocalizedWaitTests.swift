import XCTest
@testable import SellwildSDK

final class SellwildLocalizedWaitTests: XCTestCase {
    private struct Failure: Error {}

    /// What the feed is given, each time it is told, over `watch` seconds.
    private func answers(limit: TimeInterval, watch: TimeInterval = 0.5,
                         fetch: (@escaping (Result<Int, Error>) -> Void) -> Void) -> [Int?] {
        var got: [Int?] = []
        SellwildLocalizedListings.firstAnswer(within: limit, fetch: fetch) {
            XCTAssertTrue(Thread.isMainThread)
            got.append($0)
        }
        let done = expectation(description: "watched")
        DispatchQueue.main.asyncAfter(deadline: .now() + watch) { done.fulfill() }
        wait(for: [done], timeout: 5)
        return got
    }

    func testAFileInTimeIsUsedOnce() {
        XCTAssertEqual(answers(limit: 0.2) { done in DispatchQueue.global().async { done(.success(7)) } }, [7])
    }

    func testAFailureDoesNotWaitForTheLimit() {
        XCTAssertEqual(answers(limit: 60) { $0(.failure(Failure())) }, [nil])
    }

    func testAStuckFileDoesNotHoldTheFeed() {
        XCTAssertEqual(answers(limit: 0.1) { _ in }, [nil])
    }

    func testALateFileIsDropped() {
        XCTAssertEqual(answers(limit: 0.1) { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { done(.success(7)) }
        }, [nil])
    }
}
