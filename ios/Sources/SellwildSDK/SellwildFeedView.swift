import UIKit

/// All-in-one native feed surface. As of 1.4.0 this view renders a
/// single-column scroll of native listing cards interleaved with native
/// Prebid + GAM ads, according to the CDN-published `COL1` token string.
///
/// COL1 grammar (one token = one row):
///   - `L` = listing card
///   - `G` = GAM 300x250 ad (zone ID drawn from `config.mobileZids` in order)
///   - `D` = direct ad unit (300x250, currently identical to `G` until a
///           direct-served path lands)
///   - `B` = 320x50 banner (zone ID = `config.mobileBannerZid`)
///
/// The renderer iterates the string left-to-right, emitting one row per
/// token, and stops when the string is exhausted. There is **no WKWebView**
/// anywhere in this surface — every row is native. The schedule, GPIDs and
/// formatting live in `SellwildFeedLayout` and `SellwildFormat`.
///
/// Usage:
/// ```swift
/// let config = await SellwildSDK.configure(partnerCode: "examplepub",
///                                          slug: "examplepub-main")
/// let feed = SellwildFeedView(config: config)
/// view.addSubview(feed)
/// feed.load()
/// ```
public protocol SellwildFeedViewDelegate: AnyObject {
    /// Called when a listing card is tapped. Return `true` to consume the
    /// event; return `false` to let the SDK open `listing.url` in
    /// `SFSafariViewController`.
    func sellwildFeed(_ feed: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool
    func sellwildFeed(_ feed: SellwildFeedView, didRecordAdImpressionForZoneId zoneId: String)
    func sellwildFeed(_ feed: SellwildFeedView, didRecordAdClickForZoneId zoneId: String)
    func sellwildFeedDidLoad(_ feed: SellwildFeedView)
    /// Fires after a successful fetch with the number of listings bound to the
    /// feed. `count == 0` ⇒ empty / header-only render. Unlike `sellwildFeedDidLoad`
    /// (which also fires on empty), this reliably reflects whether listings were
    /// attached. Parity with Android `Listener.onFeedReady(listingCount)`.
    func sellwildFeed(_ feed: SellwildFeedView, didBecomeReadyWithListingCount count: Int)
    func sellwildFeed(_ feed: SellwildFeedView, didFailWithError message: String)
    /// Called whenever the feed's rendered content height changes (deduped
    /// against the last reported value). Use this to size the feed's
    /// container when embedding it inside a parent scroll view with
    /// `scrollEnabled = false`. `height` is in points.
    func sellwildFeed(_ feed: SellwildFeedView, didChangeContentHeight height: CGFloat)
    /// A house ad backfilled an empty ad slot in the feed (a no-fill). NOT a
    /// paid impression — report it separately. See `SellwildHouseAd`.
    func sellwildFeed(_ feed: SellwildFeedView, didRecordHouseAdImpressionForZoneId zoneId: String)
}

public extension SellwildFeedViewDelegate {
    func sellwildFeed(_ feed: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool { false }
    func sellwildFeed(_ feed: SellwildFeedView, didRecordAdImpressionForZoneId zoneId: String) {}
    func sellwildFeed(_ feed: SellwildFeedView, didRecordHouseAdImpressionForZoneId zoneId: String) {}
    func sellwildFeed(_ feed: SellwildFeedView, didRecordAdClickForZoneId zoneId: String) {}
    func sellwildFeedDidLoad(_ feed: SellwildFeedView) {}
    func sellwildFeed(_ feed: SellwildFeedView, didBecomeReadyWithListingCount count: Int) {}
    func sellwildFeed(_ feed: SellwildFeedView, didFailWithError message: String) {}
    func sellwildFeed(_ feed: SellwildFeedView, didChangeContentHeight height: CGFloat) {}
}

public final class SellwildFeedView: UIView {

    typealias Row = SellwildFeedLayout.Row

    // MARK: Public

    public weak var delegate: SellwildFeedViewDelegate?
    public private(set) var config: SellwildConfig

