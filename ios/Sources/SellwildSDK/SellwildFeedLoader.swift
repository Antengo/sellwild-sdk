// SellwildFeedLoader.swift — reads the files of a feed load beside the feed
// file: the pub's slices (SellwildFeedLoader+Slices.swift) and the reader's
// state's sports listings and local cars (SellwildFeedLoader+Local.swift),
// spec/FEED-PARITY.md sections 2-4. `SellwildFeedRun` says when each is asked
// for and which one is shown. Nothing here throws.

import Foundation

/// Where a shown listing came from, for the step store and the feedView
/// counts: a feed slice, or a local file (its kind and its slice or file id).
enum SellwildListingOrigin: Equatable {
    case slice(String)
    case local(SellwildLocalKind, String)
}

/// One feed load's listings and what the events say about them.
struct SellwildFeedLoad {
    var listings: [SellwildListing]
    var tag: SellwildFeedTag
    var feedUrl: String
    /// By listing id; a listing from the feed file has none.
    var origins: [String: SellwildListingOrigin] = [:]
    /// Why each kind's slice was or was not shown (pf_cr / pf_lr).
    var sliceReads: [SellwildLocalKind: String] = [:]
    /// This load's slice picks, moved on as their cards are seen.
    let steps: SellwildSliceSteps
    /// With a car lane on: the lane's extra files for house cards.
    var houseCars: SellwildHouseCars?

    /// The local files' listings mixed in, sports first (spec 8.3.4). The
    /// first `kept` listings, which the reader has seen, stay first: they come
    /// out of the mixed list, and the rest of it follows in its order.
    mutating func mix(_ files: [SellwildLocalFile], kept: Int, rng: () -> Double) {
        let id = SellwildJSValue.listingId
        let own = Set(listings.compactMap(id))
        var mixed = listings
        for file in files.sorted(by: { $0.kind == .local && $1.kind == .cars }) {
            let before = Set(mixed.compactMap(id))
            mixed = file.kind == .local
                ? SellwildStateSlices.insertShuffled(mixed, file.list, everyN: file.everyN, rng: rng, id: id)
                : SellwildStateSlices.insertEveryNth(mixed, file.list, everyN: file.everyN, id: id)
            guard let arm = file.arm else { continue }
            for added in Set(mixed.compactMap(id)).subtracting(before) { origins[added] = .local(file.kind, arm) }
        }
        // The feed's own listings keep their order in the mix, so the kept
        // ones are the first it has.
        var left = kept
        let rest = mixed.filter { listing in
            guard left > 0, id(listing).map(own.contains) != false else { return true }
            left -= 1
            return false
        }
        listings = Array(listings.prefix(kept)) + rest
    }
}

final class SellwildFeedLoader {

    let fetcher: SellwildJSONFetching
    let store: SellwildKeyValueStore
    private(set) weak var reporter: SellwildFailureReporting?
    let uid: String?
    let rng: () -> Double
    let nowMs: () -> Int64
    /// The app run's random number for a reader with no id (SLICES_SHARE).
    private let shareRoll: Double
    /// Gets the slice manifest's reply headers, which say where the reader is.
    let onManifestReply: (HTTPURLResponse) -> Void
    /// Wait before a numbered or state file's one retry (spec 8.1).
    let fileRetryDelay: TimeInterval
    let callbackQueue: DispatchQueue
    /// Every step of a load runs here, so its state needs no lock.
    let queue = DispatchQueue(label: "com.sellwild.sdk.feedloader")

    init(fetcher: SellwildJSONFetching,
         store: SellwildKeyValueStore = SellwildDefaultsStore.standard,
         reporter: SellwildFailureReporting? = SellwildFailureLogReporter.shared,
         uid: String?,
         rng: @escaping () -> Double = { Double.random(in: 0..<1) },
         nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
         shareRoll: Double = SellwildFeedSlices.shareRoll,
         onManifestReply: @escaping (HTTPURLResponse) -> Void = SellwildAPIClient.seedGeoFromCloudFrontIfEmpty,
         fileRetryDelay: TimeInterval = 1.0,
         callbackQueue: DispatchQueue = .main) {
        self.fetcher = fetcher
        self.store = store
        self.reporter = reporter
        self.uid = uid
        self.rng = rng
        self.nowMs = nowMs
        self.shareRoll = shareRoll
        self.onManifestReply = onManifestReply
        self.fileRetryDelay = fileRetryDelay
        self.callbackQueue = callbackQueue
    }

    /// Whether this reader is shown slices (SLICES and SLICES_SHARE).
    func readsSlices(_ remote: [String: Any]?) -> Bool {
        SellwildFeedSlices.isOn(remote)
            && SellwildFeedSlices.onSlicesSide(share: remote?["SLICES_SHARE"], uid: uid, random: shareRoll)
    }

    /// GET `url` as one of `requests`; `done` runs on `queue`, and never once
    /// they are cancelled.
    func get(_ url: URL, for requests: SellwildRequests, timeout: TimeInterval, fresh: Bool = false,
             onResponse: ((HTTPURLResponse) -> Void)? = nil, done: @escaping SellwildFetchDone) {
        guard !requests.isCancelled else { return }
        requests.add(fetcher.fetchJSON(url, timeout: timeout, fresh: fresh, onResponse: onResponse) { outcome, ms in
            self.queue.async {
                if !requests.isCancelled { done(outcome, ms) }
            }
        })
    }
}
