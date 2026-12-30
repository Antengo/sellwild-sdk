// SellwildFeedLoader.swift — what one feed load shows, after the feed file
// came: the pub's slices in place of the feed file (SLICES), then the
// reader's state's sports listings and local cars mixed in
// (spec/FEED-PARITY.md sections 2-4). Every optional part fails open to
// the feed it was given; nothing here throws. The view stays thin: it hands
// the feed file in and draws what comes back.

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
    var origins: [String: SellwildListingOrigin]
    /// Why each kind's slice was or was not shown (pf_cr / pf_lr).
    var sliceReads: [SellwildLocalKind: String]
    /// This load's slice picks, moved on as their cards are seen.
    let steps: SellwildSliceSteps
    /// With a car lane on: the lane's extra files for house cards.
    var houseCars: SellwildHouseCars?
}

final class SellwildFeedLoader {

    let fetcher: SellwildJSONFetching
    private let store: SellwildKeyValueStore
    private(set) weak var reporter: SellwildFailureReporting?
    let uid: String?
    let rng: () -> Double
    let nowMs: () -> Int64
    private let sliceTimeout: TimeInterval
    let stateTimeout: TimeInterval
    let fileTimeout: TimeInterval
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
         sliceTimeout: TimeInterval = SellwildFeedSlices.fetchTimeout,
         stateTimeout: TimeInterval = SellwildStateSlices.fetchTimeout,
         fileTimeout: TimeInterval = SellwildStateSlices.fileTimeout,
         fileRetryDelay: TimeInterval = 1.0,
         callbackQueue: DispatchQueue = .main) {
        self.fetcher = fetcher
        self.store = store
        self.reporter = reporter
        self.uid = uid
        self.rng = rng
        self.nowMs = nowMs
        self.sliceTimeout = sliceTimeout
        self.stateTimeout = stateTimeout
        self.fileTimeout = fileTimeout
        self.fileRetryDelay = fileRetryDelay
        self.callbackQueue = callbackQueue
    }

    /// What a feed load draws at once, before its slices, sports and cars
    /// have answered (spec section 8.3): the feed file. With slices on it is
    /// tagged as the fallback, since that is what this reader sees so far.
    func firstDraw(primary: SellwildListingsResponse, config: SellwildConfig) -> SellwildFeedLoad {
        let tag = SellwildFeedSlices.isOn(config.remoteValues)
            ? Self.fallbackTag(code: Self.pubCode(config.partnerCode))
            : .base(rv: primary.config["rv"] as? String)
        return SellwildFeedLoad(
            listings: primary.listings, tag: tag, feedUrl: config.effectiveListingsUrl, origins: [:],
            sliceReads: [:], steps: SellwildSliceSteps(store: store, reporter: reporter))
    }

    /// Build the whole feed load from the feed file's reply. `geoState` is the
    /// reader's state as the SDK knows it (partner geo or the CDN header).
    /// `keeping` says, once every file has answered, how many of the feed
    /// file's listings the reader has already seen: those stay first, and the
    /// rest is mixed below them. It and `completion` run on the callback
    /// queue, one right after the other.
    func load(primary: SellwildListingsResponse, config: SellwildConfig, geoState: String?,
              keeping: @escaping () -> Int = { 0 },
              completion: @escaping (SellwildFeedLoad) -> Void) {
        let remote = config.remoteValues
        let feedUrl = config.effectiveListingsUrl
        queue.async {
            var load = self.firstDraw(primary: primary, config: config)
            let steps = load.steps
            let local = { (load: SellwildFeedLoad) in
                self.mixLocal(load, config: config, geoState: geoState,
                              top: { Array(primary.listings.prefix(keeping())) }, done: completion)
            }
            guard SellwildFeedSlices.isOn(remote) else { return local(load) }
            self.withSlices(feedUrl: feedUrl, partnerCode: config.partnerCode,
                            count: SellwildFeedSlices.sliceCountOf(remote?["SLICE_COUNT"]),
                            steps: steps) { listings, tag, origins in
                if let listings { load.listings = listings }
                load.tag = tag
                load.origins = origins
                local(load)
            }
        }
    }

    // MARK: Feed slices (section 2)

    /// The partner code as the slice files name it.
    private static func pubCode(_ partnerCode: String) -> String {
        partnerCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The tag of a slices reader who is shown the feed file.
    private static func fallbackTag(code: String) -> SellwildFeedTag {
        SellwildFeedTag(swx: SellwildFeedSlices.experiment, swr: SellwildFeedSlices.fallbackArm, swv: "",
                        swc: SellwildFeedSlices.isPubCode(code) ? code : "", rv: nil)
    }

    private typealias SlicesDone = ([SellwildListing]?, SellwildFeedTag, [String: SellwildListingOrigin]) -> Void

    /// The reader's next `count` slices, joined in pick order with repeated
    /// ids dropped; nil listings (keep the feed file) on any miss of the
    /// manifest or the first slice, reported as feed.slice.missing. A miss
    /// of an extra slice leaves it out, unreported. Runs on `queue`.
    private func withSlices(feedUrl: String, partnerCode: String, count: Int, steps: SellwildSliceSteps,
                            done: @escaping SlicesDone) {
        let code = Self.pubCode(partnerCode)
        let fallback = { (reason: String, url: String, ms: Int?) in
            self.reporter?.report(SellwildFailure(
                code: .feedSliceMissing, component: .feed,
                message: "slice not used (\(reason)); reader shown the feed file, tagged fallback",
                context: ["reason": reason, "file": SellwildJSValue.urlFileName(url), "ms": ms.map(String.init) ?? ""]))
            done(nil, Self.fallbackTag(code: code), [:])
        }
        guard SellwildFeedSlices.isPubCode(code) else { return fallback("no-code", feedUrl, nil) }
        let mUrl = SellwildFeedSlices.manifestUrl(feedUrl: feedUrl, pubCode: code)
        guard let manifestURL = URL(string: mUrl) else { return fallback("manifest", mUrl, nil) }

        fetcher.fetchJSON(manifestURL, timeout: sliceTimeout) { outcome, ms in
            self.queue.async {
                guard case .json(let manifest) = outcome else {
                    return fallback(outcome.isTimeout ? "timeout" : "manifest", mUrl, ms)
                }
                let ids = steps.pickSlices(key: SellwildFeedSlices.stepKey(pubCode: code),
                                           ids: SellwildFeedSlices.manifestSliceIds(manifest),
                                           readerId: self.uid, n: count, rng: self.rng)
                // A picked id whose file is not a URL is left out.
                let slices = ids.compactMap { id in
                    URL(string: SellwildFeedSlices.sliceUrl(feedUrl: feedUrl, id: id)).map { (id: id, url: $0) }
                }
                guard let first = slices.first else { return fallback("no-slices", mUrl, nil) }
                self.fetchSlices(slices.map(\.url)) { replies in
                    let sUrl = first.url.absoluteString
                    let reply = replies[0]
                    guard case .json(let file) = reply.0 else {
                        return fallback(reply.0.isTimeout ? "timeout" : "fetch", sUrl, reply.1)
                    }
                    guard let firstListings = SellwildAPIClient.feedFileListings(file) else {
                        return fallback("empty", sUrl, nil)
                    }
                    let (listings, origins) = Self.joinSlices(firstListings, ids: slices.map(\.id), replies: replies)
                    let manifestRv = (manifest as? [String: Any])?["rv"] as? String
                    let fileRv = Self.feedConfig(file)?["rv"] as? String
                    done(listings, SellwildFeedTag(swx: SellwildFeedSlices.experiment, swr: first.id,
                                                   swv: manifestRv ?? fileRv ?? "", swc: code, rv: nil), origins)
                }
            }
        }
    }

    /// Every picked slice file, fetched side by side; the replies come back
    /// in pick order on `queue`.
    private func fetchSlices(_ urls: [URL], done: @escaping ([(SellwildFetchOutcome, Int)]) -> Void) {
        var replies = [(SellwildFetchOutcome, Int)](repeating: (.network, 0), count: urls.count)
        let group = DispatchGroup()
        for (k, url) in urls.enumerated() {
            group.enter()
            fetcher.fetchJSON(url, timeout: sliceTimeout) { outcome, ms in
                self.queue.async {
                    replies[k] = (outcome, ms)
                    group.leave()
                }
            }
        }
        group.notify(queue: queue) { done(replies) }
    }

    /// The first slice's listings, then each extra slice that came, with
    /// repeated ids dropped, and the slice each listing came from.
    private static func joinSlices(_ firstListings: [SellwildListing], ids: [String],
                                   replies: [(SellwildFetchOutcome, Int)])
        -> ([SellwildListing], [String: SellwildListingOrigin]) {
        var listings: [SellwildListing] = []
        var origins: [String: SellwildListingOrigin] = [:]
        var seen = Set<String>()
        let add = { (list: [SellwildListing], slice: String) in
            for listing in list {
                if let id = SellwildJSValue.listingId(listing) {
                    if seen.contains(id) { continue }
                    seen.insert(id)
                    origins[id] = .slice(slice)
                }
                listings.append(listing)
            }
        }
        add(firstListings, ids[0])
        for k in 1..<ids.count {
            if let list = replies[k].0.json.flatMap(SellwildAPIClient.feedFileListings) { add(list, ids[k]) }
        }
        return (listings, origins)
    }

    private static func feedConfig(_ json: Any?) -> [String: Any]? {
        SellwildAPIClient.feedFileResult(json)?["config"] as? [String: Any]
    }
}