    /// Disable the feed's own scrolling so it can be embedded inside a parent
    /// `UIScrollView` (single-scroll pages, e.g. alongside a Taboola feed).
    /// When `false` the feed renders every row (no virtualization) and
    /// self-sizes via `intrinsicContentSize`; pull-to-refresh is also
    /// detached (it needs the scroll gesture), so the host must drive refresh.
    /// Defaults to `true` — existing full-screen integrations are unaffected.
    public var scrollEnabled: Bool = true {
        didSet {
            tableView.isScrollEnabled = scrollEnabled
            // Pull-to-refresh needs the scroll gesture; detach it when scroll
            // is off and restore it when scroll is back on.
            tableView.refreshControl = scrollEnabled ? refreshControl : nil
            invalidateIntrinsicContentSize()
        }
    }

    /// Keep the header text readable on light and dark screens. Off by default:
    /// the configured header colors are used as they are.
    ///
    /// Use `.system` if your app follows the device's dark mode. If it has its
    /// own theme setting, use `.light` or `.dark`, and set it again when the
    /// theme changes. A configured color that is already readable is kept.
    public var colorMode: SellwildColorMode = .unspecified {
        didSet { applyHeaderColors() }
    }

    /// The feed's current rendered content height in points, for imperative
    /// reads. Also surfaced push-style via `sellwildFeed(_:didChangeContentHeight:)`.
    public var contentHeight: CGFloat { tableView.contentSize.height }

    // MARK: Private

    private var schedule: String
    private var listings: [SellwildListing] = []
    private var rows: [Row] = [.header]
    /// Effective GPID per ad row, keyed by row index. Repopulated on every
    /// `rebuildRows()` so `base#n` disambiguation reflects the current screen.
    private var gpidByRowIndex: [Int: String] = [:]

    let tableView = UITableView(frame: .zero, style: .plain)
    let refreshControl = UIRefreshControl()
    let environment: Environment
    private let apiClient: SellwildAPIClient
    /// One `firstAdViewed` guard for the whole feed surface — shared across every
    /// ad row so `firstAdViewed` fires once per feed mount, not once per row (web
    /// parity). A new feed instance (screen mount) gets a fresh guard and fires
    /// again. Internal so `SellwildFeedAdRowCell` can read it via `owner`.
    /// See `SellwildFirstAdViewedGuard`.
    let firstAdViewedGuard = SellwildFirstAdViewedGuard()

    /// Builds each feed load (slices, sports, cars) from the feed file.
    private lazy var feedLoader = SellwildFeedLoader(fetcher: environment.makeFeedFetcher(),
                                                     uid: SellwildSession.shared.uid)
    /// The current feed load's counts for its events; nil before the first.
    private var exposure: SellwildFeedExposure?
    /// Which `load()` is current, so a slow older one is dropped.
    private var loadGeneration = 0
    /// The current feed load's view event was sent.
    private var viewSent = false
    private var viewableTracker = SellwildViewableTracker()
    private var viewableTimer: Timer?
    private(set) var appActive = true
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// The current feed load's extra car files for house cards.
    private var houseCars: SellwildHouseCars?
    /// The listings house cards of this feed load showed, by id.
    private var houseShown: [String: SellwildListing] = [:]

    /// KVO token for `tableView.contentSize`, driving the content-height
    /// callback and self-sizing. Torn down in `deinit`.
    private var contentSizeObservation: NSKeyValueObservation?
    /// Last height reported to the delegate, so we dedupe repeated identical
    /// heights. `-1` means "nothing reported yet".
    private var lastReportedHeight: CGFloat = -1

    // MARK: Init

    public init(config: SellwildConfig) {
        self.config = config
        self.schedule = SellwildFeedLayout.normalizeSchedule(config.col1)
        let environment = Self.environment
        self.environment = environment
        self.apiClient = environment.makeAPIClient()
        super.init(frame: .zero)
        SellwildGuards.install()
        setupTableView()
        applyTheme()
        rows = [.header]
        tableView.reloadData()
        observeLifecycle()
    }

    // sellwild-coverage:exclude-begin(crash-guard) init(coder:) traps by design (storyboards are not supported).
    required init?(coder: NSCoder) { fatalError("Use init(config:)") }
    // sellwild-coverage:exclude-end

