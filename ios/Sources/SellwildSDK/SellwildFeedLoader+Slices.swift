// SellwildFeedLoader+Slices.swift — one load's feed slices: the pub's
// manifest, the reader's next slices of it, and the feed they make
// (spec/FEED-PARITY.md section 2, the web's readSlices).

import Foundation

/// What a load hears about its slices, in this order.
enum SellwildSlicesNews {
    /// The manifest answered: the reader's state may be known now.
    case replied
    /// The first slice is in, extras are still on their way.
    case first
    /// The slices as one feed. Nothing after this one.
    case feed(listings: [SellwildListing], origins: [String: SellwildListingOrigin], tag: SellwildFeedTag)
    /// The feed file is shown instead. Reported already. Nothing after this one.
    case missed(SellwildSliceMissReason)
}

/// Asks for a load's slices. Its state is the loader's queue's.
final class SellwildSlicesAsk: SellwildScheduled {

    private struct Pick {
        let url: URL
        var file: SellwildFeedSlices.SliceFile<SellwildListing>
        var reply: (outcome: SellwildFetchOutcome, ms: Int)?
    }

    private let loader: SellwildFeedLoader
    private let feedUrl: String
    private let code: String
    private let count: Int
    private let steps: SellwildSliceSteps
    private let requests = SellwildRequests()
    private let news: (SellwildSlicesNews) -> Void

    /// The manifest's.
    private var rv: String?
    private var picks: [Pick] = []
    /// The extras have had their time.
    private var extrasLate = false
    private var ended = false

    /// `news` runs on the loader's callback queue. Nil for a partner code that
    /// can name no file.
    init?(loader: SellwildFeedLoader, config: SellwildConfig, steps: SellwildSliceSteps,
          news: @escaping (SellwildSlicesNews) -> Void) {
        code = Self.pubCode(config)
        guard SellwildFeedSlices.isPubCode(code) else { return nil }
        self.loader = loader
        feedUrl = config.effectiveListingsUrl
        count = SellwildFeedSlices.sliceCountOf(config.remoteValues?["SLICE_COUNT"])
        self.steps = steps
        self.news = news
    }

    /// The partner code as the slice files name it.
    static func pubCode(_ config: SellwildConfig) -> String {
        config.partnerCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func start() {
        loader.queue.async { self.askManifest() }
    }

    /// The extras have had their time: the ones not here are left out, now or
    /// when the first slice comes.
    func stopWaitingForExtras() {
        loader.queue.async {
            self.extrasLate = true
            self.join()
        }
    }

    func cancel() { requests.cancel() }

    // MARK: On the loader's queue

    private func askManifest() {
        let text = SellwildFeedSlices.manifestUrl(feedUrl: feedUrl, pubCode: code)
        guard let url = URL(string: text) else { return miss(.manifest, text) }
        get(url, onResponse: loader.onManifestReply) { outcome, ms in
            self.tell(.replied)
            guard case .json(let manifest) = outcome else { return self.miss(.manifest, text, ms) }
            self.rv = (manifest as? [String: Any])?["rv"] as? String
            let ids = self.steps.pickSlices(key: SellwildFeedSlices.stepKey(pubCode: self.code),
                                            ids: SellwildFeedSlices.manifestSliceIds(manifest),
                                            readerId: self.loader.uid, n: self.count, rng: self.loader.rng)
            // A picked id whose file is not a URL is left out.
            self.picks = ids.compactMap { id in
                URL(string: SellwildFeedSlices.sliceUrl(feedUrl: self.feedUrl, id: id))
                    .map { Pick(url: $0, file: .init(id: id)) }
            }
            guard !self.picks.isEmpty else { return self.miss(.noSlices, text) }
            for (i, pick) in self.picks.enumerated() {
                self.get(pick.url) { outcome, ms in
                    let config = SellwildAPIClient.feedFileResult(outcome.json)?["config"] as? [String: Any]
                    self.picks[i].reply = (outcome, ms)
                    self.picks[i].file.listings = SellwildAPIClient.feedFileListings(outcome.json)
                    self.picks[i].file.rv = config?["rv"] as? String
                    self.join()
                }
            }
        }
    }

    /// GET a manifest or slice. One that got no answer, or whose body was cut
    /// off, is asked once more at once, past any cache (spec 2.8): the first
    /// request of a load is the one that meets a connection that died while
    /// the phone slept.
    private func get(_ url: URL, onResponse: ((HTTPURLResponse) -> Void)? = nil, done: @escaping SellwildFetchDone) {
        let timeout = SellwildFeedSlices.fetchTimeout
        loader.get(url, for: requests, timeout: timeout, onResponse: onResponse) { first, ms in
            guard first.isUnanswered else { return done(first, ms) }
            self.loader.get(url, for: self.requests, timeout: timeout, fresh: true, onResponse: onResponse) {
                done($0, ms + $1)
            }
        }
    }

    /// Answers once the first slice is in and the extras are too, or are late.
    private func join() {
        guard !ended, let first = picks.first, let reply = first.reply else { return }
        guard case .json = reply.outcome else { return miss(.fetch, first.url.absoluteString, reply.ms) }
        guard first.file.listings != nil else { return miss(.empty, first.url.absoluteString) }
        guard extrasLate || picks.allSatisfy({ $0.reply != nil }) else { return tell(.first) }
        let joined = SellwildFeedSlices.joinSlices(picks.map(\.file), rv: rv, code: code, id: SellwildJSValue.listingId)
        end(.feed(listings: joined.listings, origins: joined.origins.mapValues(SellwildListingOrigin.slice),
                  tag: joined.tag))
    }

    private func miss(_ reason: SellwildSliceMissReason, _ url: String, _ ms: Int? = nil) {
        Self.report(reason, url, ms, to: loader.reporter)
        end(.missed(reason))
    }

    /// A slices reader is shown the feed file, and why.
    static func report(_ reason: SellwildSliceMissReason, _ url: String, _ ms: Int? = nil,
                       to reporter: SellwildFailureReporting?) {
        reporter?.report(SellwildFailure(
            code: .feedSliceMissing, component: .feed,
            message: "slice not used (\(reason.rawValue)); reader shown the feed file, tagged fallback",
            context: ["reason": reason.rawValue, "file": SellwildJSValue.urlFileName(url),
                      "ms": ms.map(String.init) ?? ""]))
    }

    private func end(_ last: SellwildSlicesNews) {
        ended = true
        // Extras still on their way are not used.
        requests.cancel()
        tell(last)
    }

    private func tell(_ it: SellwildSlicesNews) {
        loader.callbackQueue.async { self.news(it) }
    }
}
