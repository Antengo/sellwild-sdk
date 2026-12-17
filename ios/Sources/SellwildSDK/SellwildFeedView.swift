import UIKit
import SafariServices
import os.log

private let feedLog = OSLog(subsystem: "com.sellwild.sdk", category: "SellwildFeed")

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
/// anywhere in this surface — every row is native.
///
/// Usage:
/// ```swift
/// let config = await SellwildSDK.configure(partnerCode: "acme",
///                                          slug: "acme-acme")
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

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let apiClient = SellwildAPIClient()
    /// One `firstAdViewed` guard for the whole feed surface — shared across every
    /// ad row so `firstAdViewed` fires once per feed mount, not once per row (web
    /// parity). A new feed instance (screen mount) gets a fresh guard and fires
    /// again. `fileprivate` so the same-file `AdRowCell` can read it via `owner`.
    /// See `SellwildFirstAdViewedGuard`.
    fileprivate let firstAdViewedGuard = SellwildFirstAdViewedGuard()

    /// Builds each feed load (slices, sports, cars) from the feed file.
    private let feedLoader = SellwildFeedLoader(fetcher: SellwildURLSessionFetcher(), uid: SellwildSession.shared.uid)
    /// The current feed load's counts for its events; nil before the first.
    private var exposure: SellwildFeedExposure?
    /// Which `load()` is current, so a slow older one is dropped.
    private var loadGeneration = 0
    /// The current feed load's view event was sent.
    private var viewSent = false
    private var viewableTracker = SellwildViewableTracker()
    private var viewableTimer: Timer?
    private var appActive = true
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
        self.schedule = Self.normalizeSchedule(config.col1)
        super.init(frame: .zero)
        setupTableView()
        applyTheme()
        rows = [.header]
        tableView.reloadData()
        observeLifecycle()
    }

    required init?(coder: NSCoder) { fatalError("Use init(config:)") }

    // MARK: Public API

    /// Swap the config and re-derive the schedule without kicking off a fetch.
    public func update(config: SellwildConfig) {
        self.config = config
        self.schedule = Self.normalizeSchedule(config.col1)
        applyTheme()
        rebuildRows()
    }

    /// Fetch listings and render the feed.
    public func load() {
        // A new feed load ends the last one: its feedView goes now.
        sendFeedView()
        loadGeneration += 1
        let generation = loadGeneration
        let config = self.config
        let remote = config.remoteValues
        SellwildFailureReporter.shared.configure(remoteValues: remote, partnerCode: config.partnerCode,
                                                 uid: SellwildSession.shared.uid)
        SellwildAPIClient.shared.eventsEnabled = SellwildEvents.isEnabled(remoteValues: remote)
        SellwildAPIClient.shared.partnerCode = config.partnerCode
        refreshControl.beginRefreshing()
        apiClient.fetchListings(config: config) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, generation == self.loadGeneration else { return }
                switch result {
                case .success(let response):
                    // Slices, sports and cars each fail open to this feed.
                    self.feedLoader.load(primary: response, config: config,
                                         geoState: SellwildGeoStore.current?.state) { [weak self] load in
                        guard let self = self, generation == self.loadGeneration else { return }
                        self.refreshControl.endRefreshing()
                        self.finishLoad(with: load)
                    }
                case .failure(let error):
                    self.refreshControl.endRefreshing()
                    self.delegate?.sellwildFeed(self, didFailWithError: error.localizedDescription)
                    self.renderAdsAfterListingsFailure()
                }
            }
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

    // MARK: Viewability and events

    private func observeLifecycle() {
        let center = NotificationCenter.default
        let watch: [(Notification.Name, (SellwildFeedView) -> Void)] = [
            (UIApplication.didEnterBackgroundNotification, { $0.sendFeedView() }),
            (UIApplication.willResignActiveNotification, { $0.appActive = false; $0.updateViewableTimer() }),
            (UIApplication.didBecomeActiveNotification, { $0.appActive = true; $0.updateViewableTimer() }),
        ]
        for (name, action) in watch {
            lifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                action(self)
            })
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        // Leaving the screen ends the feed load's feedView.
        if window == nil { sendFeedView() }
        updateViewableTimer()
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

    private func sampleViewable() {
        guard let exposure = exposure, let window = window else { return }
        var ratios: [String: Double] = [:]
        if !isHidden && alpha > 0.01 {
            let visible = window.bounds.intersection(convert(bounds, to: window))
            for indexPath in tableView.indexPathsForVisibleRows ?? [] {
                guard indexPath.row < rows.count, let cell = tableView.cellForRow(at: indexPath) else { continue }
                let card: (SellwildListing, CGRect)
                if case .listing(let listing) = rows[indexPath.row] {
                    card = (listing, cell.convert(cell.bounds, to: window))
                } else if let ad = cell as? AdRowCell, let house = ad.shownHouseCard(in: window) {
                    card = house
                } else {
                    continue
                }
                guard let id = SellwildJSValue.listingId(card.0) else { continue }
                let r = SellwildViewableTracker.visibleRatio(card: card.1, visible: visible)
                ratios[id] = max(ratios[id] ?? 0, r)
            }
        }
        for id in viewableTracker.update(ratios: ratios, now: ProcessInfo.processInfo.systemUptime, active: appActive) {
            exposure.noteViewable(id)
        }
    }

    /// The feed load's feedView, once.
    private func sendFeedView() {
        guard let fields = exposure?.takeFeedView() else { return }
        SellwildAPIClient.shared.sendEvent(SellwildFeedEvents.feedView(config: config, fields: fields))
        SellwildAPIClient.shared.flushEvents()
    }

    /// A listing card was drawn: the feed load's view goes with the first.
    fileprivate func listingDrawn(_ listing: SellwildListing) {
        if let id = SellwildJSValue.listingId(listing) { exposure?.notePainted(id) }
        guard exposure != nil, !viewSent else { return }
        viewSent = true
        SellwildAPIClient.shared.sendEvent(SellwildFeedEvents.view(config: config))
    }

    /// The listing an empty ad slot shows as a house card: with a car lane
    /// on, an extra car that adds variety (fetched on the first house card,
    /// waited for 1.5 s at most), else `fallback` from the feed.
    fileprivate func resolveHouseListing(row: Int, fallback: SellwildListing?,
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
    fileprivate var hasHouseCars: Bool { houseCars != nil }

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
    fileprivate func houseCardShown(_ listing: SellwildListing) {
        houseShown[listing.id] = listing
        if let id = SellwildJSValue.listingId(listing) { exposure?.notePainted(id) }
    }

    /// A local car's place, shown on its card's price line.
    fileprivate func place(of listing: SellwildListing) -> String? {
        guard case .local(.cars, _)? = exposure?.origin(of: listing.id) else { return nil }
        let place = listing.locationText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return place.isEmpty ? nil : place
    }

    // MARK: Setup

    private func setupTableView() {
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 280
        tableView.rowHeight = UITableView.automaticDimension
        tableView.register(HeaderCell.self, forCellReuseIdentifier: HeaderCell.reuseId)
        tableView.register(ListingCardCell.self, forCellReuseIdentifier: ListingCardCell.reuseId)
        tableView.register(AdRowCell.self, forCellReuseIdentifier: AdRowCell.reuseId)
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
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    private func applyTheme() {
        // Feed surface: prefer CDN `BG_COLOR` / `BACKGROUND`, otherwise a
        // light neutral so white listing cards aren't floating on near-black.
        let bg = Self.parseColor(config.bgColor) ?? UIColor(white: 0.96, alpha: 1)
        backgroundColor = bg
        tableView.backgroundColor = bg
        // Refresh spinner: pick a contrasting tint based on background luminance.
        refreshControl.tintColor = Self.isDark(bg) ? .white : UIColor(white: 0.4, alpha: 1)
    }

    private static func isDark(_ color: UIColor) -> Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        // Rec. 709 luma; under 0.5 reads as dark.
        return (0.2126 * r + 0.7152 * g + 0.0722 * b) < 0.5
    }

    // MARK: Scheduler

    /// Internal (not private) so the pure row builder is unit-testable.
    enum Row {
        case header
        case listing(SellwildListing)
        case gamAd(zoneId: String)
        case directAd(zoneId: String)
        case banner(zoneId: String)
    }

    private func rebuildRows() {
        rows = buildRows()
        gpidByRowIndex = computeGpids(for: rows)
        tableView.reloadData()
    }

    /// Compute the effective GPID for every ad row on this screen, keyed by row
    /// index. Resolves each ad slot's base from config (per its zone) in row
    /// order, then disambiguates bases shared by more than one slot with a
    /// 1-based `#n` suffix via `SellwildGpid.disambiguate` — so gpid/pbadslot are
    /// unique per placement even when zones share a base. Rows whose base
    /// resolves to nil are omitted (no gpid sent for that slot).
    private func computeGpids(for rows: [Row]) -> [Int: String] {
        var adRowIndices: [Int] = []
        var bases: [String?] = []
        for (i, row) in rows.enumerated() {
            let zone: String
            switch row {
            case .gamAd(let z), .directAd(let z), .banner(let z): zone = z
            default: continue
            }
            adRowIndices.append(i)
            bases.append(SellwildGpid.resolveBase(remoteValues: config.remoteValues, zoneId: zone))
        }
        let values = SellwildGpid.disambiguate(bases)
        var out: [Int: String] = [:]
        for (slot, rowIndex) in adRowIndices.enumerated() {
            if let v = values[slot] { out[rowIndex] = v }
        }
        return out
    }

    private func buildRows() -> [Row] {
        Self.buildRows(schedule: schedule, listings: listings, config: config)
    }

    /// Pure row builder: one row per schedule token. `L` tokens are skipped
    /// once listings run out, so with zero listings (empty or failed fetch)
    /// the result is the header plus the schedule's ad rows.
    static func buildRows(
        schedule: String,
        listings: [SellwildListing],
        config: SellwildConfig
    ) -> [Row] {
        var out: [Row] = [.header]
        var listingsIter = listings.makeIterator()
        let gamZones = config.mobileZids.filter { !$0.isEmpty }
        // First non-blank zone: the CDN can ship MOBILE_BANNER_ZID as "", which
        // must not shadow the BANNER_ZID fallback.
        let bannerZone = [config.mobileBannerZid, config.bannerZid, config.bottomBannerZid]
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        var gamIdx = 0

        for token in schedule.uppercased() {
            switch token {
            case "L":
                if let listing = listingsIter.next() {
                    out.append(.listing(listing))
                }
            case "G":
                if let zone = Self.pickZone(gamZones, idx: gamIdx) {
                    out.append(.gamAd(zoneId: zone))
                    gamIdx += 1
                }
            case "D":
                if let zone = Self.pickZone(gamZones, idx: gamIdx) {
                    out.append(.directAd(zoneId: zone))
                    gamIdx += 1
                }
            case "B":
                if !bannerZone.isEmpty {
                    out.append(.banner(zoneId: bannerZone))
                }
            default:
                break
            }
        }
        return out
    }

    // MARK: Helpers

    fileprivate func openURL(_ urlString: String?) {
        // http/https only — SFSafariViewController throws (crashes) on any other
        // scheme, and these URLs come from remote listing/CMS data.
        guard let url = SellwildSafeURL.external(urlString), let vc = nearestViewController() else { return }
        let safari = SFSafariViewController(url: url)
        vc.present(safari, animated: true)
    }

    fileprivate func handleListingTap(_ listing: SellwildListing) {
        let handled = delegate?.sellwildFeed(self, didTapListing: listing) ?? false
        guard !handled else { return }
        let tag = exposure?.tag ?? .base(rv: nil)
        let resolved = SellwildListingLinks.listingUrl(
            listing, tag: tag, partnerCode: SellwildFeedEvents.partnerCode(config), bhTag: config.bhTag,
            tradedoubler: .from(remote: config.remoteValues?["TRADEDOUBLER"]))
        if let failure = resolved.failure { SellwildFailureReporter.shared.report(failure) }
        let url = SellwildListingLinks.withWidgetUid(resolved.url, uid: SellwildSession.shared.uid)
        guard SellwildSafeURL.external(url) != nil else { return }
        exposure?.noteClick(listing.id, url: url)
        SellwildAPIClient.shared.sendEvent(SellwildFeedEvents.click(listing: listing, config: config, tag: tag))
        openURL(url)
    }

    fileprivate func handleAdImpression(_ zoneId: String) {
        delegate?.sellwildFeed(self, didRecordAdImpressionForZoneId: zoneId)
    }

    fileprivate func handleHouseAdImpression(_ zoneId: String) {
        delegate?.sellwildFeed(self, didRecordHouseAdImpressionForZoneId: zoneId)
    }

    fileprivate func handleAdClick(_ zoneId: String) {
        delegate?.sellwildFeed(self, didRecordAdClickForZoneId: zoneId)
    }

    /// Re-query self-sizing row heights after an ad row's content height changed
    /// (fixed ad slot ↔ full-width fallback card) without reloading/recreating
    /// cells — so the row grows to show a fallback listing fully in view, and
    /// shrinks back when a paid creative fills. No animation to avoid scroll jank.
    fileprivate func reflowRowHeights() {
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

    // MARK: Statics

    private static let defaultSchedule = "LLGLLGLLG"

    private static func normalizeSchedule(_ raw: String?) -> String {
        let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        return s.isEmpty ? defaultSchedule : s
    }

    fileprivate static func pickZone(_ zones: [String], idx: Int) -> String? {
        guard !zones.isEmpty else { return nil }
        return zones[idx % zones.count]
    }

    /// Pick a listing to house-backfill an ad slot with when no CMS house image
    /// is configured. Prefers listings that actually have a photo (a photoless
    /// listing renders a grey placeholder), rotating by row so adjacent ad slots
    /// don't repeat. Excludes listings already rendered as a normal `.listing`
    /// row in `rows` so an ad-slot backfill never duplicates a listing already
    /// shown elsewhere in the feed — falls back to a duplicate only if every
    /// candidate is already shown (see `SellwildHouseAd.pickListing`). Returns
    /// nil when there are no listings to draw from.
    private func houseListing(for row: Int) -> SellwildListing? {
        let shownIds: Set<String> = Set(rows.compactMap { r -> String? in
            if case .listing(let l) = r { return l.id }
            return nil
        })
        return SellwildHouseAd.pickListing(from: listings, row: row, excludeIds: shownIds)
    }

    fileprivate static func parseColor(_ hex: String?) -> UIColor? {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let r, g, b, a: CGFloat
        if s.count == 6 {
            r = CGFloat((v >> 16) & 0xFF) / 255
            g = CGFloat((v >> 8)  & 0xFF) / 255
            b = CGFloat( v        & 0xFF) / 255
            a = 1
        } else {
            r = CGFloat((v >> 24) & 0xFF) / 255
            g = CGFloat((v >> 16) & 0xFF) / 255
            b = CGFloat((v >> 8)  & 0xFF) / 255
            a = CGFloat( v        & 0xFF) / 255
        }
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }
}

// MARK: - UITableViewDataSource / Delegate

extension SellwildFeedView: UITableViewDataSource, UITableViewDelegate {

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = rows[indexPath.row]
        switch row {
        case .header:
            let cell = tableView.dequeueReusableCell(withIdentifier: HeaderCell.reuseId, for: indexPath) as! HeaderCell
            cell.configure(config: config, onTitleTap: { [weak self] in
                if let url = self?.config.partnerUrl { self?.openURL(url) }
            }, onPoweredByTap: { [weak self] in
                self?.openURL("https://sellwild.com")
            })
            return cell
        case .listing(let listing):
            let cell = tableView.dequeueReusableCell(withIdentifier: ListingCardCell.reuseId, for: indexPath) as! ListingCardCell
            cell.configure(config: config, listing: listing, place: place(of: listing))
            listingDrawn(listing)
            return cell
        case .gamAd(let zone), .directAd(let zone):
            let cell = tableView.dequeueReusableCell(withIdentifier: AdRowCell.reuseId, for: indexPath) as! AdRowCell
            // MREC can house-backfill with a listing when no CMS image is set.
            cell.configure(config: config, adSize: .mrec300x250, zoneId: zone, owner: self, row: indexPath.row,
                           houseListing: houseListing(for: indexPath.row),
                           gpid: gpidByRowIndex[indexPath.row])
            return cell
        case .banner(let zone):
            let cell = tableView.dequeueReusableCell(withIdentifier: AdRowCell.reuseId, for: indexPath) as! AdRowCell
            // 320x50 is too small for a listing card — CMS house image only.
            cell.configure(config: config, adSize: .banner320x50, zoneId: zone, owner: self, row: indexPath.row,
                           houseListing: nil,
                           gpid: gpidByRowIndex[indexPath.row])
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

// MARK: - HeaderCell (title + Powered by Sellwild)

private final class HeaderCell: UITableViewCell {
    static let reuseId = "SellwildFeedHeaderCell"

    private let titleLabel = UILabel()
    private let poweredByLabel = UILabel()
    private var onTitleTap: (() -> Void)?
    private var onPoweredByTap: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.isUserInteractionEnabled = true
        titleLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(titleTapped)))

        poweredByLabel.translatesAutoresizingMaskIntoConstraints = false
        poweredByLabel.font = .systemFont(ofSize: 11, weight: .regular)
        poweredByLabel.text = "Powered by Sellwild"
        poweredByLabel.textAlignment = .right
        poweredByLabel.isUserInteractionEnabled = true
        poweredByLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(poweredByTapped)))

        contentView.addSubview(titleLabel)
        contentView.addSubview(poweredByLabel)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            titleLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            titleLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            poweredByLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
            poweredByLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            poweredByLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(config: SellwildConfig, onTitleTap: @escaping () -> Void, onPoweredByTap: @escaping () -> Void) {
        titleLabel.text = config.title ?? "Marketplace"
        titleLabel.textColor = SellwildFeedView.parseColor(config.titleColor) ?? .white
        poweredByLabel.textColor = SellwildFeedView.parseColor(config.linkColor) ?? UIColor(white: 0.7, alpha: 1)
        self.onTitleTap = onTitleTap
        self.onPoweredByTap = onPoweredByTap
    }

    @objc private func titleTapped() { onTitleTap?() }
    @objc private func poweredByTapped() { onPoweredByTap?() }
}

