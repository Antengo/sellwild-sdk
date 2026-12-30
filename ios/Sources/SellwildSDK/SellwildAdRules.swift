// SellwildAdRules.swift
//
// Remote-config switches for ad loading, and the rules they turn on. Every
// switch is off unless the config sets it, and off means the SDK behaves as it
// did before the switch existed. Pure (no UIKit), so the parsing and the rules
// are unit-tested. Android has the same keys and rules in SellwildAdRules.kt.

import Foundation

enum SellwildAdRules {

    /// Minutes since the last render after which the refresh cap starts again. 0 = never.
    static let keyRefreshBudgetResetMinutes = "MOBILE_REFRESH_BUDGET_RESET_MINUTES"
    /// With refresh off, ask once more each time an unfilled slot comes back on screen.
    static let keyRetryNoFillOnReattach = "MOBILE_RETRY_NOFILL_ON_REATTACH"
    /// Ask once more, about a second later, when a won creative fails to render.
    static let keyRenderRetry = "MOBILE_RENDER_RETRY"
    /// Hold the first request until the slot is within about one screen of view.
    static let keyLazyFirstLoad = "MOBILE_LAZY_FIRST_LOAD"
    /// Send `banner.pos` for feed ads: 1 for the ad at the top, 3 for the rest.
    static let keyBannerPos = "MOBILE_BANNER_POS"
    /// Build the feed's ad rows before the listings arrive.
    static let keyFeedAdsBeforeListings = "MOBILE_FEED_ADS_BEFORE_LISTINGS"

    /// Wait before the one new request after a render failure.
    static let renderRetryDelaySec: TimeInterval = 1.0

    /// OpenRTB `banner.pos` values.
    static let posAboveTheFold = 1
    static let posBelowTheFold = 3

    /// A switch written as true/false, 1/0, or the text "true", "1", "yes", "on".
    static func truthy(_ value: Any?, default fallback: Bool = false) -> Bool {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String:
            return ["1", "true", "yes", "on"].contains(s.trimmingCharacters(in: .whitespaces).lowercased())
        default: return fallback
        }
    }

    static func flag(_ remoteValues: [String: Any]?, _ key: String) -> Bool {
        truthy(remoteValues?[key])
    }

    /// The ad view's switches, read once per config so a reattach parses nothing.
    struct Switches: Equatable {
        var refreshBudgetResetSec: TimeInterval = 0
        var retryNoFillOnReattach = false
        var renderRetry = false
        var lazyFirstLoad = false
    }

    static func switches(_ remoteValues: [String: Any]?) -> Switches {
        Switches(
            refreshBudgetResetSec: refreshBudgetResetSec(remoteValues),
            retryNoFillOnReattach: flag(remoteValues, keyRetryNoFillOnReattach),
            renderRetry: flag(remoteValues, keyRenderRetry),
            lazyFirstLoad: flag(remoteValues, keyLazyFirstLoad)
        )
    }

    /// `keyRefreshBudgetResetMinutes` in seconds. 0 (off) when unset, not a
    /// number, or negative. Reads a number or text.
    static func refreshBudgetResetSec(_ remoteValues: [String: Any]?) -> TimeInterval {
        guard let minutes = SellwildSDK.number(remoteValues?[keyRefreshBudgetResetMinutes]),
              minutes > 0, minutes <= 100_000 else { return 0 }
        return minutes * 60
    }

    /// Whether the refresh cap starts again: the switch is on, the slot has
    /// rendered, and that render is at least `resetSec` old.
    static func budgetResets(resetSec: TimeInterval, lastRenderAt: Date?, now: Date) -> Bool {
        guard resetSec > 0, let lastRenderAt else { return false }
        return now.timeIntervalSince(lastRenderAt) >= resetSec
    }

    /// Whether a slot coming back on screen asks once more: only with refresh
    /// off (a slot that refreshes already retries), and only when its last
    /// request left it without an ad.
    static func retriesNoFillOnReattach(enabled: Bool, refreshMax: Int, slotFailed: Bool) -> Bool {
        enabled && refreshMax <= 0 && slotFailed
    }

    /// What a slot was doing when a request ended without an ad.
    struct FailedRequest {
        /// The auction had no winner, so there was no creative to render.
        var auctionFailed: Bool
        /// The request was itself the retry.
        var wasRetry: Bool
        var attached: Bool
        var paused: Bool
        var inBackground: Bool
    }

    /// Whether a failure gets one new request: a won creative that failed to
    /// render (not an auction with no bids), not itself the retry, with the
    /// slot attached, the app in front, and room in the refresh cap.
    static func retriesAfterRenderFailure(
        enabled: Bool,
        failure: FailedRequest,
        refreshMax: Int,
        hasRefreshBudget: Bool
    ) -> Bool {
        enabled && !failure.auctionFailed && !failure.wasRetry && failure.attached && !failure.paused
            && !failure.inBackground && (refreshMax <= 0 || hasRefreshBudget)
    }

    /// `banner.pos` for a feed ad, or nil to send none. Only the ad directly
    /// under the feed header counts as above the fold.
    static func bannerPosition(enabled: Bool, rowIndex: Int?) -> Int? {
        guard enabled, let rowIndex, rowIndex >= 0 else { return nil }
        return rowIndex <= 1 ? posAboveTheFold : posBelowTheFold
    }

    /// Whether a slot is within one screen of the visible area. `top` and
    /// `bottom` are the slot's edges measured from the top of the screen.
    static func isNearViewport(top: Double, bottom: Double, screenHeight: Double) -> Bool {
        screenHeight > 0 && bottom >= -screenHeight && top <= 2 * screenHeight
    }
}
