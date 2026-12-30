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
// The feed file is the fallback, tagged swx "slices", swr "fallback", swv why.
// SLICES_SHARE percent of the readers get slices; the rest read the feed file
// as if SLICES were off.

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

    /// The feed file, shown to a slices reader in place of their slices, and why.
    static func fallback(code: String, reason: SellwildSliceMissReason) -> SellwildFeedTag {
        SellwildFeedTag(swx: SellwildFeedSlices.experiment, swr: SellwildFeedSlices.fallbackArm, swv: reason.rawValue,
                        swc: SellwildFeedSlices.isPubCode(code) ? code : "", rv: nil)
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

/// Why a slices reader is shown the feed file (swv, and feed.slice.missing's
/// `ctx.reason`).
enum SellwildSliceMissReason: String {
    /// No partner code that can name a file.
    case noCode = "no-code"
    /// The manifest failed or is not JSON.
    case manifest
    /// The manifest lists no slice.
    case noSlices = "no-slices"
    /// The first slice failed or is not JSON.
    case fetch
    /// The first slice has no listings.
    case empty
    /// The slices took too long. Counted, not reported.
    case timeout
}

enum SellwildFeedSlices {

    static let experiment = "slices"
    static let baseExperiment = "base"
    static let controlArm = "control"
    static let fallbackArm = "fallback"
    /// How long the manifest, and each slice file, may take (`backupAfter` and
    /// `waitAtMost` decide long before).
    static let fetchTimeout: TimeInterval = 15
    /// With no slice here by now, the feed file is asked for too.
    static let backupAfter: TimeInterval = 1.5
    /// From here on a feed file that is in is shown. Both from the load's start.
    static let waitAtMost: TimeInterval = 3
    /// SLICE_COUNT past this reads this many: each slice is a request.
    static let maxCount = 4

    private static let sliceIdPattern = "^s-[a-z0-9]{1,12}$"
    private static let pubCodePattern = "^[A-Za-z0-9_-]{1,40}$"

    /// Whether remote config turns slices on (`SLICES`, read as the web's flag).
    static func isOn(_ remote: [String: Any]?) -> Bool {
        SellwildJSValue.flag(remote?["SLICES"])
    }

    /// The share of readers' one random number for a reader with no id: the
    /// same for the whole app run, so every feed puts them on one side.
    static let shareRoll = Double.random(in: 0..<1)

    /// SLICES_SHARE as a percent: a whole number 0...100, as a number or as 1
    /// to 3 digits of text; 100 for anything else.
    static func slicesShareOf(_ value: Any?) -> Int {
        let n: Double
        switch value {
        case let text as String:
            let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard SellwildJSValue.matches(digits, "^[0-9]{1,3}$"), let percent = Double(digits) else { return 100 }
            n = percent
        case let number as NSNumber where !SellwildJSValue.isBool(number):
            n = number.doubleValue
        default:
            return 100
        }
        return n >= 0 && n <= 100 && n == n.rounded() ? Int(n) : 100
    }

    /// Whether a reader is among the `share` percent who get slices. An id
    /// keeps its side; with none, `random` (0..<1) decides.
    static func onSlicesSide(share: Any?, uid: String?, random: Double) -> Bool {
        let percent = slicesShareOf(share)
        if percent >= 100 { return true }
        if percent <= 0 { return false }
        guard let uid, !uid.isEmpty else { return random * 100 < Double(percent) }
        return SellwildFeedHash.fnv1a32("\(uid):slices-share") % 100 < UInt32(percent)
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

    // MARK: Joining

    /// One picked slice's file.
    struct SliceFile<T> {
        var id: String
        /// Nil for one that did not come in time.
        var listings: [T]?
        /// The file's own.
        var rv: String?
    }

    /// The slices as one feed.
    struct Joined<T> {
        var listings: [T] = []
        /// The slice that placed each id.
        var origins: [String: String] = [:]
        var tag: SellwildFeedTag
    }

    /// The slices as one feed: a listing from each in turn, in pick order, an
    /// id already placed left out. Slice after slice would fill a phone's
    /// screen with one kind of thing.
    static func joinSlices<T>(_ slices: [SliceFile<T>], rv: String?, code: String, id: (T) -> String?) -> Joined<T> {
        let first = slices.first
        var out = Joined<T>(tag: SellwildFeedTag(swx: experiment, swr: first?.id ?? "", swv: rv ?? first?.rv ?? "",
                                                 swc: code, rv: nil))
        for i in 0..<(slices.map { $0.listings?.count ?? 0 }.max() ?? 0) {
            for slice in slices {
                guard let list = slice.listings, i < list.count else { continue }
                if let key = id(list[i]) {
                    guard out.origins[key] == nil else { continue }
                    out.origins[key] = slice.id
                }
                out.listings.append(list[i])
            }
        }
        return out
    }

    // MARK: Stepping (shared with the cars and sports)

    /// Where a reader starts in a list of `count` slices: fnv1a32 of their
    /// trimmed id, mod the count; random without an id.
    static func sliceStart(count: Int, readerId: String?, rng: () -> Double) -> Int {
        guard count > 0 else { return 0 }
        let id = (readerId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { return Int(SellwildFeedHash.fnv1a32(id) % UInt32(clamping: count)) }
        let r = (SellwildNumber.clampedInt((rng() * Double(count)).rounded(.down)) ?? 0) % count
        return r < 0 ? r + count : r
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
        let start = id.isEmpty
            ? sliceStart(count: slices, readerId: nil, rng: rng)
            : Int(SellwildFeedHash.fnv1a32("slices:\(id)"))
        let hours = Int(nowMs >= 0 ? nowMs / hourMs : (nowMs + 1) / hourMs - 1)
        // `at` is within `slices` of 0 at every step: no sum overflows, whatever
        // number of files the remote config asks for.
        let from = start % slices
        let turn = hours % slices
        let at = turn < 0 ? from + turn : turn - (slices - from)
        return (at < 0 ? at + slices : at) + 1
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
