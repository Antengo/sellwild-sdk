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
    /// Fires once per successful load, when the listings are on the feed, with
    /// how many there are. Sports and cars that answer later are mixed in below
    /// what the reader has seen and are not in the count; they never fill an
    /// empty feed. `count == 0` ⇒ empty / header-only
    /// render. Unlike `sellwildFeedDidLoad` (which also fires on empty), this
    /// reliably reflects whether listings were attached. Parity with Android `Listener.onFeedReady(listingCount)`.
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
    /// `UIScrollView` (single-scroll pages, e.g. alongside another content feed).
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

    private(set) var schedule: String
    /// Set by the feed load (SellwildFeedView+Load.swift).
    var listings: [SellwildListing] = []
    /// Built in SellwildFeedView+Rows.swift.
    var rows: [Row] = [.header] { didSet { rowKeys = SellwildFeedLayout.keys(rows) } }
    /// Each row's name, the same while the row is (`SellwildFeedLayout.keys`).
    private(set) var rowKeys = ["header"]
    /// What the rows need beside themselves (SellwildFeedView+Rows.swift).
    var rowState = RowState()
    /// MOBILE_BANNER_POS, read once per config rather than on every cell.
    private(set) lazy var sendsBannerPos = SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyBannerPos)

    let tableView = UITableView(frame: .zero, style: .plain)
    let refreshControl = UIRefreshControl()
    let environment: Environment
    let apiClient: SellwildAPIClient
    /// One guard for the whole feed surface — shared across every ad row so
    /// `view` and `firstAdViewed` fire once per feed mount, not once per row (web
    /// parity). A new feed instance (screen mount) gets a fresh guard and fires
    /// again. Internal so `SellwildFeedAdRowCell` can read it via `owner`.
    /// See `SellwildFirstAdViewedGuard`.
    let firstAdViewedGuard = SellwildFirstAdViewedGuard(surface: .feed)
    let viewSeenWatch = SellwildSeenWatch()
    /// `viewSeenWatch` was started.
    var watchesSeen = false

    /// Reads each feed load's slices, sports and cars.
    private(set) lazy var feedLoader = SellwildFeedLoader(fetcher: environment.makeFeedFetcher(),
                                                          uid: SellwildSession.shared.uid)
    /// The counts of the feed load on screen for its events; nil before the first.
    var exposure: SellwildFeedExposure?
    /// The current `load()`, until the next one takes its place.
    var run: SellwildFeedRun?
    /// The rows the reader has had on screen since the cards went up, by name (`rowKeys`).
    var shownRows = Set<String>()
    var viewableTracker = SellwildViewableTracker()
    private var viewableTimer: Timer?
    private(set) var appActive = true
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// The extra car files of the feed load on screen, for house cards.
    var houseCars: SellwildHouseCars?
    /// Its house cards, by the ad row's name (SellwildFeedView+House.swift).
    var houseCards: [String: HouseCard] = [:]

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
        showPlaceholderRows()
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
        sendsBannerPos = SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyBannerPos)
        applyTheme()
        rebuildRows()
    }

    /// feed.firstListing: from the first load to the first listing on screen,
    /// once per process.
    var firstListingTimer: (() -> Double)?
    private var countedInWindow = false

    private func firstListingShown() {
        guard let timer = firstListingTimer else { return }
        firstListingTimer = nil
        if SellwildTiming.claimOnce("feed.firstListing") { _ = timer() }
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
        run?.cancel()
        // The end of the feed load on screen, for a host that let go of the feed.
        exposure?.sendFeedView()
        contentSizeObservation?.invalidate()
        viewableTimer?.invalidate()
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if (window != nil) != countedInWindow {
            countedInWindow = window != nil
            SellwildViews.feedView(attached: countedInWindow)
        }
        viewSeenWatch.windowChanged()
        if window == nil { readerLeft() } else { cameOnScreen() }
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
        for cell in [SellwildFeedHeaderCell.self, SellwildFeedListingCardCell.self,
                     SellwildFeedPlaceholderCell.self, SellwildFeedAdRowCell.self]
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

    /// Every tap sends one event, also one the host handles itself.
    func handleListingTap(_ listing: SellwildListing) {
        let tag = exposure?.tag ?? .base(rv: nil)
        let rules = config.linkRules
        SellwildAPIClient.shared.sendEvent(ifAny: SellwildFeedEvents.click(listing: listing, config: config,
                                                                          tag: tag, rules: rules))
        let resolved = SellwildListingLinks.listingUrl(
            listing, tag: tag, partnerCode: SellwildFeedEvents.partnerCode(config), bhTag: config.bhTag,
            rules: rules)
        let url = SellwildListingLinks.withWidgetUid(resolved.url, uid: SellwildSession.shared.linkUid ?? "")
        // The host can start another load as it handles the tap: the click is this one's.
        let exposure = self.exposure
        let handled = delegate?.sellwildFeed(self, didTapListing: listing) == true
        // The feedView counts it too, unless the feed was to open it and cannot
        // (reported by openURL).
        var opens = true
        if case .failure = SellwildFeedLayout.openTarget(url) { opens = false }
        if handled || opens { exposure?.noteClick(listing.id, url: url) }
        guard !handled else { return }
        if let failure = resolved.failure { SellwildFailureLogReporter.shared.report(failure) }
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
}

// MARK: - Viewability and events

extension SellwildFeedView {

    private func observeLifecycle() {
        let center = NotificationCenter.default
        let watch: [(Notification.Name, (SellwildFeedView) -> Void)] = [
            (UIApplication.didEnterBackgroundNotification, { $0.readerLeft() }),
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
    func updateViewableTimer() {
        let run = window != nil && appActive && exposure != nil
        if run, viewableTimer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.sampleViewable() }
            RunLoop.main.add(timer, forMode: .common)
            viewableTimer = timer
        } else if !run {
            viewableTimer?.invalidate()
            viewableTimer = nil
            _ = viewableTracker.update(ratios: [:], now: SellwildClock.uptime(), active: false)
        }
    }

    /// One viewability sample (the timer's tick): each card's share on
    /// screen. Nothing while the feed has no load or no window.
    func sampleViewable() {
        noteShownRows()
        guard let exposure = exposure, let window = window else { return }
        var ratios: [String: Double] = [:]
        var keys: [String] = []
        if !isHidden && alpha > 0.01 {
            let visible = window.bounds.intersection(convert(bounds, to: window))
            for cell in tableView.visibleCells.sorted(by: { $0.frame.minY < $1.frame.minY }) {
                guard let card = shownCard(cell, in: window), let id = SellwildJSValue.listingId(card.0) else {
                    continue
                }
                // A house card is timed apart from a listing card of the same listing.
                let key = (cell is SellwildFeedAdRowCell ? Self.houseKey : "") + id
                keys.append(key)
                let r = SellwildViewableTracker.visibleRatio(card: card.1, visible: visible)
                ratios[key] = max(ratios[key] ?? 0, r)
            }
        }
        let viewable = viewableTracker.update(ratios: ratios, now: SellwildClock.uptime(), active: appActive)
        for key in keys where viewable.contains(key) {
            let inHouseCard = key.hasPrefix(Self.houseKey)
            exposure.noteViewable(inHouseCard ? String(key.dropFirst(Self.houseKey.count)) : key,
                                  inHouseCard: inHouseCard)
        }
    }

    private static let houseKey = "house:"

    /// The listing a visible cell shows and its frame in `window`: a
    /// listing card, or an ad row's house card. Nil for any other cell.
    private func shownCard(_ cell: UITableViewCell, in window: UIWindow) -> (SellwildListing, CGRect)? {
        if let ad = cell as? SellwildFeedAdRowCell { return ad.shownHouseCard(in: window) }
        guard let row = tableView.indexPath(for: cell)?.row, row < rows.count,
              case .listing(let listing) = rows[row] else { return nil }
        return (listing, cell.convert(cell.bounds, to: window))
    }

    /// The app went to the background, or the feed left the screen: the
    /// feedView goes if the reader has seen or tapped anything. Else it waits:
    /// a reader who comes back can still count, and a load has one feedView.
    private func readerLeft() {
        if exposure?.hasCounts == true { exposure?.sendFeedView() }
    }

    /// A listing card was drawn: it counts as a card of its file.
    func listingDrawn(_ listing: SellwildListing) {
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
        case .placeholder:
            guard let cell = dequeue(SellwildFeedPlaceholderCell.self, for: indexPath, in: tableView) else {
                return UITableViewCell()
            }
            cell.configure()
            return cell
        case .gamAd, .directAd, .banner:
            guard let cell = dequeueAdCell(for: indexPath, in: tableView) else {
                return UITableViewCell()
            }
            configureAdCell(cell, row: indexPath.row)
            return cell
        }
    }

    /// UIKit can make a cell ahead of time and show it after a new feed load
    /// kept its row (SellwildFeedView+Rows.swift), so showing one counts too.
    public func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        rowDrawn(indexPath.row)
        noteShown(cell, row: indexPath.row)
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .listing(let listing) = rows[indexPath.row] {
            handleListingTap(listing)
        }
    }
}