    // MARK: Public API

    /// Swap the config and re-derive the schedule without kicking off a fetch.
    public func update(config: SellwildConfig) {
        self.config = config
        self.schedule = SellwildFeedLayout.normalizeSchedule(config.col1)
        applyTheme()
        rebuildRows()
    }

    /// Fetch listings and render the feed. A failed fetch is reported by the
    /// API client; the feed only passes it to the delegate (FAILURES.md 9).
    public func load() {
        // A new feed load ends the last one: its feedView goes now.
        sendFeedView()
        loadGeneration += 1
        let generation = loadGeneration
        // feed.firstListing: from this load to the first listing on screen, once per process.
        if firstListingTimer == nil { firstListingTimer = SellwildTiming.start("feed.firstListing") }
        let config = self.config
        SellwildLog.debug("[Sellwild] feed load() partner=\(config.partnerCode) col1=\(config.col1 ?? "(nil)") listingsUrl=\(config.effectiveListingsUrl)")
        let remote = config.remoteValues
        SellwildAPIClient.shared.eventsEnabled = SellwildEvents.isEnabled(remoteValues: remote)
        SellwildAPIClient.shared.partnerCode = config.partnerCode
        refreshControl.beginRefreshing()
        apiClient.fetchListings(config: config) { [weak self] result in
            DispatchQueue.main.async { self?.listingsFetched(result, config: config, generation: generation) }
        }
    }

    private var firstListingTimer: (() -> Double)?
    private var countedInWindow = false

    // The first listing on screen: records feed.firstListing once per process.
    private func firstListingShown() {
        guard let timer = firstListingTimer else { return }
        firstListingTimer = nil
        if SellwildTiming.claimOnce("feed.firstListing") { _ = timer() }
    }

    private func listingsFetched(_ result: Result<SellwildListingsResponse, Error>, config: SellwildConfig,
                                 generation: Int) {
        guard generation == loadGeneration else { return }
        switch result {
        case .success(let response):
            // Slices, sports and cars each fail open to this feed.
            feedLoader.load(primary: response, config: config,
                            geoState: SellwildGeoStore.current?.state) { [weak self] load in
                guard let self = self, generation == self.loadGeneration else { return }
                self.refreshControl.endRefreshing()
                self.finishLoad(with: load)
            }
        case .failure(let error):
            refreshControl.endRefreshing()
            delegate?.sellwildFeed(self, didFailWithError: error.localizedDescription)
            renderAdsAfterListingsFailure()
        }
    }

    /// Force a re-fetch. Wired to the pull-to-refresh control.
    @objc public func refresh() { load() }

    // MARK: Self-sizing

    /// When scrolling is disabled we report the full table content height as
    /// the view's intrinsic size, so Auto Layout hosts get a self-sizing feed
    /// for free. When scrolling is enabled we defer to the default behaviour.
    public override var intrinsicContentSize: CGSize {
        guard !scrollEnabled else { return super.intrinsicContentSize }
        return CGSize(width: UIView.noIntrinsicMetric, height: tableView.contentSize.height)
    }

    private func contentSizeDidChange() {
        let height = tableView.contentSize.height
        guard height != lastReportedHeight else { return }
        lastReportedHeight = height
        // Keep the self-sizing intrinsic size in sync when scroll is off.
        if !scrollEnabled { invalidateIntrinsicContentSize() }
        delegate?.sellwildFeed(self, didChangeContentHeight: height)
    }

