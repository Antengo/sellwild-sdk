// SellwildFeedLoader+Local.swift — the local files of a feed load: the
// reader's state's sports listings and the car lane's cars
// (spec/FEED-PARITY.md sections 3 and 4). `SellwildFeedRun` asks for both at
// once and mixes in the ones that come in time. Every miss is a feed without
// them; nothing here throws.

import Foundation

/// A local file's listings, ready to mix in.
struct SellwildLocalFile {
    var kind: SellwildLocalKind
    var list: [SellwildListing]
    /// The id its cards count for.
    var arm: String?
    /// One of them at every Nth place.
    var everyN: Int
}

/// What a load hears about one local file, on the loader's callback queue.
struct SellwildLocalReplies {
    /// Why the kind's slice was or was not shown (pf_cr / pf_lr). `settled` is
    /// false for one still on its way, with the code it has if it is given up.
    var read: (SellwildLocalKind, _ code: String, _ settled: Bool) -> Void
    /// The file, or nil when there is none; once.
    var done: (SellwildLocalKind, SellwildLocalFile?) -> Void
}

/// A local file's listings and the id their cards count for.
private typealias Answer = (list: [SellwildListing]?, arm: String?)

/// A picked slice and its file.
private struct SlicePick {
    let id: String
    let url: URL
    /// A light file: photo addresses, not the photos inside.
    let light: Bool
}

/// A state's slice lane: where its manifest and slices are, and how many to pick.
private struct SliceLane {
    let kind: SellwildLocalKind
    let lane: String
    let state: String
    let key: String
    let picks: Int
    let manifestUrl: String?
    /// The file of slice `id`, or its light file.
    let sliceUrl: (_ id: String, _ light: Bool) -> String?
}

/// The car lane's picks, for whoever waits on the manifest. The queue's.
private final class CarPicks {
    /// Nil until the manifest has answered.
    private var picks: [SlicePick]?
    private var waiting: [([SlicePick]) -> Void] = []

    func settle(_ picks: [SlicePick]) {
        self.picks = picks
        let ready = waiting
        waiting = []
        ready.forEach { $0(picks) }
    }

    func whenSettled(_ work: @escaping ([SlicePick]) -> Void) {
        if let picks { work(picks) } else { waiting.append(work) }
    }
}

/// One lane's reads, for one load.
private struct SliceRead {
    let requests: SellwildRequests
    let steps: SellwildSliceSteps
    let note: (_ code: String, _ settled: Bool) -> Void
}

extension SellwildFeedLoader {

    // MARK: Sports (section 4)

    /// Asks for the reader's state's sports listings: the slice at the
    /// reader's place in the state's manifest; else the numbered file at their
    /// place (1 of 100); else the state file. Any other LOCALIZED_LISTINGS
    /// file: the state file only.
    func askSports(_ integration: SellwildLocalizedListings.Integration, state: String, steps: SellwildSliceSteps,
                   requests: SellwildRequests, replies: SellwildLocalReplies) {
        let everyN = SellwildStateSlices.everyNth(Double(integration.frequency))
        let done = answer(.local, everyN: everyN, requests: requests, replies: replies)
        let read = reading(.local, steps: steps, requests: requests, replies: replies)
        queue.async { self.sportsSide(integration, state: state, read: read, done: done) }
    }

