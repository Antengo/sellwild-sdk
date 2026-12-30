// SellwildFeedLoader+Local.swift — the local listings of a feed load: the
// reader's state's sports listings and the car lane's cars, each fetched
// beside the other and mixed in (spec/FEED-PARITY.md sections 3 and 4).
// Every miss fails open to the feed it was given; nothing here throws.

import Foundation

// MARK: - Local listings (sections 3 and 4)

/// A local file's listings and the id their cards count for.
private typealias LocalFile = (list: [SellwildListing]?, arm: String?)

/// A picked slice and its file.
private struct SlicePick {
    let id: String
    let url: URL
}

/// A state's slice lane: where its manifest and slices are, and how many to pick.
private struct SliceLane {
    let kind: SellwildLocalKind
    let lane: String
    let state: String
    let key: String
    let picks: Int
    let manifestUrl: String?
    let sliceUrl: (String) -> String?
}

extension SellwildFeedLoader {

    /// The sports listings, then the cars, each fetched beside the other and
    /// mixed in below `top`, the listings the reader has already seen (asked
    /// for when every file has answered). Runs on `queue`; `top` and `done`
    /// on the callback queue.
    func mixLocal(_ input: SellwildFeedLoad, config: SellwildConfig, geoState: String?,
                  top: @escaping () -> [SellwildListing], done: @escaping (SellwildFeedLoad) -> Void) {
        var load = input
        let steps = load.steps
        let group = DispatchGroup()

        var sports: LocalFile = (nil, nil)
        var sportsEveryN = 0
        if let integration = SellwildLocalizedListings.resolve(config: config) {
            sportsEveryN = SellwildStateSlices.everyNth(Double(integration.frequency))
            if sportsEveryN > 0, let state = SellwildLocalizedListings.resolveState(integration, geoState: geoState) {
                group.enter()
                sportsSide(integration, state: state, steps: steps, reads: { load.sliceReads[.local] = $0 },
                           done: { file in
                               sports = file
                               group.leave()
                           })
            }
        }

        var cars: LocalFile = (nil, nil)
        let lanes = config.remoteValues?["LOCAL_CAR_LANES"]
        let carsIntegration = SellwildStateSlices.localCarsIntegration(lanes, rng: rng)
        if let carsIntegration, let state = SellwildLocalizedListings.normState(geoState) {
            group.enter()
            let more = carSide(carsIntegration, state: state, steps: steps, reads: { load.sliceReads[.cars] = $0 },
                               done: { file in
                                   cars = file
                                   group.leave()
                               })
            load.houseCars = SellwildHouseCars(fetch: more)
        }

        group.notify(queue: callbackQueue) {
            let id = SellwildJSValue.listingId
            let top = top()
            Self.keep(top, in: &load)
            if let list = sports.list {
                let before = Set(load.listings.compactMap(id))
                load.listings = SellwildStateSlices.insertShuffled(load.listings, list, everyN: sportsEveryN,
                                                                   kept: top.count, rng: self.rng, id: id)
                Self.noteInserted(&load, from: list, before: before, kind: .local, arm: sports.arm)
            }
            if let list = cars.list, let carsIntegration {
                let before = Set(load.listings.compactMap(id))
                let everyN = SellwildStateSlices.everyNth(carsIntegration.frequency)
                load.listings = SellwildStateSlices.insertEveryNth(load.listings, list, everyN: everyN,
                                                                   kept: top.count, id: id)
                Self.noteInserted(&load, from: list, before: before, kind: .cars, arm: cars.arm)
            }
            done(load)
        }
    }

    /// Slices take the feed file's place below `top`, what the reader saw of
    /// it. Without slices the feed file is still there, `top` first.
    private static func keep(_ top: [SellwildListing], in load: inout SellwildFeedLoad) {
        guard !top.isEmpty, !load.origins.isEmpty else { return }
        let seen = Set(top.compactMap(SellwildJSValue.listingId))
        load.listings = top + load.listings.filter { !seen.contains($0.id) }
        load.origins = load.origins.filter { !seen.contains($0.key) }
    }

    /// Mark the listings of `list` that the mix put in as local.
    private static func noteInserted(_ load: inout SellwildFeedLoad, from list: [SellwildListing], before: Set<String>,
                                     kind: SellwildLocalKind, arm: String?) {
        guard let arm else { return }
        let shown = Set(load.listings.compactMap(SellwildJSValue.listingId))
        for listing in list {
            guard let lid = SellwildJSValue.listingId(listing), !before.contains(lid), shown.contains(lid) else {
                continue
            }
            load.origins[lid] = .local(kind, arm)
        }
    }

