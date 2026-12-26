// SellwildFailedAuctions.swift
//
// When a .prebidOnly slot stops refreshing after failed auctions in a row
// (SellwildConfig.maxFailedAuctions, CDN key MAX_FAILED_AUCTIONS).

import Foundation

enum SellwildFailedAuctions {

    /// Whether a failure was the auction itself (no bids, offline, bid request
    /// timeout or error), not a won creative that failed to render. Prebid's
    /// render failures all name the creative ("Creative factory Timeout", ...).
    /// Render failures don't count: on slow phones they are common and the next
    /// auction often renders.
    static func isFailedAuction(_ message: String?) -> Bool {
        guard let message else { return true }
        return message.range(of: "creative", options: .caseInsensitive) == nil
    }

    /// True once `failures` in a row reach `max`. A max of 0 or less never caps.
    static func reachedCap(_ failures: Int, max: Int) -> Bool {
        max > 0 && failures >= max
    }

    /// The failed auctions in a row of one slot.
    struct Streak {
        private(set) var count = 0

        /// Counts a failure with `message` when the auction itself failed;
        /// whether refreshing should stop now.
        mutating func reachesCap(with message: String, max: Int) -> Bool {
            guard isFailedAuction(message) else { return false }
            count += 1
            return reachedCap(count, max: max)
        }
    }
}