    private func sportsSide(_ integration: SellwildLocalizedListings.Integration, state: String,
                            read: SliceRead, done: @escaping (Answer) -> Void) {
        let base = integration.baseUrl
        let template = integration.urlTemplate
        let fileId = { (n: Int?) in SellwildStateSlices.localFileId(state: state, slice: n) }
        let stateFile = {
            let slice = SellwildFeedSlices.rotationSlice(slices: integration.slices, readerId: self.uid,
                                                         nowMs: self.nowMs(), rng: self.rng)
            let url = SellwildStateSlices.cacheUrl(baseUrl: base, urlTemplate: template, state: state, slice: slice)
            self.fetchFile(url, for: read.requests) { list in done((list, fileId(slice))) }
        }
        guard SellwildStateSlices.hasSportsSlices(urlTemplate: template) else { return stateFile() }
        let key = "\(SellwildStateSlices.sportsLane):\(state.lowercased())"
        let numbered = {
            let n = read.steps.pickNumberedFile(key: key, files: SellwildStateSlices.sportsFiles, readerId: self.uid,
                                                fileId: { fileId($0) }, rng: self.rng)
            let url = SellwildStateSlices.cacheUrl(baseUrl: base, urlTemplate: template, state: state, slice: n)
            self.fetchFile(url, for: read.requests) { list in
                if let list, !list.isEmpty { done((list, fileId(n))) } else { stateFile() }
            }
        }
        let lane = SliceLane(
            kind: .local, lane: SellwildStateSlices.sportsLane, state: state, key: key, picks: 1,
            manifestUrl: SellwildStateSlices.sportsManifestUrl(baseUrl: base, urlTemplate: template, state: state),
            sliceUrl: { id, _ in SellwildStateSlices.sportsSliceUrl(baseUrl: base, urlTemplate: template, id: id) })
        sliceSide(lane, read: read, fallback: numbered, done: done)
    }

    // MARK: Cars (section 3)

    /// Asks for the lane's cars in the reader's state: the slice at the
    /// reader's place in the lane's state manifest; else this hour's numbered
    /// file. Gives back the fetch of the house cards' extra files: the 2
    /// slices picked after it, else the 2 numbered files after this hour's.
    /// Those are not of `requests`: a house card may ask long after the mix.
    func askCars(_ cars: SellwildLocalCars, state: String, steps: SellwildSliceSteps, requests: SellwildRequests,
                 replies: SellwildLocalReplies) -> (@escaping (SellwildHouseCars.Files) -> Void) -> Void {
        let everyN = SellwildStateSlices.everyNth(cars.frequency)
        let done = answer(.cars, everyN: everyN, requests: requests, replies: replies)
        let read = reading(.cars, steps: steps, requests: requests, replies: replies)
        let slice = SellwildFeedSlices.rotationSlice(slices: cars.slices, readerId: uid, nowMs: nowMs(), rng: rng)
        let picks = CarPicks()
        let lane = SliceLane(
            kind: .cars, lane: cars.lane, state: state, key: "\(cars.lane):\(state.lowercased())",
            picks: SellwildStateSlices.carSlicePicks,
            manifestUrl: SellwildStateSlices.carManifestUrl(lane: cars.lane, state: state),
            sliceUrl: { id, light in
                light ? SellwildStateSlices.carSliceLightUrl(lane: cars.lane, id: id)
                    : SellwildStateSlices.carSliceUrl(lane: cars.lane, id: id)
            })
        queue.async {
            self.sliceSide(lane, read: read, onPicks: picks.settle, fallback: {
                self.numberedCars(cars, state: state, slice: slice, for: requests, done: done)
            }, done: done)
        }
        return { finish in
            self.queue.async {
                picks.whenSettled { self.extraCars(cars, state: state, slice: slice, picks: $0, finish: finish) }
            }
        }
    }

    /// The lane's numbered file `slice`. Cars have no file without a number.
    private func numberedCars(_ cars: SellwildLocalCars, state: String, slice: Int?, for requests: SellwildRequests,
                              done: @escaping (Answer) -> Void) {
        guard let slice else { return done((nil, nil)) }
        let url = SellwildStateSlices.cacheUrl(baseUrl: cars.baseUrl, urlTemplate: cars.urlTemplate,
                                               state: state, slice: slice)
        let arm = SellwildStateSlices.localCarsFileId(lane: cars.lane, state: state, slice: slice)
        fetchFile(url, for: requests) { list in done((list, arm)) }
    }