    deinit {
        contentSizeObservation?.invalidate()
        viewableTimer?.invalidate()
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Feed load

    private func finishLoad(with load: SellwildFeedLoad) {
        exposure = SellwildFeedExposure(load: load)
        houseCars = load.houseCars
        houseShown = [:]
        viewSent = false
        viewableTracker.reset()
        listings = load.listings
        rebuildRows()
        SellwildLog.debug("[Sellwild] feed rows=\(rows.count) listings=\(listings.count)")
        delegate?.sellwildFeedDidLoad(self)
        // Reliable "listings bound" signal (count == 0 ⇒ empty/header-only).
        delegate?.sellwildFeed(self, didBecomeReadyWithListingCount: listings.count)
        updateViewableTimer()
    }

    /// A listings failure must not take the ads down with it. If nothing but
    /// the header is on screen (first load failed), build the rows from the
    /// schedule with whatever listings we hold — none — so the ad rows still
    /// render. This is NOT a successful load: neither `sellwildFeedDidLoad` nor
    /// `didBecomeReadyWithListingCount` fires; the delegate has already been
    /// told `didFailWithError`. If a previous load already rendered rows, they
    /// stay untouched (no reload, so on-screen ads aren't torn down). The next
    /// successful `load()` / pull-to-refresh replaces the rows as usual.
    private func renderAdsAfterListingsFailure() {
        guard rows.count <= 1 else { return }
        rebuildRows()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if (window != nil) != countedInWindow {
            countedInWindow = window != nil
            SellwildViews.feedView(attached: countedInWindow)
        }
        // Leaving the screen ends the feed load's feedView.
        if window == nil { sendFeedView() }
        updateViewableTimer()
    }

    // MARK: Setup

    private func setupTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 280
        tableView.rowHeight = UITableView.automaticDimension
        for cell in [SellwildFeedHeaderCell.self, SellwildFeedListingCardCell.self, SellwildFeedAdRowCell.self]
            as [(UITableViewCell & SellwildFeedReusableCell).Type] {
            tableView.register(cell, forCellReuseIdentifier: cell.reuseId)
        }
        tableView.refreshControl = refreshControl
        refreshControl.addTarget(self, action: #selector(refresh), for: .valueChanged)
        // Observe content size so we can report height changes to the host
        // and self-size when scrolling is disabled.
        contentSizeObservation = tableView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            self?.contentSizeDidChange()
        }
        addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    private func applyTheme() {
        // Feed surface: prefer CDN `BG_COLOR` / `BACKGROUND`, otherwise a
        // light neutral so white listing cards aren't floating on near-black.
        let bg = SellwildFormat.color(config.bgColor) ?? UIColor(white: 0.96, alpha: 1)
        backgroundColor = bg
        tableView.backgroundColor = bg
        // Refresh spinner: pick a contrasting tint based on background luminance.
        refreshControl.tintColor = SellwildFormat.isDark(bg) ? .white : UIColor(white: 0.4, alpha: 1)
    }

    /// What the header sits on, or `nil` to leave its colors alone.
    private var headerBackdrop: UIColor? {
        SellwildTextContrast.backdrop(ownBackground: tableView.backgroundColor,
                                      darkMode: colorMode.isDark(traitCollection.userInterfaceStyle))
    }

    private func applyHeaderColors() {
        for case let header as SellwildFeedHeaderCell in tableView.visibleCells {
            header.applyColors(config: config, backdrop: headerBackdrop)
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyHeaderColors()
    }

    // MARK: Scheduler

    private func rebuildRows() {
        let layout = SellwildFeedLayout.build(
            schedule: schedule,
            listings: listings,
            adZones: SellwildFeedLayout.adZones(config.mobileZids),
            bannerZone: SellwildFeedLayout.bannerZone(mobile: config.mobileBannerZid, banner: config.bannerZid,
                                                      bottom: config.bottomBannerZid)
        )
        reportSkipped(layout.skipped)
        rows = layout.rows
        let remoteValues = config.remoteValues
        gpidByRowIndex = SellwildFeedLayout.gpids(rows: rows) { zone in
            SellwildGpid.resolveBase(remoteValues: remoteValues, zoneId: zone)
        }
        tableView.reloadData()
    }

    /// COL1 tokens that did not become rows, once a launch each.
    private func reportSkipped(_ skipped: [SellwildFeedLayout.Skip]) {
        for skip in skipped {
            switch skip {
            case .noAdZone:
                guard SellwildReportOnce.first(.feedAdZoneMissing, "ad") else { continue }
                SellwildFailures.log(code: .feedAdZoneMissing, component: .feed, severity: .warn,
                                     message: "COL1 asks for an ad row but no mobile ad zone is configured; the row is dropped")
            case .noBannerZone:
                guard SellwildReportOnce.first(.feedAdZoneMissing, "banner") else { continue }
                SellwildFailures.log(code: .feedAdZoneMissing, component: .feed, severity: .warn,
                                     message: "COL1 asks for a banner row but no banner zone is configured; the row is dropped")
            case .unknownToken(let token):
                guard SellwildReportOnce.first(.feedLayoutInvalid, String(token)) else { continue }
                SellwildFailures.log(code: .feedLayoutInvalid, component: .feed, severity: .warn,
                                     message: "COL1 holds the unknown token \"\(token)\"; it is ignored")
            }
        }
    }
}

// MARK: - Taps, links and ad callbacks

extension SellwildFeedView {

    /// Opens a listing or partner page in Safari over the app: http(s) only
    /// (SFSafariViewController traps on any other scheme), from the nearest
    /// view controller.
    func openURL(_ urlString: String?) {
        switch SellwildFeedLayout.openTarget(urlString) {
        case .failure(let problem):
            SellwildFailures.log(code: .feedOpenUrlInvalid, component: .feed, severity: .warn,
                                 message: problem.rawValue)
        case .success(let url):
            guard let vc = nearestViewController() else {
                SellwildFailures.log(code: .feedOpenUrlInvalid, component: .feed, severity: .warn,
                                     message: "no view controller to present the page from")
                return
            }
            environment.present(url, vc)
        }
    }

    /// The header title opens the partner page, when one is configured.
    func openPartnerPage() {
        guard let partnerUrl = config.partnerUrl else { return }
        openURL(partnerUrl)
    }

    func handleListingTap(_ listing: SellwildListing) {
        let handled = delegate?.sellwildFeed(self, didTapListing: listing) == true
        guard !handled else { return }
        let tag = exposure?.tag ?? .base(rv: nil)
        let rules = config.linkRules
        let resolved = SellwildListingLinks.listingUrl(
            listing, tag: tag, partnerCode: SellwildFeedEvents.partnerCode(config), bhTag: config.bhTag,
            rules: rules)
        if let failure = resolved.failure { SellwildFailureLogReporter.shared.report(failure) }
        let url = SellwildListingLinks.withWidgetUid(resolved.url, uid: SellwildSession.shared.uid)
        // A link that cannot open is reported by openURL, and is not a click.
        guard case .success = SellwildFeedLayout.openTarget(url) else { return openURL(url) }
        exposure?.noteClick(listing.id, url: url)
        SellwildAPIClient.shared.sendEvent(SellwildFeedEvents.click(listing: listing, config: config, tag: tag,
                                                                       rules: rules))
        openURL(url)
    }

    func handleAdImpression(_ zoneId: String) {
        delegate?.sellwildFeed(self, didRecordAdImpressionForZoneId: zoneId)
    }

    func handleHouseAdImpression(_ zoneId: String) {
        delegate?.sellwildFeed(self, didRecordHouseAdImpressionForZoneId: zoneId)
    }

    func handleAdClick(_ zoneId: String) {
        delegate?.sellwildFeed(self, didRecordAdClickForZoneId: zoneId)
    }

    /// Re-query self-sizing row heights after an ad row's content height changed
    /// (fixed ad slot ↔ full-width fallback card) without reloading/recreating
    /// cells — so the row grows to show a fallback listing fully in view, and
    /// shrinks back when a paid creative fills. No animation to avoid scroll jank.
    func reflowRowHeights() {
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates(nil)
        }
    }

    private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let r = responder {
            if let vc = r as? UIViewController { return vc }
            responder = r.next
        }
        return nil
    }

