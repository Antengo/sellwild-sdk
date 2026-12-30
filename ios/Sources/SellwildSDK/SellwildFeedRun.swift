// SellwildFeedRun.swift — one feed load, step by step, so a slow or dead host
// never holds the ads back (spec/FEED-PARITY.md sections 2.7 and 8.3, the
// web's slicesOrFeed):
//   1. Ask for the slices, or for the feed file when the reader has none.
//      Ask for the sports and cars as soon as the reader's state is known.
//   2. The slices missed, or 1500 ms went by: ask for the feed file too, and
//      let the ads be drawn alone.
//   3. The slices are shown whenever they come first. The feed file is shown
//      when they missed, or from 3000 ms on. The other one is then dropped.
//   4. The sports and cars that answer within 2000 ms of the cards are mixed
//      in, once. A later one is left out.
// It holds no view: it says what to draw. Main thread only.

import Foundation

final class SellwildFeedRun {

    /// With no cards by now, the ads are drawn alone.
    static let adsAloneAfter: TimeInterval = 1.5
    /// How long the cards on screen wait for the local files, all together.
    static let localWait: TimeInterval = 2

    /// Asks for the feed file: whether its first try missed, then its answer.
    typealias AskFeed = (_ firstMiss: @escaping () -> Void,
                         _ done: @escaping (Result<SellwildListingsResponse, Error>) -> Void) -> SellwildScheduled

    /// What the feed does at each step. None is called after `cancel()`.
    struct Draws {
        /// No cards yet: the ad rows can go up alone. Can be called again.
        var adsAlone: () -> Void
        /// The cards are in. Once.
        var cards: (SellwildFeedLoad) -> Void
        /// Local files came for the cards on screen. Once at most, after `cards`.
        var mix: ([SellwildLocalFile]) -> Void
        /// Why a kind's slice was or was not shown, when known after `cards`.
        var read: (SellwildLocalKind, String) -> Void
        /// Neither the slices nor the feed file came. In place of `cards`.
        var failed: (Error) -> Void
    }

    private let config: SellwildConfig
    private let loader: SellwildFeedLoader
    private let scheduler: SellwildScheduler
    private let askFeed: AskFeed
    private let geoState: () -> String?
    private let draws: Draws
    private let steps: SellwildSliceSteps

    /// The load was shown, failed or was cancelled: nothing more is drawn first.
    private var settled = false
    private var cancelled = false

    private var slices: SellwildSlicesAsk?
    /// The first slice is in: the slices will be shown, whatever its extras do.
    private var firstIsIn = false
    /// Why the slices are not shown; nil while they are awaited, or never were.
    private var miss: SellwildSliceMissReason?
    private var feed: SellwildScheduled?
    private var feedAnswer: Result<SellwildListingsResponse, Error>?
    /// The slices have had their time.
    private var late = false
    private var timers: [SellwildScheduled] = []

    private let sports: SellwildLocalizedListings.Integration?
    private let cars: SellwildLocalCars?
    private let local = SellwildRequests()
    /// The local kinds not asked for yet: the reader's state is not known.
    private var toAsk: Set<SellwildLocalKind>
    private var awaited: Set<SellwildLocalKind> = []
    private var files: [SellwildLocalFile] = []
    private var reads: [SellwildLocalKind: (code: String, settled: Bool)] = [:]
    private var houseCars: SellwildHouseCars?

    init(config: SellwildConfig, loader: SellwildFeedLoader, scheduler: SellwildScheduler,
         geoState: @escaping () -> String?, askFeed: @escaping AskFeed, draws: Draws) {
        self.config = config
        self.loader = loader
        self.scheduler = scheduler
        self.geoState = geoState
        self.askFeed = askFeed
        self.draws = draws
        steps = SellwildSliceSteps(store: loader.store, reporter: loader.reporter)
        let sports = SellwildLocalizedListings.resolve(config: config)
        let everyN = sports.map { SellwildStateSlices.everyNth(Double($0.frequency)) } ?? 0
        self.sports = everyN > 0 ? sports : nil
        cars = SellwildStateSlices.localCarsIntegration(config.remoteValues?["LOCAL_CAR_LANES"], rng: loader.rng)
        toAsk = Set([self.sports.map { _ in .local }, cars.map { _ in .cars }].compactMap { $0 })
    }

    func start() {
        askLocal()
        startCards()
        guard !settled else { return }
        after(Self.adsAloneAfter) { $0.draws.adsAlone() }
    }

    /// Drop the load: nothing more is drawn and no answer is waited for.
    func cancel() {
        cancelled = true
        settle()
        local.cancel()
    }

    private func after(_ wait: TimeInterval, _ work: @escaping (SellwildFeedRun) -> Void) {
        timers.append(scheduler.schedule(after: wait) { [weak self] in self.map(work) })
    }

    // MARK: The cards