// MARK: - SellwildListingCardView (shared listing card: photo, title, price, seller)
//
// The single source of truth for how a listing renders in the feed — used by
// `ListingCardCell` (organic listings) AND by `AdRowCell` as the full-width
// house-ad fallback, so a fallback listing is pixel-identical to every other
// listing card. The view IS the white card; hosts pin it with the feed's 8/16
// insets.

final class SellwildListingCardView: UIView {

    /// Set to make the card tappable. Used by the ad-row fallback, which isn't
    /// routed through the table's `didSelectRowAt`; organic listing cells leave
    /// this nil and are tapped via row selection instead.
    var onTap: (() -> Void)? {
        didSet { tapRecognizer.isEnabled = onTap != nil }
    }

    private let photoView = UIImageView()
    private let titleLabel = UILabel()
    private let priceLabel = UILabel()
    private let placeLabel = UILabel()
    private let sellerLabel = UILabel()
    private lazy var tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(tapped))
    private var imageTask: URLSessionDataTask?
    private var currentImageURL: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        layer.cornerRadius = 12
        clipsToBounds = true

        photoView.translatesAutoresizingMaskIntoConstraints = false
        photoView.contentMode = .scaleAspectFill
        photoView.clipsToBounds = true
        photoView.backgroundColor = UIColor(white: 0.93, alpha: 1)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = UIColor(red: 0.07, green: 0.09, blue: 0.15, alpha: 1)
        titleLabel.numberOfLines = 2

        priceLabel.translatesAutoresizingMaskIntoConstraints = false
        priceLabel.font = .systemFont(ofSize: 18, weight: .bold)

        sellerLabel.translatesAutoresizingMaskIntoConstraints = false
        sellerLabel.font = .systemFont(ofSize: 11, weight: .regular)
        sellerLabel.textColor = UIColor(red: 0.42, green: 0.45, blue: 0.50, alpha: 1)

        // A local car's place ("Dublin, OH") on the price line, right-aligned.
        placeLabel.translatesAutoresizingMaskIntoConstraints = false
        placeLabel.font = .systemFont(ofSize: 12, weight: .regular)
        placeLabel.textColor = sellerLabel.textColor
        placeLabel.textAlignment = .right
        placeLabel.lineBreakMode = .byTruncatingTail
        placeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        priceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(photoView)
        addSubview(titleLabel)
        addSubview(priceLabel)
        addSubview(placeLabel)
        addSubview(sellerLabel)

        NSLayoutConstraint.activate([
            photoView.topAnchor.constraint(equalTo: topAnchor),
            photoView.leadingAnchor.constraint(equalTo: leadingAnchor),
            photoView.trailingAnchor.constraint(equalTo: trailingAnchor),
            photoView.heightAnchor.constraint(equalToConstant: 200),

            titleLabel.topAnchor.constraint(equalTo: photoView.bottomAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            priceLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            priceLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),

            placeLabel.firstBaselineAnchor.constraint(equalTo: priceLabel.firstBaselineAnchor),
            placeLabel.leadingAnchor.constraint(greaterThanOrEqualTo: priceLabel.trailingAnchor, constant: 8),
            placeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            sellerLabel.topAnchor.constraint(equalTo: priceLabel.bottomAnchor, constant: 6),
            sellerLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            sellerLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sellerLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])

        addGestureRecognizer(tapRecognizer)
        tapRecognizer.isEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    @objc private func tapped() { onTap?() }

    /// `place`: a local car's place, shown on the price line in place of the
    /// seller line.
    func configure(config: SellwildConfig, listing: SellwildListing, place: String? = nil) {
        titleLabel.text = listing.title
        priceLabel.text = Self.formatPrice(currency: listing.currency, price: listing.price)
        priceLabel.textColor = SellwildFeedView.parseColor(config.linkColor) ?? UIColor(red: 0.15, green: 0.39, blue: 0.92, alpha: 1)
        placeLabel.text = place
        sellerLabel.text = place == nil ? Self.formatSeller(listing.user) : nil
        loadImage(listing.photos?.first?.url)
    }

    /// Clear transient state before reuse (mirrors the old cell's prepareForReuse).
    func reset() {
        imageTask?.cancel()
        imageTask = nil
        currentImageURL = nil
        photoView.image = nil
        photoView.backgroundColor = UIColor(white: 0.93, alpha: 1)
    }

    private func loadImage(_ urlString: String?) {
        currentImageURL = urlString
        guard let s = urlString, !s.isEmpty else { return }
        if let cached = Self.cache.object(forKey: s as NSString) {
            photoView.image = cached
            return
        }
        if s.hasPrefix("data:") {
            // data: URI — decode synchronously off-thread, size-capped.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let bytes = Self.decodeDataURI(s), bytes.count <= SellwildSafeURL.maxImageBytes,
                      let image = UIImage(data: bytes) else { return }
                Self.cache.setObject(image, forKey: s as NSString)
                DispatchQueue.main.async {
                    guard let self = self, self.currentImageURL == s else { return }
                    self.photoView.image = image
                }
            }
            return
        }
        // http/https only (reject file://) — listing photo URLs are remote data.
        guard let url = SellwildSafeURL.imageURL(s) else { return }
        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data, data.count <= SellwildSafeURL.maxImageBytes, let image = UIImage(data: data) else { return }
            Self.cache.setObject(image, forKey: s as NSString)
            DispatchQueue.main.async {
                guard let self = self, self.currentImageURL == s else { return }
                self.photoView.image = image
            }
        }
        imageTask = task
        task.resume()
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 64
        return c
    }()

    private static func decodeDataURI(_ s: String) -> Data? {
        guard let comma = s.firstIndex(of: ",") else { return nil }
        let payload = String(s[s.index(after: comma)...])
        return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
    }

    private static func formatPrice(currency: String?, price: String?) -> String {
        guard let p = price, let value = Double(p) else { return "" }
        let sym: String
        switch currency?.uppercased() {
        case "EUR": sym = "€"
        case "GBP": sym = "£"
        default:    sym = "$"
        }
        return value.truncatingRemainder(dividingBy: 1) == 0
            ? "\(sym)\(Int(value))"
            : String(format: "%@%.2f", sym, value)
    }

    private static func formatSeller(_ user: SellwildUser?) -> String {
        guard let u = user else { return "sellwild.com" }
        let firstRaw = (u.firstName ?? "").trimmingCharacters(in: .whitespaces)
        let first = firstRaw.isEmpty ? "SELLER" : firstRaw.uppercased()
        let lastInit = (u.lastName ?? "").first.map { String($0).uppercased() }
        let name = lastInit.map { "\(first) \($0)." } ?? first
        return "\(name)  |  sellwild.com"
    }
}