    /// The house cards' extra files, all at once, in file order. Each extra
    /// slice falls back to its numbered file.
    private func extraCars(_ cars: SellwildLocalCars, state: String, slice: Int?, picks: [SlicePick],
                           finish: @escaping (SellwildHouseCars.Files) -> Void) {
        let requests = SellwildRequests()
        let next = SellwildHouseCarsPick.nextSlices(slice, slices: cars.slices, count: SellwildHouseCarsPick.extraFiles)
        var files = [Answer?](repeating: nil, count: picks.isEmpty ? next.count : min(picks.count - 1, next.count))
        let group = DispatchGroup()
        for i in files.indices {
            group.enter()
            let done = { (file: Answer) in
                files[i] = file
                group.leave()
            }
            let numbered = { self.numberedCars(cars, state: state, slice: next[i], for: requests, done: done) }
            if picks.isEmpty {
                numbered()
            } else {
                extraSlice(picks[i + 1], lane: cars.lane, for: requests, fallback: numbered, done: done)
            }
        }
        group.notify(queue: queue) {
            finish(files.compactMap { file in
                guard let list = file?.list, let arm = file?.arm else { return nil }
                return (list, arm)
            })
        }
    }

    /// A house card's extra slice file, counted as its id; else `fallback`.
    /// Its read is not the load's (pf_cr).
    private func extraSlice(_ pick: SlicePick, lane: String, for requests: SellwildRequests,
                            fallback: @escaping () -> Void, done: @escaping (Answer) -> Void) {
        get(pick.url, for: requests, timeout: SellwildStateSlices.fetchTimeout) { outcome, _ in
            self.reportBroken(outcome, kind: .cars, lane: lane, stage: "file")
            guard let list = Self.listings(outcome.json, of: pick) else { return fallback() }
            done((list, pick.id))
        }
    }

    // MARK: A state's slice

    /// A state's slice: manifest, pick at the reader's place, slice file. Any
    /// miss notes why and runs `fallback`.
    private func sliceSide(_ lane: SliceLane, read: SliceRead, onPicks: (([SlicePick]) -> Void)? = nil,
                           fallback: @escaping () -> Void, done: @escaping (Answer) -> Void) {
        let miss = { (why: String) in
            read.note(why, true)
            fallback()
        }
        guard let mURL = lane.manifestUrl.flatMap({ URL(string: $0) }) else {
            onPicks?([])
            return miss("mnone")
        }
        read.note("mto", false)
        get(mURL, for: read.requests, timeout: SellwildStateSlices.fetchTimeout) { outcome, _ in
            if let why = SellwildStateSlices.readCode(outcome, stage: "m") {
                self.reportBroken(outcome, kind: lane.kind, lane: lane.lane, stage: "manifest")
                onPicks?([])
                return miss(why)
            }
            let light = SellwildStateSlices.bigSlices(outcome.json)
            // No slice for this lane and state (a picked id that makes no URL
            // is left out): the numbered file.
            let ids = SellwildStateSlices.manifestSlices(outcome.json, lane: lane.lane, state: lane.state) ?? []
            let picks = read.steps.pickSlices(key: lane.key, ids: ids, readerId: self.uid, n: lane.picks, rng: self.rng)
            let picked = picks.compactMap { id in
                lane.sliceUrl(id, light).flatMap { URL(string: $0) }.map { SlicePick(id: id, url: $0, light: light) }
            }
            onPicks?(picked)
            guard let first = picked.first else { return miss("mnone") }
            read.note("sto", false)
            self.get(first.url, for: read.requests, timeout: SellwildStateSlices.fetchTimeout) { outcome, _ in
                if let why = SellwildStateSlices.readCode(outcome, stage: "s") {
                    self.reportBroken(outcome, kind: lane.kind, lane: lane.lane, stage: "file")
                    return miss(why)
                }
                guard let list = Self.listings(outcome.json, of: first) else { return miss("sempty") }
                read.note("ok", true)
                done((list, first.id))
            }
        }
    }

