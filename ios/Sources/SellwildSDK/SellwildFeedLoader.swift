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
    var houseCars: SellwildHouseCars? = nil
}

final class SellwildFeedLoader {

    private let fetcher: SellwildJSONFetching
    private let store: SellwildKeyValueStore
    private weak var reporter: SellwildFailureReporting?
    private let uid: String?
    private let rng: () -> Double
    private let nowMs: () -> Int64
    private let sliceTimeout: TimeInterval
    private let stateTimeout: TimeInterval
    private let fileTimeout: TimeInterval
    /// Wait before a numbered or state file's one retry (spec 8.1).
    private let fileRetryDelay: TimeInterval
    private let callbackQueue: DispatchQueue
    /// Every step of a load runs here, so its state needs no lock.
    private let queue = DispatchQueue(label: "com.sellwild.sdk.feedloader")

    init(fetcher: SellwildJSONFetching,
         store: SellwildKeyValueStore = SellwildDefaultsStore.standard,
         reporter: SellwildFailureReporting? = SellwildFailureReporter.shared,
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

    /// Build the feed load from the feed file's reply. `geoState` is the
    /// reader's state as the SDK knows it (partner geo or the CDN header).
    func load(primary: SellwildListingsResponse, config: SellwildConfig, geoState: String?,
              completion: @escaping (SellwildFeedLoad) -> Void) {
        let remote = config.remoteValues
        let feedUrl = config.effectiveListingsUrl
        queue.async {
            let steps = SellwildSliceSteps(store: self.store, reporter: self.reporter)
            var load = SellwildFeedLoad(
                listings: primary.listings,
                tag: .base(rv: primary.config["rv"] as? String),
                feedUrl: feedUrl, origins: [:], sliceReads: [:], steps: steps)
            let local = { (load: SellwildFeedLoad) in
                self.mixLocal(load, config: config, remote: remote, geoState: geoState) { done in
                    self.callbackQueue.async { completion(done) }
                }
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

    /// The reader's next `count` slices, joined in pick order with repeated
    /// ids dropped; nil listings (keep the feed file) on any miss of the
    /// manifest or the first slice, reported as feed.slice.missing. A miss
    /// of an extra slice leaves it out, unreported. Runs on `queue`.
    private func withSlices(feedUrl: String, partnerCode: String, count: Int, steps: SellwildSliceSteps,
                            done: @escaping ([SellwildListing]?, SellwildFeedTag, [String: SellwildListingOrigin]) -> Void) {
        let code = partnerCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let codeOk = SellwildFeedSlices.isPubCode(code)
        let fallback = { (reason: String, url: String, ms: Int?) in
            self.reporter?.report(SellwildFailure(
                code: "feed.slice.missing", component: "feed",
                message: "slice not used (\(reason)); reader shown the feed file, tagged fallback",
                context: ["reason": reason, "file": SellwildJSValue.urlFileName(url), "ms": ms.map(String.init) ?? ""]))
            done(nil, SellwildFeedTag(swx: SellwildFeedSlices.experiment, swr: SellwildFeedSlices.fallbackArm,
                                      swv: "", swc: codeOk ? code : "", rv: nil), [:])
        }
        guard codeOk else { return fallback("no-code", feedUrl, nil) }
        let mUrl = SellwildFeedSlices.manifestUrl(feedUrl: feedUrl, pubCode: code)
        guard let manifestURL = URL(string: mUrl) else { return fallback("manifest", mUrl, nil) }

        fetcher.fetchJSON(manifestURL, timeout: sliceTimeout) { outcome, ms in
            self.queue.async {
                guard case .json(let manifest) = outcome else {
                    if case .timeout = outcome { return fallback("timeout", mUrl, ms) }
                    return fallback("manifest", mUrl, ms)
                }
                let ids = steps.pickSlices(key: SellwildFeedSlices.stepKey(pubCode: code),
                                           ids: SellwildFeedSlices.manifestSliceIds(manifest),
                                           readerId: self.uid, n: count, rng: self.rng)
                guard !ids.isEmpty else { return fallback("no-slices", mUrl, nil) }

                var replies = [(SellwildFetchOutcome, Int)?](repeating: nil, count: ids.count)
                let group = DispatchGroup()
                for (k, id) in ids.enumerated() {
                    guard let url = URL(string: SellwildFeedSlices.sliceUrl(feedUrl: feedUrl, id: id)) else { continue }
                    group.enter()
                    self.fetcher.fetchJSON(url, timeout: self.sliceTimeout) { outcome, ms in
                        self.queue.async {
                            replies[k] = (outcome, ms)
                            group.leave()
                        }
                    }
                }
                group.notify(queue: self.queue) {
                    let first = ids[0]
                    let sUrl = SellwildFeedSlices.sliceUrl(feedUrl: feedUrl, id: first)
                    guard let reply = replies[0] else { return fallback("fetch", sUrl, nil) }
                    guard case .json(let file) = reply.0 else {
                        if case .timeout = reply.0 { return fallback("timeout", sUrl, reply.1) }
                        return fallback("fetch", sUrl, reply.1)
                    }
                    guard let firstListings = SellwildAPIClient.feedFileListings(file) else {
                        return fallback("empty", sUrl, nil)
                    }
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
                    add(firstListings, first)
                    for k in 1..<ids.count {
                        if let list = replies[k]?.0.json.flatMap(SellwildAPIClient.feedFileListings) { add(list, ids[k]) }
                    }
                    let manifestRv = (manifest as? [String: Any])?["rv"] as? String
                    let fileRv = Self.feedConfig(file)?["rv"] as? String
                    done(listings, SellwildFeedTag(swx: SellwildFeedSlices.experiment, swr: first,
                                                   swv: manifestRv ?? fileRv ?? "", swc: code, rv: nil), origins)
                }
            }
        }
    }

    private static func feedConfig(_ json: Any?) -> [String: Any]? {
        guard let obj = json as? [String: Any] else { return nil }
        return ((obj["result"] as? [String: Any]) ?? obj)["config"] as? [String: Any]
    }

    // MARK: Local listings (sections 3 and 4)

    /// A local file's listings and the id their cards count for.
    private typealias LocalFile = (list: [SellwildListing]?, arm: String?)

    /// The sports listings, then the cars, each fetched beside the other and
    /// mixed in. Runs on `queue`.
    private func mixLocal(_ input: SellwildFeedLoad, config: SellwildConfig, remote: [String: Any]?, geoState: String?,
                          done: @escaping (SellwildFeedLoad) -> Void) {
        var load = input
        let steps = load.steps
        let group = DispatchGroup()

        var sports: LocalFile = (nil, nil)
        var sportsEveryN = 0
        if let integration = SellwildLocalizedListings.resolve(config: config) {
            sportsEveryN = SellwildStateSlices.everyNth(Double(integration.frequency))
            if sportsEveryN > 0, let state = SellwildLocalizedListings.resolveState(integration, geoState: geoState) {
                group.enter()
                sportsSide(integration, state: state, steps: steps, reads: { load.sliceReads[.local] = $0 }) { file in
                    sports = file
                    group.leave()
                }
            }
        }

        var cars: LocalFile = (nil, nil)
        let carsIntegration = SellwildStateSlices.localCarsIntegration(remote?["LOCAL_CAR_LANES"], rng: rng)
        if let carsIntegration, let state = SellwildLocalizedListings.normState(geoState) {
            group.enter()
            let more = carSide(carsIntegration, state: state, steps: steps, reads: { load.sliceReads[.cars] = $0 }) { file in
                cars = file
                group.leave()
            }
            load.houseCars = SellwildHouseCars(fetch: more)
        }

        group.notify(queue: queue) {
            let id = SellwildJSValue.listingId
            if let list = sports.list {
                let before = Set(load.listings.compactMap(id))
                load.listings = SellwildStateSlices.insertShuffled(load.listings, list, everyN: sportsEveryN, rng: self.rng, id: id)
                Self.noteInserted(&load, from: list, before: before, kind: .local, arm: sports.arm)
            }
            if let list = cars.list, let carsIntegration {
                let before = Set(load.listings.compactMap(id))
                load.listings = SellwildStateSlices.insertEveryNth(load.listings, list, everyN: SellwildStateSlices.everyNth(carsIntegration.frequency), id: id)
                Self.noteInserted(&load, from: list, before: before, kind: .cars, arm: cars.arm)
            }
            done(load)
        }
    }

    /// Mark the listings of `list` that the mix put in as local.
    private static func noteInserted(_ load: inout SellwildFeedLoad, from list: [SellwildListing], before: Set<String>,
                                     kind: SellwildLocalKind, arm: String?) {
        guard let arm else { return }
        let shown = Set(load.listings.compactMap(SellwildJSValue.listingId))
        for listing in list {
            guard let lid = SellwildJSValue.listingId(listing), !before.contains(lid), shown.contains(lid) else { continue }
            load.origins[lid] = .local(kind, arm)
        }
    }

    /// The reader's state's sports listings: the slice at the reader's place
    /// in the state's manifest; else the numbered file at their place (1 of
    /// 100); else the state file. Any other LOCALIZED_LISTINGS file: the
    /// state file only.
    private func sportsSide(_ integration: SellwildLocalizedListings.Integration, state: String, steps: SellwildSliceSteps,
                            reads: @escaping (String) -> Void, done: @escaping (LocalFile) -> Void) {
        let stateFile = {
            let slice = SellwildFeedSlices.rotationSlice(slices: integration.slices, readerId: self.uid, nowMs: self.nowMs(), rng: self.rng)
            let url = SellwildStateSlices.cacheUrl(baseUrl: integration.baseUrl, urlTemplate: integration.urlTemplate, state: state, slice: slice)
            self.fetchFile(url) { list in done((list, SellwildStateSlices.localFileId(state: state, slice: slice))) }
        }
        guard SellwildStateSlices.hasSportsSlices(urlTemplate: integration.urlTemplate) else { return stateFile() }
        let key = "\(SellwildStateSlices.sportsLane):\(state.lowercased())"
        let numbered = {
            let n = steps.pickNumberedFile(key: key, files: SellwildStateSlices.sportsFiles, readerId: self.uid,
                                           fileId: { SellwildStateSlices.localFileId(state: state, slice: $0) }, rng: self.rng)
            let url = SellwildStateSlices.cacheUrl(baseUrl: integration.baseUrl, urlTemplate: integration.urlTemplate, state: state, slice: n)
            self.fetchFile(url) { list in
                if let list, !list.isEmpty { done((list, SellwildStateSlices.localFileId(state: state, slice: n))) } else { stateFile() }
            }
        }
        sliceSide(kind: .local, lane: SellwildStateSlices.sportsLane, state: state, key: key, picks: 1, steps: steps,
                  manifestUrl: SellwildStateSlices.sportsManifestUrl(baseUrl: integration.baseUrl, urlTemplate: integration.urlTemplate, state: state),
                  sliceUrl: { SellwildStateSlices.sportsSliceUrl(baseUrl: integration.baseUrl, urlTemplate: integration.urlTemplate, id: $0) },
                  reads: reads, fallback: numbered, done: done)
    }

    /// The lane's cars in the reader's state: the slice at the reader's
    /// place in the lane's state manifest; else this hour's numbered file.
    /// Gives back the fetch of the house cards' extra files: the 2 slices
    /// picked after it, else the 2 numbered files after this hour's.
    private func carSide(_ cars: SellwildLocalCars, state: String, steps: SellwildSliceSteps,
                         reads: @escaping (String) -> Void,
                         done: @escaping (LocalFile) -> Void) -> (@escaping (SellwildHouseCars.Files) -> Void) -> Void {
        let slice = SellwildFeedSlices.rotationSlice(slices: cars.slices, readerId: uid, nowMs: nowMs(), rng: rng)
        let numbered = { (n: Int?, done: @escaping (LocalFile) -> Void) in
            guard let n else { return done((nil, nil)) }
            let url = SellwildStateSlices.cacheUrl(baseUrl: cars.baseUrl, urlTemplate: cars.urlTemplate, state: state, slice: n)
            self.fetchFile(url) { list in done((list, SellwildStateSlices.localCarsFileId(lane: cars.lane, state: state, slice: n))) }
        }
        let sliceUrl = { (id: String) in SellwildStateSlices.carSliceUrl(lane: cars.lane, id: id) }
        var picked: [String] = []
        sliceSide(kind: .cars, lane: cars.lane, state: state, key: "\(cars.lane):\(state.lowercased())",
                  picks: SellwildStateSlices.carSlicePicks, steps: steps,
                  manifestUrl: SellwildStateSlices.carManifestUrl(lane: cars.lane, state: state),
                  sliceUrl: sliceUrl, onPicks: { picked = $0 },
                  reads: reads, fallback: { numbered(slice, done) }, done: done)
        return { finish in
            self.queue.async {
                let next = SellwildHouseCarsPick.nextSlices(slice, slices: cars.slices, count: SellwildHouseCarsPick.extraFiles)
                let loads: [(@escaping (LocalFile) -> Void) -> Void] = picked.isEmpty
                    ? next.map { n in { numbered(n, $0) } }
                    : picked.dropFirst().enumerated().map { i, id in
                        { cb in
                            self.extraSlice(sliceUrl(id), id: id, lane: cars.lane,
                                            fallback: { numbered(i < next.count ? next[i] : nil, cb) }, done: cb)
                        }
                    }
                var files = [LocalFile?](repeating: nil, count: loads.count)
                let group = DispatchGroup()
                for (i, run) in loads.enumerated() {
                    group.enter()
                    run { file in
                        self.queue.async {
                            files[i] = file
                            group.leave()
                        }
                    }
                }
                group.notify(queue: self.queue) {
                    finish(files.compactMap { file in
                        guard let list = file?.list, let arm = file?.arm else { return nil }
                        return (list, arm)
                    })
                }
            }
        }
    }

    /// A house card's extra slice file, counted as its id; else `fallback`.
    /// Its read is not the load's (pf_cr). Runs on `queue`.
    private func extraSlice(_ url: String?, id: String, lane: String, fallback: @escaping () -> Void,
                            done: @escaping (LocalFile) -> Void) {
        guard let url, let u = URL(string: url) else { return fallback() }
        fetcher.fetchJSON(u, timeout: stateTimeout) { outcome, _ in
            self.queue.async {
                self.reportBroken(outcome, kind: .cars, lane: lane, stage: "file")
                guard let list = SellwildAPIClient.feedFileListings(outcome.json), !list.isEmpty else { return fallback() }
                done((list, id))
            }
        }
    }

    /// A state's slice: manifest, pick at the reader's place, slice file. Any
    /// miss notes why (`reads`) and runs `fallback`. Runs on `queue`.
    private func sliceSide(kind: SellwildLocalKind, lane: String, state: String, key: String, picks: Int,
                           steps: SellwildSliceSteps, manifestUrl: String?, sliceUrl: @escaping (String) -> String?,
                           onPicks: (([String]) -> Void)? = nil,
                           reads: @escaping (String) -> Void, fallback: @escaping () -> Void,
                           done: @escaping (LocalFile) -> Void) {
        guard let manifestUrl, let mURL = URL(string: manifestUrl) else {
            reads("mnone")
            return fallback()
        }
        fetcher.fetchJSON(mURL, timeout: stateTimeout) { outcome, _ in
            self.queue.async {
                if let why = SellwildStateSlices.readCode(outcome, stage: "m") {
                    self.reportBroken(outcome, kind: kind, lane: lane, stage: "manifest")
                    reads(why)
                    return fallback()
                }
                guard let ids = SellwildStateSlices.manifestSlices(outcome.json, lane: lane, state: state) else {
                    reads("mnone")
                    return fallback()
                }
                let picked = steps.pickSlices(key: key, ids: ids, readerId: self.uid, n: picks, rng: self.rng)
                onPicks?(picked)
                guard let id = picked.first, let s = sliceUrl(id), let sURL = URL(string: s) else { return fallback() }
                self.fetcher.fetchJSON(sURL, timeout: self.stateTimeout) { outcome, _ in
                    self.queue.async {
                        if let why = SellwildStateSlices.readCode(outcome, stage: "s") {
                            self.reportBroken(outcome, kind: kind, lane: lane, stage: "file")
                            reads(why)
                            return fallback()
                        }
                        guard let list = SellwildAPIClient.feedFileListings(outcome.json) else {
                            reads("sempty")
                            return fallback()
                        }
                        reads("ok")
                        done((list, id))
                    }
                }
            }
        }
    }

    /// A slice manifest or file of ours that answered wrong (an HTTP error
    /// other than 403 / 404, or a body that is not JSON) is reported.
    /// Missing, slow or unanswered is not: the reader gets a numbered file.
    private func reportBroken(_ outcome: SellwildFetchOutcome, kind: SellwildLocalKind, lane: String, stage: String) {
        switch outcome {
        case .http(let status) where status != 403 && status != 404:
            reporter?.report(SellwildFailure(
                code: "localized.slice.http", component: "localized",
                message: "\(lane) slice \(stage) broken; numbered file shown",
                context: ["kind": kind.rawValue, "stage": stage], httpStatus: status))
        case .bad:
            reporter?.report(SellwildFailure(
                code: "localized.slice.parse", component: "localized",
                message: "\(lane) slice \(stage) broken; numbered file shown",
                context: ["kind": kind.rawValue, "stage": stage]))
        default:
            break
        }
    }

    /// A numbered or state file's listings, or nil. A 403 / 404 (a state with
    /// no file) or a slow answer is a normal skip; no answer, another HTTP
    /// error, a body that is not JSON or JSON with no listings list is
    /// reported, as the web's readLocalizedListings. No answer, a 5xx or a
    /// body that is not JSON is tried once more first, skipping caches, as
    /// the web's fetchFeed (spec 8.1).
    private func fetchFile(_ url: String, done: @escaping ([SellwildListing]?) -> Void) {
        guard let u = URL(string: url) else { return done(nil) }
        fetcher.fetchJSON(u, timeout: fileTimeout, fresh: false) { first, _ in
            guard first.isRetryable else { return self.readFile(url, first, done: done) }
            self.queue.asyncAfter(deadline: .now() + self.fileRetryDelay) {
                self.fetcher.fetchJSON(u, timeout: self.fileTimeout, fresh: true) { second, _ in
                    self.readFile(url, second, done: done)
                }
            }
        }
    }

    /// A numbered or state file's outcome as listings, reporting a broken one.
    private func readFile(_ url: String, _ outcome: SellwildFetchOutcome, done: @escaping ([SellwildListing]?) -> Void) {
            self.queue.async {
                switch outcome {
                case .json(let json):
                    let obj = json as? [String: Any]
                    if ((obj?["result"] as? [String: Any]) ?? obj)?["rs"] is [Any] == false {
                        self.reporter?.report(SellwildFailure(
                            code: "localized.parse.invalid", component: "localized",
                            message: "localized JSON has no result.rs list",
                            context: ["file": SellwildJSValue.urlFileName(url)]))
                    }
                    done(SellwildAPIClient.feedFileListings(json))
                case .http(let status):
                    if status != 403 && status != 404 {
                        self.reporter?.report(SellwildFailure(
                            code: "localized.fetch.http", component: "localized",
                            message: "local listings file answered with an HTTP error; feed shown without it",
                            context: ["file": SellwildJSValue.urlFileName(url)], httpStatus: status))
                    }
                    done(nil)
                case .bad:
                    self.reporter?.report(SellwildFailure(
                        code: "localized.fetch.parse", component: "localized",
                        message: "local listings file is not JSON; feed shown without it",
                        context: ["file": SellwildJSValue.urlFileName(url)]))
                    done(nil)
                case .network:
                    self.reporter?.report(SellwildFailure(
                        code: "localized.fetch.network", component: "localized",
                        message: "local listings file did not answer; feed shown without it",
                        context: ["file": SellwildJSValue.urlFileName(url)]))
                    done(nil)
                case .timeout:
                    done(nil)
                }
            }
    }
}