    /// The reader's state's sports listings: the slice at the reader's place
    /// in the state's manifest; else the numbered file at their place (1 of
    /// 100); else the state file. Any other LOCALIZED_LISTINGS file: the
    /// state file only.
    private func sportsSide(_ integration: SellwildLocalizedListings.Integration, state: String,
                            steps: SellwildSliceSteps, reads: @escaping (String) -> Void,
                            done: @escaping (LocalFile) -> Void) {
        let base = integration.baseUrl
        let template = integration.urlTemplate
        let fileId = { (n: Int?) in SellwildStateSlices.localFileId(state: state, slice: n) }
        let stateFile = {
            let slice = SellwildFeedSlices.rotationSlice(slices: integration.slices, readerId: self.uid,
                                                         nowMs: self.nowMs(), rng: self.rng)
            let url = SellwildStateSlices.cacheUrl(baseUrl: base, urlTemplate: template, state: state, slice: slice)
            self.fetchFile(url) { list in done((list, fileId(slice))) }
        }
        guard SellwildStateSlices.hasSportsSlices(urlTemplate: template) else { return stateFile() }
        let key = "\(SellwildStateSlices.sportsLane):\(state.lowercased())"
        let numbered = {
            let n = steps.pickNumberedFile(key: key, files: SellwildStateSlices.sportsFiles, readerId: self.uid,
                                           fileId: { fileId($0) }, rng: self.rng)
            let url = SellwildStateSlices.cacheUrl(baseUrl: base, urlTemplate: template, state: state, slice: n)
            self.fetchFile(url) { list in
                if let list, !list.isEmpty { done((list, fileId(n))) } else { stateFile() }
            }
        }
        let lane = SliceLane(
            kind: .local, lane: SellwildStateSlices.sportsLane, state: state, key: key, picks: 1,
            manifestUrl: SellwildStateSlices.sportsManifestUrl(baseUrl: base, urlTemplate: template, state: state),
            sliceUrl: { SellwildStateSlices.sportsSliceUrl(baseUrl: base, urlTemplate: template, id: $0) })
        sliceSide(lane, steps: steps, reads: reads, fallback: numbered, done: done)
    }