    /// A slice file's listings, or nil when it has none.
    private static func listings(_ json: Any?, of pick: SlicePick) -> [SellwildListing]? {
        SellwildAPIClient.feedFileListings(json, photoUrl: pick.light ? SellwildStateSlices.photoOnCdn : nil)
    }

    // MARK: Replies

    private func answer(_ kind: SellwildLocalKind, everyN: Int, requests: SellwildRequests,
                        replies: SellwildLocalReplies) -> (Answer) -> Void {
        { file in
            self.callbackQueue.async {
                guard !requests.isCancelled else { return }
                replies.done(kind, file.list.map {
                    SellwildLocalFile(kind: kind, list: $0, arm: file.arm, everyN: everyN)
                })
            }
        }
    }

    private func reading(_ kind: SellwildLocalKind, steps: SellwildSliceSteps, requests: SellwildRequests,
                         replies: SellwildLocalReplies) -> SliceRead {
        SliceRead(requests: requests, steps: steps) { code, settled in
            self.callbackQueue.async {
                if !requests.isCancelled { replies.read(kind, code, settled) }
            }
        }
    }

    // MARK: Files

    /// A slice manifest or file of ours that answered wrong (an HTTP error
    /// other than 403 / 404, or a body that is not JSON) is reported.
    /// Missing, slow or unanswered is not: the reader gets a numbered file.
    private func reportBroken(_ outcome: SellwildFetchOutcome, kind: SellwildLocalKind, lane: String, stage: String) {
        switch outcome {
        case .http(let status) where status != 403 && status != 404:
            reporter?.report(SellwildFailure(
                code: .localizedSliceHttp, component: .localized,
                message: "\(lane) slice \(stage) broken; numbered file shown",
                context: ["kind": kind.rawValue, "stage": stage], httpStatus: status))
        case .bad:
            reporter?.report(SellwildFailure(
                code: .localizedSliceParse, component: .localized,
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
    private func fetchFile(_ url: String, for requests: SellwildRequests,
                           done: @escaping ([SellwildListing]?) -> Void) {
        guard let u = URL(string: url) else { return done(nil) }
        let timeout = SellwildStateSlices.fileTimeout
        get(u, for: requests, timeout: timeout) { first, _ in
            guard first.isRetryable else { return done(self.readFile(url, first)) }
            self.queue.asyncAfter(deadline: .now() + self.fileRetryDelay) {
                self.get(u, for: requests, timeout: timeout, fresh: true) { second, _ in
                    done(self.readFile(url, second))
                }
            }
        }
    }

    /// A numbered or state file's outcome as listings, reporting a broken one.
    private func readFile(_ url: String, _ outcome: SellwildFetchOutcome) -> [SellwildListing]? {
        let file = ["file": SellwildJSValue.urlFileName(url)]
        switch outcome {
        case .json(let json):
            if SellwildAPIClient.feedFileResult(json)?["rs"] is [Any] == false {
                reporter?.report(SellwildFailure(
                    code: .localizedParseInvalid, component: .localized,
                    message: "localized JSON has no result.rs list", context: file))
            }
            return SellwildAPIClient.feedFileListings(json)
        case .http(let status) where status != 403 && status != 404:
            reporter?.report(SellwildFailure(
                code: .localizedFetchHttp, component: .localized,
                message: "local listings file answered with an HTTP error; feed shown without it",
                context: file, httpStatus: status))
        case .bad:
            reporter?.report(SellwildFailure(
                code: .localizedFetchParse, component: .localized,
                message: "local listings file is not JSON; feed shown without it", context: file))
        case .network:
            reporter?.report(SellwildFailure(
                code: .localizedFetchNetwork, component: .localized,
                message: "local listings file did not answer; feed shown without it", context: file))
        case .http, .timeout:
            break
        }
        return nil
    }
}