    /// Pick a listing to house-backfill an ad slot with when no CMS house image
    /// is configured. Prefers listings that actually have a photo (a photoless
    /// listing renders a grey placeholder), rotating by row so adjacent ad slots
    /// don't repeat. Excludes listings already rendered as a normal `.listing`
    /// row in `rows` so an ad-slot backfill never duplicates a listing already
    /// shown elsewhere in the feed — falls back to a duplicate only if every
    /// candidate is already shown (see `SellwildHouseAd.pickListing`). Returns
    /// nil when there are no listings to draw from.
    /// The GPID of the ad row at `row`, or nil to let the ad view resolve it.
    func gpid(forRow row: Int) -> String? { gpidByRowIndex[row] }

    private func houseListing(for row: Int) -> SellwildListing? {
        SellwildHouseAd.pickListing(from: listings, row: row, excludeIds: SellwildFeedLayout.shownListingIds(rows))
    }

    /// A dequeued cell of the registered type, else a blank cell and
    /// `feed.cell.invalid` (it used to be a force cast that crashed the app).
    private func dequeue<Cell: UITableViewCell & SellwildFeedReusableCell>(
        _ type: Cell.Type, for indexPath: IndexPath, in tableView: UITableView
    ) -> Cell? {
        let cell = tableView.dequeueReusableCell(withIdentifier: Cell.reuseId, for: indexPath)
        if let typed = cell as? Cell { return typed }
        SellwildFailures.log(code: .feedCellInvalid, component: .feed, severity: .fatal,
                             message: "a dequeued feed cell had an unexpected type; the row is blank")
        return nil
    }
}

// MARK: - Viewability and events

extension SellwildFeedView {

