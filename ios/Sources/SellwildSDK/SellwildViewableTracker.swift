// SellwildViewableTracker.swift — when a feed card counts as viewable
// (spec/FEED-PARITY.md section 6): at least 50% of it on screen for one
// continuous second while the app is in the foreground, once per card per
// feed load. Pure: the view samples what is on screen and hands it in.

import Foundation

struct SellwildViewableTracker {

    static let ratio = 0.5
    static let duration: TimeInterval = 1.0

    /// When each card now at 50% or more first got there, by card key.
    private var since: [String: TimeInterval] = [:]
    /// Cards already counted this feed load.
    private(set) var fired: Set<String> = []

    /// Take one sample: each card's on-screen share at `now`, and whether the
    /// app is active. Returns the cards that became viewable with it, in key
    /// order. A card that drops under 50%, leaves the sample, or an app that
    /// goes inactive starts its second again.
    mutating func update(ratios: [String: Double], now: TimeInterval, active: Bool) -> [String] {
        guard active else {
            since.removeAll()
            return []
        }
        var next: [String: TimeInterval] = [:]
        var out: [String] = []
        for (key, r) in ratios where r >= Self.ratio && !fired.contains(key) {
            let start = since[key] ?? now
            if now - start >= Self.duration {
                fired.insert(key)
                out.append(key)
            } else {
                next[key] = start
            }
        }
        since = next
        return out.sorted()
    }

    /// A new feed load: every card can count again.
    mutating func reset() {
        since.removeAll()
        fired.removeAll()
    }

    /// The share of `card` inside `visible` (0...1). An empty card is 0.
    static func visibleRatio(card: CGRect, visible: CGRect) -> Double {
        let area = card.width * card.height
        guard area > 0 else { return 0 }
        let hit = card.intersection(visible)
        guard !hit.isNull else { return 0 }
        return Double(hit.width * hit.height / area)
    }
}
