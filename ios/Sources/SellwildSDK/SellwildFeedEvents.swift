// SellwildFeedEvents.swift — the feed's events (spec/FEED-PARITY.md
// section 7) and what one feed load counts for its feedView.
//
// click (or the dealer rule's click event) on every listing tap; feedView
// once per feed load, with the web blockerCheck's feed fields
// (src/failures/perf.ts). The feed's `view` is SellwildFirstAdViewedGuard's.
//   pf_fx/fr/fv/fc  the feed shown, once one of its cards was viewable
//   pf_fk/fo        clicks on feed cards, and of them the ones that left sellwild.com
//   pf_cf/cs/ck/co  the cars' slice or file, cards seen, clicks, off-site clicks
//   pf_lf/ls/lk/lo  the same for the sports listings
//   pf_cx/pf_lx     other files of the kind: file:seen:clicks:offsite
//   pf_cr/pf_lr     why the cars' / sports' slice was or was not shown
// Pure builders; `SellwildFeedExposure` holds one load's counts (main thread).

import Foundation

enum SellwildFeedEvents {

    /// A count as the web sends it: whole, 0...9999, as text.
    static func count(_ n: Int) -> String { String(min(max(0, n), 9999)) }

    /// Attributes with the empty ones left out.
    static func compact(_ attributes: [String: String?]) -> [String: String] {
        attributes.compactMapValues { v in (v?.isEmpty ?? true) ? nil : v }
    }

    /// The partner code as the feed sends it: lower case.
    static func partnerCode(_ config: SellwildConfig) -> String {
        config.partnerCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// A tap on a listing, the one event it sends: the dealer rule's
    /// `clickEvent` for a listing of its data source, else `click`. The label
    /// is the listing id, as on web. An ad's `click` has the zone in its
    /// label; `target` tells them apart. Nil for a listing without an id.
    static func click(listing: SellwildListing, config: SellwildConfig, tag: SellwildFeedTag,
                      rules: SellwildLinkRules) -> SellwildEvent? {
        guard !listing.id.isEmpty else { return nil }
        let dealer = rules.dealer.flatMap { listing.dataSourceId == $0.dataSource ? $0 : nil }
        let name = dealer?.clickEvent ?? "click"
        return SellwildEvent(event: name, label: listing.id, attributes: compact([
            "target": "listing",
            "dataSourceId": listing.dataSourceId,
            "widgetType": "app",
            "widgetName": config.slug,
            "code": partnerCode(config),
            "version": SellwildSDK.sdkVersion,
            "release": SellwildSDK.sdkVersion,
            "swx": tag.swx,
            "swr": tag.swr,
            "swv": tag.swv
        ]))
    }

    /// The feed load's feedView.
    static func feedView(config: SellwildConfig, fields: [String: String]) -> SellwildEvent {
        var attributes = fields
        attributes["surface"] = "app"
        attributes["code"] = partnerCode(config)
        attributes["release"] = SellwildSDK.sdkVersion
        return SellwildEvent(event: "feedView", attributes: compact(attributes))
    }
}

/// One feed load's counts for its feedView, and the slice steps its cards
/// move. Main thread only.
final class SellwildFeedExposure {

    /// Files of a kind counted past the first (pf_cx / pf_lx).
    static let maxExtraFiles = 4

    private struct LocalCounts {
        var file: String
        var seen: Set<String> = []
        var clicks = 0
        var offsite = 0
    }

    private var load: SellwildFeedLoad
    /// The tag of the load's first draw: its feed-file cards keep it.
    private let firstTag: SellwildFeedTag
    /// A slice's card was viewable, or tapped.
    private var sliceSeen = false
    private var extraOrigins: [String: SellwildListingOrigin] = [:]
    private var feedSeen = false
    private var feedClicks = 0
    private var feedOffsite = 0
    /// Per kind, the files whose cards were drawn: the first, then extras.
    private var locals: [SellwildLocalKind: [LocalCounts]] = [:]
    private(set) var feedViewSent = false

    init(load: SellwildFeedLoad) {
        self.load = load
        firstTag = load.tag
    }

    /// The feed the reader has seen, which the feedView names: the slices from
    /// their first card seen or tapped, until then the load's first draw.
    /// Slices that came too late to show a card are not credited.
    var tag: SellwildFeedTag { sliceSeen ? load.tag : firstTag }

    /// The feed a listing's card belongs to, which its click and link name: a
    /// slice's card the slices, a feed-file card the first draw. A local card
    /// has no feed of its own: the one seen so far.
    func tag(of listingId: String) -> SellwildFeedTag {
        switch origin(of: listingId) {
        case .slice?: return load.tag
        case .local?: return tag
        case nil: return firstTag
        }
    }