// MARK: - ListingCardCell (thin wrapper hosting a SellwildListingCardView)

private final class ListingCardCell: UITableViewCell {
    static let reuseId = "SellwildFeedListingCardCell"

    private let cardView = SellwildListingCardView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        cardView.reset()
    }

    func configure(config: SellwildConfig, listing: SellwildListing, place: String?) {
        cardView.configure(config: config, listing: listing, place: place)
    }
}

// MARK: - AdRowCell (wraps SellwildAdView)

private final class AdRowCell: UITableViewCell, SellwildAdViewDelegate {
    static let reuseId = "SellwildFeedAdRowCell"

    private var adView: SellwildAdView?
    // Full-width listing fallback shown when the ad no-fills and no CMS house
    // IMAGE is configured — rendered with the SAME card as organic listings so
    // it's pixel-identical, and it grows the row to its natural height.
    private let fallbackCard = SellwildListingCardView()
    private var boundZoneId: String?
    private weak var owner: SellwildFeedView?
    private var config: SellwildConfig?
    /// The feed's own pick for this slot's house card.
    private var houseListing: SellwildListing?
    /// The listing the house card shows now; nil while the ad slot shows.
    private var shownHouseListing: SellwildListing?
    private var row = 0
    /// Drops a house card answer that came after the slot moved on.
    private var houseToken = 0
    // A CMS house IMAGE renders in-slot via the ad view (MREC), so when one is
    // configured we keep the fixed slot instead of the full-width listing card.
    private var hasHouseImage = false
    private var adConstraints: [NSLayoutConstraint] = []
    private var cardConstraints: [NSLayoutConstraint] = []
    // The ad slot starts at the placement's primary size and follows the
    // creative that actually rendered (`didRenderWithSize`): a bigger
    // multi-size win (e.g. 300x600 in a 300x250 placement) grows the row instead
    // of clipping, and a smaller one (320x50) shrinks it.
    private var adWidthConstraint: NSLayoutConstraint?
    private var adHeightConstraint: NSLayoutConstraint?
    private var adSlotSize: CGSize = .zero

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        fallbackCard.translatesAutoresizingMaskIntoConstraints = false
        fallbackCard.isHidden = true
        contentView.addSubview(fallbackCard)
        cardConstraints = [
            fallbackCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            fallbackCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            fallbackCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            fallbackCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
        ]
        fallbackCard.onTap = { [weak self] in
            guard let self, let listing = self.shownHouseListing else { return }
            self.owner?.handleListingTap(listing)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(config: SellwildConfig, adSize: AdSize, zoneId: String, owner: SellwildFeedView, row: Int,
                   houseListing: SellwildListing?, gpid: String?) {
        self.owner = owner
        self.config = config
        self.houseListing = houseListing
        self.row = row
        self.hasHouseImage = SellwildHouseAd.resolve(
            remoteValues: config.remoteValues, zoneId: zoneId, size: adSize.cgSize
        ) != nil
        if boundZoneId == zoneId, adView != nil {
            // Reused for the same zone: keep the ad view (and its refresh cadence).
            // Refresh the fallback content if it's currently showing.
            if !fallbackCard.isHidden { showHouseCard() }
            return
        }
        houseToken += 1
        boundZoneId = zoneId
        adView?.removeFromSuperview()

        let ad = SellwildAdView(config: config, adSize: adSize, zoneId: zoneId)
        // Share the feed's surface guard so firstAdViewed fires once for the whole
        // feed, not once per ad row (web parity).
        ad.firstAdViewedGuard = owner.firstAdViewedGuard
        // The feed owns the LISTING fallback (rendered full-width below); the ad
        // view only handles a house IMAGE backdrop in-slot, so don't hand it a
        // listing.
        ad.houseFallbackListing = nil
        // Inherit ad-stack from CDN config so feed ads respect AD_STACK / AD_STACK_BY_ZONE
        ad.adStackOverride = SellwildAdStack.resolve(
            remoteValues: config.remoteValues,
            zoneId: zoneId,
            override: nil
        )
        // Inject the feed-computed GPID (base, or base#n when the base repeats on
        // this screen). nil ⇒ the ad view auto-resolves the bare base from config.
        ad.gpidOverride = gpid
        ad.translatesAutoresizingMaskIntoConstraints = false
        ad.delegate = self
        contentView.addSubview(ad)
        adSlotSize = adSize.cgSize
        // Width yields to the row's width (priority 999 + the <= cap), so a
        // creative wider than the feed can't break the layout.
        let width = ad.widthAnchor.constraint(equalToConstant: adSlotSize.width)
        width.priority = UILayoutPriority(999)
        let height = ad.heightAnchor.constraint(equalToConstant: adSlotSize.height)
        adWidthConstraint = width
        adHeightConstraint = height
        adConstraints = [
            ad.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            ad.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            ad.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            ad.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor),
            width,
            height,
        ]
        adView = ad
        showAdSlot()   // start on the fixed ad slot; swap to the card only on no-fill
        ad.load()
    }

