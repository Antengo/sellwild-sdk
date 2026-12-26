// SellwildCreativeTimeout.swift
//
// How long a won banner creative may take to load before Prebid gives up on it
// ("Creative factory Timeout"). Prebid's default is 6 s.
//
// Keys: MOBILE_CREATIVE_TIMEOUT_MS_IOS, else MOBILE_CREATIVE_TIMEOUT_MS
// (milliseconds, number or numeric string). Unset, blank or invalid = Prebid's
// default. Clamped to [minMs, maxMs]. Android reads the same shared key.

import Foundation

enum SellwildCreativeTimeout {

    /// Below 1 s nearly every creative would fail; above 30 s a stuck creative
    /// holds the slot blank too long.
    static let minMs = 1_000
    static let maxMs = 30_000

    static func resolveMs(remoteValues: [String: Any]?) -> Int? {
        guard let remoteValues else { return nil }
        for key in ["MOBILE_CREATIVE_TIMEOUT_MS_IOS", "MOBILE_CREATIVE_TIMEOUT_MS"] {
            let ms: Double?
            switch remoteValues[key] {
            case let n as NSNumber where !(n === kCFBooleanTrue || n === kCFBooleanFalse):
                ms = n.doubleValue
            case let s as String:
                ms = Double(s.trimmingCharacters(in: .whitespaces))
            default:
                ms = nil
            }
            guard let ms, ms.isFinite, ms > 0 else { continue }
            return Int(min(max(ms, Double(minMs)), Double(maxMs)))
        }
        return nil
    }
}