    /// The lane's cars in the reader's state: the slice at the reader's
    /// place in the lane's state manifest; else this hour's numbered file.
    /// Gives back the fetch of the house cards' extra files: the 2 slices
    /// picked after it, else the 2 numbered files after this hour's.
    private func carSide(_ cars: SellwildLocalCars, state: String, steps: SellwildSliceSteps,
                         reads: @escaping (String) -> Void,
                         done: @escaping (LocalFile) -> Void) -> (@escaping (SellwildHouseCars.Files) -> Void) -> Void {
        let slice = SellwildFeedSlices.rotationSlice(slices: cars.slices, readerId: uid, nowMs: nowMs(), rng: rng)
        // No number (no rotation): the state file.
        let numbered = { (n: Int?, done: @escaping (LocalFile) -> Void) in
            let url = SellwildStateSlices.cacheUrl(baseUrl: cars.baseUrl, urlTemplate: cars.urlTemplate,
                                                   state: state, slice: n)
            let arm = SellwildStateSlices.localCarsFileId(lane: cars.lane, state: state, slice: n)
            self.fetchFile(url) { list in done((list, arm)) }
        }
        let sliceUrl = { (id: String) in SellwildStateSlices.carSliceUrl(lane: cars.lane, id: id) }
        var picked: [SlicePick] = []
        let lane = SliceLane(
            kind: .cars, lane: cars.lane, state: state, key: "\(cars.lane):\(state.lowercased())",
            picks: SellwildStateSlices.carSlicePicks,
            manifestUrl: SellwildStateSlices.carManifestUrl(lane: cars.lane, state: state), sliceUrl: sliceUrl)
        sliceSide(lane, steps: steps, onPicks: { picked = $0 }, reads: reads,
                  fallback: { numbered(slice, done) }, done: done)
        return { finish in
            self.queue.async {
                let next = SellwildHouseCarsPick.nextSlices(slice, slices: cars.slices,
                                                            count: SellwildHouseCarsPick.extraFiles)
                // Each extra slice falls back to its numbered file.
                let loads: [(@escaping (LocalFile) -> Void) -> Void] = picked.isEmpty
                    ? next.map { n in { numbered(n, $0) } }
                    : zip(picked.dropFirst(), next).map { pick, n in
                        { cb in
                            self.extraSlice(pick, lane: cars.lane, fallback: { numbered(n, cb) }, done: cb)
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
    private func extraSlice(_ pick: SlicePick, lane: String, fallback: @escaping () -> Void,
                            done: @escaping (LocalFile) -> Void) {
        fetcher.fetchJSON(pick.url, timeout: stateTimeout) { outcome, _ in
            self.queue.async {
                self.reportBroken(outcome, kind: .cars, lane: lane, stage: "file")
                guard let list = SellwildAPIClient.feedFileListings(outcome.json), !list.isEmpty else {
                    return fallback()
                }
                done((list, pick.id))
            }
        }
    }

    /// A state's slice: manifest, pick at the reader's place, slice file. Any
    /// miss notes why (`reads`) and runs `fallback`. Runs on `queue`.
    private func sliceSide(_ lane: SliceLane, steps: SellwildSliceSteps, onPicks: (([SlicePick]) -> Void)? = nil,
                           reads: @escaping (String) -> Void, fallback: @escaping () -> Void,
                           done: @escaping (LocalFile) -> Void) {
        let kind = lane.kind
        guard let manifestUrl = lane.manifestUrl, let mURL = URL(string: manifestUrl) else {
            reads("mnone")
            return fallback()
        }
        fetcher.fetchJSON(mURL, timeout: stateTimeout) { outcome, _ in
            self.queue.async {
                if let why = SellwildStateSlices.readCode(outcome, stage: "m") {
                    self.reportBroken(outcome, kind: kind, lane: lane.lane, stage: "manifest")
                    reads(why)
                    return fallback()
                }
                // No slice for this lane and state (a picked id that makes
                // no URL is left out): the numbered file.
                let ids = SellwildStateSlices.manifestSlices(outcome.json, lane: lane.lane, state: lane.state) ?? []
                let picked = steps.pickSlices(key: lane.key, ids: ids, readerId: self.uid, n: lane.picks, rng: self.rng)
                    .compactMap { id in
                        lane.sliceUrl(id).flatMap { URL(string: $0) }.map { SlicePick(id: id, url: $0) }
                    }
                onPicks?(picked)
                guard let first = picked.first else {
                    reads("mnone")
                    return fallback()
                }
                self.fetcher.fetchJSON(first.url, timeout: self.stateTimeout) { outcome, _ in
                    self.queue.async {
                        if let why = SellwildStateSlices.readCode(outcome, stage: "s") {
                            self.reportBroken(outcome, kind: kind, lane: lane.lane, stage: "file")
                            reads(why)
                            return fallback()
                        }
                        guard let list = SellwildAPIClient.feedFileListings(outcome.json) else {
                            reads("sempty")
                            return fallback()
                        }
                        reads("ok")
                        done((list, first.id))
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
    private func readFile(_ url: String, _ outcome: SellwildFetchOutcome,
                          done: @escaping ([SellwildListing]?) -> Void) {
            self.queue.async {
                switch outcome {
                case .json(let json):
                    if SellwildAPIClient.feedFileResult(json)?["rs"] is [Any] == false {
                        self.reporter?.report(SellwildFailure(
                            code: .localizedParseInvalid, component: .localized,
                            message: "localized JSON has no result.rs list",
                            context: ["file": SellwildJSValue.urlFileName(url)]))
                    }
                    done(SellwildAPIClient.feedFileListings(json))
                case .http(let status):
                    if status != 403 && status != 404 {
                        self.reporter?.report(SellwildFailure(
                            code: .localizedFetchHttp, component: .localized,
                            message: "local listings file answered with an HTTP error; feed shown without it",
                            context: ["file": SellwildJSValue.urlFileName(url)], httpStatus: status))
                    }
                    done(nil)
                case .bad:
                    self.reporter?.report(SellwildFailure(
                        code: .localizedFetchParse, component: .localized,
                        message: "local listings file is not JSON; feed shown without it",
                        context: ["file": SellwildJSValue.urlFileName(url)]))
                    done(nil)
                case .network:
                    self.reporter?.report(SellwildFailure(
                        code: .localizedFetchNetwork, component: .localized,
                        message: "local listings file did not answer; feed shown without it",
                        context: ["file": SellwildJSValue.urlFileName(url)]))
                    done(nil)
                case .timeout:
                    done(nil)
                }
            }
    }
}