    private func observeLifecycle() {
        let center = NotificationCenter.default
        let watch: [(Notification.Name, (SellwildFeedView) -> Void)] = [
            (UIApplication.didEnterBackgroundNotification, { $0.sendFeedView() }),
            (UIApplication.willResignActiveNotification, { $0.appActive = false; $0.updateViewableTimer() }),
            (UIApplication.didBecomeActiveNotification, { $0.appActive = true; $0.updateViewableTimer() })
        ]
        for (name, action) in watch {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self.map(action)
            })
        }
    }

    /// Sample what is on screen while the feed is in a window, the app is
    /// active and a feed load is shown.
    private func updateViewableTimer() {
        let run = window != nil && appActive && exposure != nil
        if run, viewableTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.sampleViewable() }
            RunLoop.main.add(timer, forMode: .common)
            viewableTimer = timer
        } else if !run {
            viewableTimer?.invalidate()
            viewableTimer = nil
            _ = viewableTracker.update(ratios: [:], now: ProcessInfo.processInfo.systemUptime, active: false)
        }
    }

    /// One viewability sample (the timer's tick): each card's share on
    /// screen. Nothing while the feed has no load or no window.
    func sampleViewable() {
        guard let exposure = exposure, let window = window else { return }
        var ratios: [String: Double] = [:]
        if !isHidden && alpha > 0.01 {
            let visible = window.bounds.intersection(convert(bounds, to: window))
            for cell in tableView.visibleCells {
                guard let card = shownCard(cell, in: window), let id = SellwildJSValue.listingId(card.0) else {
                    continue
                }
                let r = SellwildViewableTracker.visibleRatio(card: card.1, visible: visible)
                ratios[id] = max(ratios[id] ?? 0, r)
            }
        }
        for id in viewableTracker.update(ratios: ratios, now: ProcessInfo.processInfo.systemUptime, active: appActive) {
            exposure.noteViewable(id)
        }
    }

    /// The listing a visible cell shows and its frame in `window`: a
    /// listing card, or an ad row's house card. Nil for any other cell.
    private func shownCard(_ cell: UITableViewCell, in window: UIWindow) -> (SellwildListing, CGRect)? {
        if let ad = cell as? SellwildFeedAdRowCell { return ad.shownHouseCard(in: window) }
        guard let row = tableView.indexPath(for: cell)?.row, row < rows.count,
              case .listing(let listing) = rows[row] else { return nil }
        return (listing, cell.convert(cell.bounds, to: window))
    }

    /// The feed load's feedView, once.
    private func sendFeedView() {
        guard let fields = exposure?.takeFeedView() else { return }
        SellwildAPIClient.shared.sendEvent(SellwildFeedEvents.feedView(config: config, fields: fields))
        SellwildAPIClient.shared.flushEvents()
    }

    /// A listing card was drawn: the feed load's view goes with the first.
    func listingDrawn(_ listing: SellwildListing) {
        if let id = SellwildJSValue.listingId(listing) { exposure?.notePainted(id) }
        guard exposure != nil, !viewSent else { return }
        viewSent = true
        SellwildAPIClient.shared.sendEvent(SellwildFeedEvents.view(config: config))
    }

    /// The listing an empty ad slot shows as a house card: with a car lane
    /// on, an extra car that adds variety (fetched on the first house card,
    /// waited for 1.5 s at most), else `fallback` from the feed.
    func resolveHouseListing(row: Int, fallback: SellwildListing?,
                             done: @escaping (SellwildListing?) -> Void) {
        guard let houseCars = houseCars else { return done(fallback) }
        let generation = loadGeneration
        houseCars.whenReady { [weak self] cars in
            guard let self = self, generation == self.loadGeneration else { return }
            self.exposure?.addOrigins(houseCars.origins)
            done(self.extraCar(from: cars, row: row) ?? fallback)
        }
    }

    /// Whether an empty ad slot can show a house card at all.
    var hasHouseCars: Bool { houseCars != nil }

    private func extraCar(from cars: [SellwildListing], row: Int) -> SellwildListing? {
        guard !cars.isEmpty else { return nil }
        typealias Pick = SellwildHouseCarsPick
        var page = Pick.Page()
        let shown = rows.compactMap { r -> SellwildListing? in
            if case .listing(let l) = r { return l }
            return nil
        } + Array(houseShown.values)
        for l in shown {
            page.ids.insert(l.id)
            page.titles.insert(Pick.titleKey(l.title))
            page.kinds.insert(Pick.carKind(l.title))
        }
        for i in [row - 1, row + 1] where rows.indices.contains(i) {
            if case .listing(let l) = rows[i] { page.neighborKinds.insert(Pick.carKind(l.title)) }
        }
        return Pick.pickExtraCar(cars, page: page)
    }

    /// A house card was drawn: it counts as a card of its file.
    func houseCardShown(_ listing: SellwildListing) {
        houseShown[listing.id] = listing
        if let id = SellwildJSValue.listingId(listing) { exposure?.notePainted(id) }
    }

    /// A local car's place, shown on its card's price line.
    func place(of listing: SellwildListing) -> String? {
        guard case .local(.cars, _)? = exposure?.origin(of: listing.id) else { return nil }
        let place = listing.locationText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return place.isEmpty ? nil : place
    }
}