    /// The load's slices, sports and cars are in (spec 8.3): their origins
    /// count from here on. What was counted so far stays, so the load still
    /// has one feedView. `shown`, the listings house cards already show, stay
    /// the feed file's even when a slice has them too.
    func mixed(_ load: SellwildFeedLoad, shown: Set<String> = []) {
        self.load = load
        for id in shown {
            if case .slice? = load.origins[id] { self.load.origins[id] = nil }
        }
    }

    func origin(of listingId: String) -> SellwildListingOrigin? {
        load.origins[listingId] ?? extraOrigins[listingId]
    }

    /// Where the house cards' extra cars came from.
    func addOrigins(_ origins: [String: SellwildListingOrigin]) {
        extraOrigins.merge(origins) { old, _ in old }
    }

    /// The feed's exposure fields: the tag, and the feed code (a slice
    /// reader's pub code, else the feed URL's).
    var feedFields: [String: String] {
        let t = tag
        let code = (t.swc ?? "").isEmpty ? SellwildFeedSlices.feedCode(load.feedUrl) : t.swc!
        return [
            "pf_fx": t.swx ?? SellwildFeedSlices.baseExperiment,
            "pf_fr": t.swr ?? SellwildFeedSlices.controlArm,
            "pf_fv": t.swv ?? "",
            "pf_fc": code
        ]
    }

    private func index(of kind: SellwildLocalKind, file: String) -> Int? {
        locals[kind]?.firstIndex { $0.file == file }
    }

    /// A card was drawn: a local file's first drawn card starts its counts.
    /// The first file of a kind is pf_cf / pf_lf, the next 4 pf_cx / pf_lx.
    func notePainted(_ listingId: String) {
        guard case .local(let kind, let file)? = origin(of: listingId) else { return }
        let files = locals[kind] ?? []
        guard files.count <= Self.maxExtraFiles, index(of: kind, file: file) == nil else { return }
        locals[kind] = files + [LocalCounts(file: file)]
    }

    /// A card was viewable (section 6): the feed counts as seen, a local
    /// card counts once, and the first card of a picked slice or file moves
    /// the reader one slice on.
    func noteViewable(_ listingId: String) {
        feedSeen = true
        switch origin(of: listingId) {
        case .slice(let id)?:
            sliceSeen = true
            load.steps.noteSeen(id)
        case .local(let kind, let file)?:
            if let i = index(of: kind, file: file) { locals[kind]?[i].seen.insert(listingId) }
            load.steps.noteSeen(file)
        case nil:
            break
        }
    }

    /// A tap opened `url`: a local card's click is its file's, any other the
    /// feed's.
    func noteClick(_ listingId: String, url: String) {
        let offsite = SellwildListingLinks.isOffsite(url)
        if case .local(let kind, let file)? = origin(of: listingId) {
            guard let i = index(of: kind, file: file) else { return }
            locals[kind]?[i].clicks += 1
            if offsite { locals[kind]?[i].offsite += 1 }
            return
        }
        if case .slice? = origin(of: listingId) { sliceSeen = true }
        feedClicks += 1
        if offsite { feedOffsite += 1 }
    }

    /// The pf_* fields as they stand.
    var fields: [String: String] {
        let count = SellwildFeedEvents.count
        var out: [String: String] = [:]
        if feedSeen {
            out = feedFields
            out["pf_fk"] = count(feedClicks)
            out["pf_fo"] = count(feedOffsite)
        }
        for kind in [SellwildLocalKind.cars, .local] {
            let p = kind.prefix
            if let why = load.sliceReads[kind] { out["\(p)r"] = why }
            guard let files = locals[kind], let c = files.first else { continue }
            out["\(p)f"] = c.file
            out["\(p)s"] = count(c.seen.count)
            out["\(p)k"] = count(c.clicks)
            out["\(p)o"] = count(c.offsite)
            // The other files of the kind seen or clicked: file:seen:clicks:offsite.
            let extra = files.dropFirst().filter { !$0.seen.isEmpty || $0.clicks > 0 }
            if !extra.isEmpty {
                out["\(p)x"] = extra
                    .map { [$0.file, count($0.seen.count), count($0.clicks), count($0.offsite)].joined(separator: ":") }
                    .joined(separator: ",")
            }
        }
        return out
    }

    /// Whether the reader has seen a card or tapped a local one: a pf_cr or
    /// pf_lr alone is not a reader's doing.
    var hasCounts: Bool { feedSeen || locals.values.joined().contains { $0.clicks > 0 } }

    /// The feedView's fields, once per feed load; nil after the first call,
    /// or when there is nothing to say.
    func takeFeedView() -> [String: String]? {
        guard !feedViewSent else { return nil }
        let f = fields
        guard !f.isEmpty else { return nil }
        feedViewSent = true
        return f
    }
}