    private func startCards() {
        guard loader.readsSlices(config.remoteValues) else { return askForFeed() }
        slices = SellwildSlicesAsk(loader: loader, config: config, steps: steps) { [weak self] in self?.heard($0) }
        guard let slices else {
            miss = .noCode
            SellwildSlicesAsk.report(.noCode, config.effectiveListingsUrl, to: loader.reporter)
            return askForFeed()
        }
        slices.start()
        after(SellwildFeedSlices.backupAfter) { run in
            if !run.firstIsIn { run.askForFeed() }
        }
        after(SellwildFeedSlices.waitAtMost) { run in
            run.late = true
            run.slices?.stopWaitingForExtras()
            run.showFeed()
        }
    }

    private func heard(_ news: SellwildSlicesNews) {
        guard !settled else { return }
        switch news {
        case .replied:
            askLocal()
        case .first:
            firstIsIn = true
        case .feed(let listings, let origins, let tag):
            show(SellwildFeedLoad(listings: listings, tag: tag, feedUrl: config.effectiveListingsUrl,
                                  origins: origins, steps: steps))
        case .missed(let reason):
            miss = reason
            draws.adsAlone()
            askForFeed()
            showFeed()
        }
    }

    /// Asks for the feed file, once.
    private func askForFeed() {
        guard !settled, feed == nil else { return }
        // It can answer before it returns (from its cache).
        let asked = SellwildRequests()
        feed = asked
        asked.add(askFeed({ [weak self] in
            guard let self, !self.settled else { return }
            self.draws.adsAlone()
        }, { [weak self] answer in
            guard let self, !self.settled else { return }
            self.feedAnswer = answer
            self.askLocal()
            self.showFeed()
        }))
    }

    /// Shows the feed file if it is in and its turn has come. One that failed
    /// is no reason to stop waiting for the slices.
    private func showFeed() {
        guard !settled, !firstIsIn, let feedAnswer else { return }
        let waits = slices != nil && miss == nil
        switch feedAnswer {
        case .success(let response) where !waits || late:
            let tag: SellwildFeedTag
            if waits || miss != nil {
                tag = .fallback(code: SellwildSlicesAsk.pubCode(config), reason: miss ?? .timeout)
            } else {
                tag = .base(rv: response.config["rv"] as? String)
            }
            show(SellwildFeedLoad(listings: response.listings, tag: tag, feedUrl: config.effectiveListingsUrl,
                                  steps: steps))
        case .failure(let error) where !waits:
            settle()
            local.cancel()
            draws.failed(error)
        default:
            break
        }
    }

    /// Nothing else is shown first: the requests that lost and the timers end.
    private func settle() {
        settled = true
        slices?.cancel()
        feed?.cancel()
        timers.forEach { $0.cancel() }
        timers = []
    }

    private func show(_ cards: SellwildFeedLoad) {
        settle()
        askLocal()
        var load = cards
        load.houseCars = houseCars
        // Files that are here already go up with the cards, in one draw.
        let whole = awaited.isEmpty
        if whole {
            load.mix(files, kept: 0, rng: loader.rng)
            files = []
        }
        for (kind, read) in reads where read.settled { load.sliceReads[kind] = read.code }
        draws.cards(load)
        guard !whole, !cancelled else { return }
        after(Self.localWait) { $0.mix() }
    }

    // MARK: The local files

    /// Asks for the sports and cars beside whatever else is asked for, as soon
    /// as the reader's state is known: at the start, or from the reply that
    /// names it.
    private func askLocal() {
        guard !toAsk.isEmpty else { return }
        let geo = geoState()
        let replies = SellwildLocalReplies(read: { [weak self] in self?.noteRead($0, $1, settled: $2) },
                                           done: { [weak self] in self?.localAnswered($0, $1) })
        if toAsk.contains(.local), let sports,
           let state = SellwildLocalizedListings.resolveState(sports, geoState: geo) {
            asked(.local)
            loader.askSports(sports, state: state, steps: steps, requests: local, replies: replies)
        }
        if toAsk.contains(.cars), let cars, let state = SellwildLocalizedListings.normState(geo) {
            asked(.cars)
            let more = loader.askCars(cars, state: state, steps: steps, requests: local, replies: replies)
            houseCars = SellwildHouseCars(scheduler: scheduler, fetch: more)
        }
    }

    private func asked(_ kind: SellwildLocalKind) {
        toAsk.remove(kind)
        awaited.insert(kind)
    }

    private func noteRead(_ kind: SellwildLocalKind, _ code: String, settled read: Bool) {
        reads[kind] = (code, read)
        // Before the cards are up, `show` hands it on.
        if read, settled { draws.read(kind, code) }
    }

    private func localAnswered(_ kind: SellwildLocalKind, _ file: SellwildLocalFile?) {
        awaited.remove(kind)
        if let file { files.append(file) }
        if settled, awaited.isEmpty { mix() }
    }

    /// The local files' time is up, or all of them are in: mix in the ones
    /// that are here. One still on its way is dropped.
    private func mix() {
        timers.forEach { $0.cancel() }
        timers = []
        local.cancel()
        for kind in awaited {
            if let read = reads[kind], !read.settled { draws.read(kind, read.code) }
        }
        awaited = []
        if !files.isEmpty { draws.mix(files) }
        files = []
    }
}