// MARK: - UITableViewDataSource / Delegate

extension SellwildFeedView: UITableViewDataSource, UITableViewDelegate {

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch rows[indexPath.row] {
        case .header:
            guard let cell = dequeue(SellwildFeedHeaderCell.self, for: indexPath, in: tableView) else {
                return UITableViewCell()
            }
            cell.configure(config: config, onTitleTap: { [weak self] in
                self?.openPartnerPage()
            }, onPoweredByTap: { [weak self] in
                self?.openURL("https://sellwild.com")
            })
            cell.applyColors(config: config, backdrop: headerBackdrop)
            return cell
        case .listing(let listing):
            guard let cell = dequeue(SellwildFeedListingCardCell.self, for: indexPath, in: tableView) else {
                return UITableViewCell()
            }
            cell.configure(config: config, listing: listing, place: place(of: listing))
            listingDrawn(listing)
            firstListingShown()
            return cell
        case .gamAd(let zone), .directAd(let zone):
            guard let cell = dequeue(SellwildFeedAdRowCell.self, for: indexPath, in: tableView) else {
                return UITableViewCell()
            }
            // MREC can house-backfill with a listing when no CMS image is set.
            cell.configure(adSize: .mrec300x250, zoneId: zone, owner: self, row: indexPath.row,
                           houseListing: houseListing(for: indexPath.row))
            return cell
        case .banner(let zone):
            guard let cell = dequeue(SellwildFeedAdRowCell.self, for: indexPath, in: tableView) else {
                return UITableViewCell()
            }
            // 320x50 is too small for a listing card — CMS house image only.
            cell.configure(adSize: .banner320x50, zoneId: zone, owner: self, row: indexPath.row,
                           houseListing: nil)
            return cell
        }
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .listing(let listing) = rows[indexPath.row] {
            handleListingTap(listing)
        }
    }
}
