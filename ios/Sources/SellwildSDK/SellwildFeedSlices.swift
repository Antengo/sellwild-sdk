// SellwildFeedSlices.swift — the feed slice library (remote config SLICES),
// spec/FEED-PARITY.md section 2. Pure: the web's src/utils/slices.ts, and
// the stepping shared with the cars and sports (src/core/utils/stateSlices.ts).
//
// A pub with SLICES on shows each reader their next unseen SLICE_COUNT
// slices of one shared library instead of its own feed file:
//
//   <cacheBase>/slices/pubs/<code>.json   { slices: [[id, ...] | id, ...], rv }
//   <cacheBase>/slices/<id>[-avif]        a feed file
//
// The feed file is the fallback, tagged swx "slices", swr "fallback".

import Foundation

/// What a click and a feedView say about the feed shown (the web's
/// `swx`/`swr`/`swv`/`swc` config fields): experiment, arm, rv and the pub
/// code a slice reader carries. `rv` is the feed file's own rv, read when no
/// experiment is set.
struct SellwildFeedTag: Equatable {
    var swx: String?
    var swr: String?
    var swv: String?
    var swc: String?
    var rv: String?

    /// The plain feed: base, control, the file's rv.
    static func base(rv: String?) -> SellwildFeedTag {
        SellwildFeedTag(swx: SellwildFeedSlices.baseExperiment, swr: SellwildFeedSlices.controlArm,
                        swv: rv ?? "", swc: nil, rv: rv)
    }

    /// The click tag for a sellwild.com link (the web's `armQuery`).
    var clickTag: String {
        let v = swx != nil ? swv : rv
        return SellwildFeedHash.feedTag(
            experiment: swx ?? SellwildFeedSlices.baseExperiment,
            arm: swr ?? SellwildFeedSlices.controlArm,
            rv: v ?? "")
    }
}

enum SellwildFeedSlices {

    static let experiment = "slices"
    static let baseExperiment = "base"
    static let controlArm = "control"
    static let fallbackArm = "fallback"
    /// How long the manifest, and each slice file, may take.
    static let fetchTimeout: TimeInterval = 1.5
    /// SLICE_COUNT past this reads this many: each slice is a request.
    static let maxCount = 4

    private static let sliceIdPattern = "^s-[a-z0-9]{1,12}$"
    private static let pubCodePattern = "^[A-Za-z0-9_-]{1,40}$"

    /// Whether remote config turns slices on (`SLICES`, read as the web's flag).
    static func isOn(_ remote: [String: Any]?) -> Bool {
        SellwildJSValue.flag(remote?["SLICES"])
    }

    /// SLICE_COUNT as the number of slices read: a whole number 1...4, else 1.
    static func sliceCountOf(_ value: Any?) -> Int {
        let n = SellwildJSValue.number(value).rounded(.down)
        guard n.isFinite, n >= 1 else { return 1 }
        return Int(min(n, Double(maxCount)))
    }

    static func isPubCode(_ code: String) -> Bool {
        SellwildJSValue.matches(code, pubCodePattern)
    }

    /// Everything before the feed URL's file name: `https://cache.sellwild.com`.
    static func cacheBase(_ feedUrl: String) -> String {
        let end = feedUrl.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? feedUrl.endIndex
        let path = feedUrl[..<end]
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    static func manifestUrl(feedUrl: String, pubCode: String) -> String {
        "\(cacheBase(feedUrl))/slices/pubs/\(pubCode).json"
    }

    /// The slice's file in the feed's own image format.
    static func sliceUrl(feedUrl: String, id: String) -> String {
        "\(cacheBase(feedUrl))/slices/\(id)\(feedUrl.contains("-avif") ? "-avif" : "")"
    }

    /// The step key of a pub's slices.
    static func stepKey(pubCode: String) -> String { "\(experiment):\(pubCode)" }

    /// The distinct slice ids of a manifest's `slices`, in its order. An entry
    /// is an id or a list whose first item is the id.
    static func manifestSliceIds(_ manifest: Any?) -> [String] {
        guard let m = manifest as? [String: Any], let list = m["slices"] as? [Any] else { return [] }
        var ids: [String] = []
        for entry in list {
            let id = (entry as? [Any])?.first ?? entry
            if let s = id as? String, SellwildJSValue.matches(s, sliceIdPattern), !ids.contains(s) { ids.append(s) }
        }
        return ids
    }

    // MARK: Stepping (shared with the cars and sports)

    /// Where a reader starts in a list of `count` slices: fnv1a32 of their
    /// trimmed id, mod the count; random without an id.
    static func sliceStart(count: Int, readerId: String?, rng: () -> Double) -> Int {
        guard count > 0 else { return 0 }
        let id = (readerId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { return Int(SellwildFeedHash.fnv1a32(id) % UInt32(clamping: count)) }
        let r = Int((rng() * Double(count)).rounded(.down))
        return ((r % count) + count) % count
    }

    /// The `n` slices a feed load shows: from `start + step` on, wrapping,
    /// never one twice (fewer when the list is shorter).
    static func stepSlices(_ ids: [String], start: Int, step: Int, n: Int) -> [String] {
        let count = ids.count
        guard count > 0 else { return [] }
        let at = ((start % count + max(0, step) % count) % count + count) % count
        var out: [String] = []
        var k = 0
        while k < n && k < count {
            out.append(ids[(at + k) % count])
            k += 1
        }
        return out
    }

    private static let hourMs: Int64 = 3_600_000

    /// The numbered file (1...slices) a reader reads this hour, or nil when
    /// there is nothing to rotate (slices unset or 1). Starts at
    /// fnv1a32("slices:<id>") and steps one file each hour.
    static func rotationSlice(slices: Int?, readerId: String?, nowMs: Int64, rng: () -> Double) -> Int? {
        guard let slices, slices > 1 else { return nil }
        let id = (readerId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let start: Int64 = id.isEmpty
            ? Int64((rng() * Double(slices)).rounded(.down))
            : Int64(SellwildFeedHash.fnv1a32("slices:\(id)"))
        let hours = nowMs >= 0 ? nowMs / hourMs : (nowMs - hourMs + 1) / hourMs
        let s = Int64(slices)
        return Int((((start + hours) % s) + s) % s) + 1
    }

    // MARK: Feed code

    private static let maxFeedCode = 64

    /// The feed code of a feed URL, for pf_fc: `listings-img-data-sm-<code>`
    /// (also `-avif-` / `-rss-`) gives `<code>`, the main feed `_main`; any
    /// other URL its last path part, `.json` dropped.
    static func feedCode(_ url: String) -> String {
        let feedFile = "listings-img-data-sm(?:-(?:avif|rss))?(?:-([^/?#]+))?(?:[?#]|$)"
        if let re = try? NSRegularExpression(pattern: feedFile),
           let m = re.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) {
            if let r = Range(m.range(at: 1), in: url) { return String(url[r]) }
            return "_main"
        }
        let end = url.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? url.endIndex
        var path = String(url[..<end])
        if let r = path.range(of: "^(?:[a-z][a-z0-9+.-]*:)?//[^/]*", options: [.regularExpression, .caseInsensitive]) {
            path.removeSubrange(r)
        }
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        let noJson = last.replacingOccurrences(of: "\\.json$", with: "",
                                               options: [.regularExpression, .caseInsensitive])
        let clean = noJson.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
        return String(clean.prefix(maxFeedCode))
    }
}