    /// The house card's listing and frame in `view`, while one shows.
    func shownHouseCard(in view: UIView) -> (SellwildListing, CGRect)? {
        guard let listing = shownHouseListing, !fallbackCard.isHidden else { return nil }
        return (listing, fallbackCard.convert(fallbackCard.bounds, to: view))
    }

    /// Show the fixed MREC ad slot (paid creative or in-slot house image).
    private func showAdSlot() {
        shownHouseListing = nil
        NSLayoutConstraint.deactivate(cardConstraints)
        fallbackCard.isHidden = true
        adView?.isHidden = false
        NSLayoutConstraint.activate(adConstraints)
    }

    /// Ask the feed which listing the house card shows (an extra car may
    /// take a moment), then show it; the ad slot stays until then.
    private func showHouseCard() {
        houseToken += 1
        let token = houseToken
        guard let owner = owner else { return showAdSlot() }
        owner.resolveHouseListing(row: row, fallback: houseListing) { [weak self] listing in
            guard let self = self, token == self.houseToken else { return }
            guard let listing = listing else { return self.showAdSlot() }
            self.showFallbackCard(listing)
        }
    }

    /// Swap to the full-width listing fallback and grow the row to fit it.
    private func showFallbackCard(_ listing: SellwildListing) {
        guard let config = config else { showAdSlot(); return }
        NSLayoutConstraint.deactivate(adConstraints)
        adView?.isHidden = true
        fallbackCard.configure(config: config, listing: listing, place: owner?.place(of: listing))
        fallbackCard.isHidden = false
        shownHouseListing = listing
        NSLayoutConstraint.activate(cardConstraints)
        owner?.houseCardShown(listing)
        owner?.handleHouseAdImpression(boundZoneId ?? "")
        owner?.reflowRowHeights()
    }

