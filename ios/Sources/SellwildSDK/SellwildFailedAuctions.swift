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

    /// Whether a slot coming back on screen asks for an ad again: only one the
    /// cap stopped, and only while its refresh cap still has room. A slot that
    /// is still refreshing needs nothing, and a spent one keeps its last ad.
    static func restartsOnReattach(stoppedByFailures: Bool, hasRefreshBudget: Bool) -> Bool {
        stoppedByFailures && hasRefreshBudget
    }

    /// The failed auctions in a row of one slot.
    struct Streak {
        private(set) var count = 0
        /// The cap stopped the slot's refresh, until a new streak starts (a
        /// render, a fresh load, a reattach or another feed row).
        private(set) var stopped = false

        /// Counts a failure with `message` when the auction itself failed;
        /// whether refreshing should stop now.
        mutating func reachesCap(with message: String, max: Int) -> Bool {
            guard isFailedAuction(message) else { return false }
            count += 1
            stopped = reachedCap(count, max: max)
            return stopped
        }
    }
}