    // MARK: SellwildAdViewDelegate

    func sellwildAdViewDidLoad(_ adView: SellwildAdView) {
        // Paid creative filled — ensure the ad slot is showing (shrinks the row
        // back if a fallback card had grown it).
        let wasCard = !fallbackCard.isHidden
        houseToken += 1
        showAdSlot()
        if wasCard { owner?.reflowRowHeights() }
    }

    func sellwildAdView(_ adView: SellwildAdView, didReceiveImpressionForZoneId zoneId: String) {
        owner?.handleAdImpression(zoneId)
    }

    func sellwildAdView(_ adView: SellwildAdView, didRenderWithSize size: CGSize) {
        // Fit the slot to the creative that rendered (multi-size win, refresh to
        // a different size, native template height) and reflow the row.
        let next = SellwildAdSizes.feedSlotSize(rendered: size, current: adSlotSize)
        guard next != adSlotSize else { return }
        adSlotSize = next
        adWidthConstraint?.constant = next.width
        adHeightConstraint?.constant = next.height
        if fallbackCard.isHidden { owner?.reflowRowHeights() }
    }

    func sellwildAdView(_ adView: SellwildAdView, didRecordHouseImpressionForZoneId zoneId: String) {
        // Fired when the ad view's own house IMAGE backdrop shows on no-fill.
        owner?.handleHouseAdImpression(zoneId)
    }

    func sellwildAdView(_ adView: SellwildAdView, didFailWithError error: Error) {
        // No-fill. A CMS house image (if any) renders in-slot via the ad view, so
        // keep the fixed slot; otherwise show the full-width listing fallback.
        if shownHouseListing != nil && !fallbackCard.isHidden {
            // Another no-fill while the house card shows: it stays, and counts again.
            owner?.handleHouseAdImpression(boundZoneId ?? "")
        } else if hasHouseImage || (houseListing == nil && owner?.hasHouseCars != true) {
            showAdSlot()
        } else {
            showHouseCard()
        }
    }

    func sellwildAdViewDidRecordClick(_ adView: SellwildAdView) {
        if let z = boundZoneId { owner?.handleAdClick(z) }
    }
}
