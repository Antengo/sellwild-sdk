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

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let refreshControl = UIRefreshControl()
    private let apiClient = SellwildAPIClient()
    /// One guard for the whole feed surface — shared across every ad row so
    /// `view` and `firstAdViewed` fire once per feed mount, not once per row (web
    /// parity). A new feed instance (screen mount) gets a fresh guard and fires
    /// again. `AdRowCell` reads it via `owner`.
    /// See `SellwildFirstAdViewedGuard`.
    let firstAdViewedGuard = SellwildFirstAdViewedGuard(surface: .feed)
    private let viewSeenWatch = SellwildSeenWatch()
    /// When the current listings fetch started, for the detailed `listingsLoaded`.
    private var loadStartedAt: Date?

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
        // MOBILE_FEED_ADS_BEFORE_LISTINGS: show the first ad rows now, among
        // stand-ins for the listings, so their auctions don't wait for the
        // listings fetch. Off (default): the header alone, as before.
        // The stand-in rows hold ads, which can load before the host calls load().
        if adsBeforeListings { sendView() }
        rows = adsBeforeListings ? placeholderRows() : [.header]
        tableView.reloadData()
    }

    /// MOBILE_BANNER_POS, read once per config rather than on every cell.
    fileprivate lazy var sendsBannerPos = SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyBannerPos)

    private var adsBeforeListings: Bool {
        SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyFeedAdsBeforeListings)
    }

    /// The first ad rows among listing stand-ins (see the static
    /// `placeholderRows`), with the GPIDs those ad rows have in the full feed.
    private func placeholderRows() -> [Row] {
        let full = Self.buildRows(schedule: schedule, listings: [], config: config, placeholders: true)
        let top = Self.placeholderRows(schedule: schedule, config: config)
        gpidByRowIndex = computeGpids(for: full).filter { $0.key < top.count }
        return top
    }

    required init?(coder: NSCoder) { fatalError("Use init(config:)") }

    // MARK: Public API

    /// The feed's one `view` event, then `viewSeen` once it has been on screen.
    private func sendView() {
        SellwildAPIClient.shared.applyEventSettings(config)
        if let view = firstAdViewedGuard.viewEvent(from: .feed) { SellwildAPIClient.shared.sendEvent(view) }
        // Not tied to `view`: an ad row's request may have sent that one.
        guard !watchesSeen else { return }
        watchesSeen = true
        viewSeenWatch.start(self) { [weak self] in
            SellwildAPIClient.shared.sendEvent(ifAny: self?.firstAdViewedGuard.seenEvent())
        }
    }

    private var watchesSeen = false

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        viewSeenWatch.windowChanged()
    }

    /// Swap the config and re-derive the schedule without kicking off a fetch.
    public func update(config: SellwildConfig) {
        self.config = config
        self.schedule = Self.normalizeSchedule(config.col1)
        sendsBannerPos = SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyBannerPos)
        applyTheme()
        rebuildRows()
    }

    /// Fetch listings and render the feed.
    public func load() {
        sendView()
        NSLog("[Sellwild] load() partner=%@ col1=%@ listingsUrl=%@",
              config.partnerCode, config.col1 ?? "(nil)", config.effectiveListingsUrl)
        refreshControl.beginRefreshing()
        loadStartedAt = Date()
        apiClient.fetchListings(config: config) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.refreshControl.endRefreshing()
                switch result {
                case .success(let response):
                    NSLog("[Sellwild] fetchListings success count=%d schedule=%@",
                          response.listings.count, self.schedule)
                    self.applyLocalizedDispersion(primary: response.listings)
                case .failure(let error):
                    NSLog("[Sellwild] fetchListings FAILED: %@", error.localizedDescription)
                    SellwildAPIClient.shared.sendEvent(
                        ifAny: self.firstAdViewedGuard.listingsErrorEvent(error.localizedDescription)
                    )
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
    }

    // MARK: Localized dispersion

    /// After the primary fetch, optionally disperse geo-based secondary
    /// listings into the feed before rendering. When the integration is off,
    /// no state resolves, or the secondary fetch fails, 404s or takes longer than
    /// `SellwildLocalizedListings.maxWait`, the primary feed renders unchanged.
    /// Runs on the main thread.
    private func applyLocalizedDispersion(primary: [SellwildListing]) {
        guard let integration = SellwildLocalizedListings.resolve(config: config) else {
            finishLoad(with: primary)
            return
        }
        let everyN = SellwildLocalizedListings.everyN(frequencyPercent: integration.frequency)
        guard everyN > 0,
              let state = SellwildLocalizedListings.resolveState(integration, geoState: SellwildGeoStore.current?.state),
              let url = SellwildLocalizedListings.buildCacheURL(integration, state: state) else {
            finishLoad(with: primary)
            return
        }

        NSLog("[Sellwild] localized listings state=%@ everyN=%d url=%@", state, everyN, url.absoluteString)
        SellwildLocalizedListings.firstAnswer(fetch: { done in
            apiClient.fetchCacheListings(url: url, completion: done)
        }, completion: { [weak self] secondary in
            guard let self = self else { return }
            guard let secondary = secondary else {
                NSLog("[Sellwild] localized listings skipped: failed or too slow")
                self.finishLoad(with: primary)
                return
            }
            let merged = SellwildLocalizedListings.merge(primary: primary, secondary: secondary, everyN: everyN)
            NSLog("[Sellwild] localized merge primary=%d secondary=%d merged=%d",
                  primary.count, secondary.count, merged.count)
            self.finishLoad(with: merged)
        })
    }

    private func finishLoad(with listings: [SellwildListing]) {
        self.listings = listings
        SellwildAPIClient.shared.sendDetail(SellwildEvent(
            event: "listingsLoaded",
            attributes: firstAdViewedGuard.attributes.merging([
                "count": "\(listings.count)",
                "ms": "\(max(0, Int(Date().timeIntervalSince(loadStartedAt ?? Date()) * 1000)))",
            ]) { $1 }
        ))
        self.rebuildRows()
        NSLog("[Sellwild] rebuildRows -> rowCount=%d", self.rows.count)
        self.delegate?.sellwildFeedDidLoad(self)
        // Reliable "listings bound" signal (count == 0 ⇒ empty/header-only).
        self.delegate?.sellwildFeed(self, didBecomeReadyWithListingCount: self.listings.count)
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
        let showsPlaceholders = rows.contains { if case .placeholder = $0 { return true } else { return false } }
        guard rows.count <= 1 || showsPlaceholders else { return }
        rebuildRows()
        NSLog("[Sellwild] listings failed; ads-only rows -> rowCount=%d", rows.count)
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
        tableView.register(PlaceholderCell.self, forCellReuseIdentifier: PlaceholderCell.reuseId)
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

    /// What the header sits on, or `nil` to leave its colors alone.
    private var headerBackdrop: UIColor? {
        SellwildTextContrast.backdrop(ownBackground: tableView.backgroundColor,
                                      darkMode: colorMode.isDark(traitCollection.userInterfaceStyle))
    }

    private func applyHeaderColors() {
        for case let header as HeaderCell in tableView.visibleCells {
            header.applyColors(config: config, backdrop: headerBackdrop)
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyHeaderColors()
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
        /// A blank stand-in for the nth listing, shown until listings arrive
        /// (MOBILE_FEED_ADS_BEFORE_LISTINGS only).
        case placeholder(Int)
        case gamAd(zoneId: String)
        case directAd(zoneId: String)
        case banner(zoneId: String)
    }

    private func rebuildRows() {
        let old = rows
        rows = buildRows()
        gpidByRowIndex = computeGpids(for: rows)
        // MOBILE_FEED_ADS_BEFORE_LISTINGS: take out and put in only the rows
        // that changed, so the ad rows already on screen keep their cells and
        // their ads. Anything unexpected falls back to a full reload.
        guard adsBeforeListings,
              tableView.window != nil,
              tableView.numberOfRows(inSection: 0) == old.count,
              let changes = SellwildFeedDiff.changes(old: Self.keys(old), new: Self.keys(rows))
        else {
            tableView.reloadData()
            return
        }
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates({
                tableView.deleteRows(at: changes.removed.map { IndexPath(row: $0, section: 0) }, with: .none)
                tableView.insertRows(at: changes.inserted.map { IndexPath(row: $0, section: 0) }, with: .none)
            })
        }
        // Kept ad rows: configure in place so they pick up their new row and a
        // listing to fall back on.
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard indexPath.row < rows.count,
                  let cell = tableView.cellForRow(at: indexPath) as? AdRowCell else { continue }
            configureAdCell(cell, at: indexPath)
        }
    }

    /// How many listing stand-ins `placeholderRows` shows.
    static let placeholderListings = 4

    /// The top of the feed before any listing has arrived: the schedule's rows
    /// with a blank stand-in for each listing, cut off after
    /// `placeholderListings` of them. Just the header when that stretch holds
    /// no ad row, since the only point is to start those ads early.
    static func placeholderRows(
        schedule: String,
        config: SellwildConfig,
        count: Int = placeholderListings
    ) -> [Row] {
        let full = buildRows(schedule: schedule, listings: [], config: config, placeholders: true)
        let cut = full.firstIndex { row in
            if case .placeholder(let n) = row { return n >= count }
            return false
        }
        let top = Array(full[..<(cut ?? full.count)])
        let hasAd = top.contains { row in
            switch row {
            case .gamAd, .directAd, .banner: return true
            default: return false
            }
        }
        return hasAd && count > 0 ? top : [.header]
    }

    /// A name for each row that stays the same while the row does: ad rows by
    /// their order among the ads (and zone), listings by id, stand-ins by
    /// number. Used by `SellwildFeedDiff`.
    static func keys(_ rows: [Row]) -> [String] {
        var ad = 0
        var seen: [String: Int] = [:]
        return rows.map { row in
            switch row {
            case .header:
                return "header"
            case .listing(let listing):
                let n = (seen[listing.id] ?? 0) + 1
                seen[listing.id] = n
                return "listing:\(listing.id)#\(n)"
            case .placeholder(let n):
                return "placeholder:\(n)"
            case .gamAd(let zone):
                defer { ad += 1 }
                return "ad:\(ad):G:\(zone)"
            case .directAd(let zone):
                defer { ad += 1 }
                return "ad:\(ad):D:\(zone)"
            case .banner(let zone):
                defer { ad += 1 }
                return "ad:\(ad):B:\(zone)"
            }
        }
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
        config: SellwildConfig,
        placeholders: Bool = false
    ) -> [Row] {
        var out: [Row] = [.header]
        var placeholderCount = 0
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
                if placeholders {
                    out.append(.placeholder(placeholderCount))
                    placeholderCount += 1
                } else if let listing = listingsIter.next() {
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
        SellwildAPIClient.shared.sendEvent(ifAny: SellwildSurfaceEvents.listingClick(listing))
        let handled = delegate?.sellwildFeed(self, didTapListing: listing) ?? false
        if !handled {
            openURL(listing.tapURL(partnerCode: config.partnerCode, bhTag: config.bhTag))
        }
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
            cell.applyColors(config: config, backdrop: headerBackdrop)
            return cell
        case .listing(let listing):
            let cell = tableView.dequeueReusableCell(withIdentifier: ListingCardCell.reuseId, for: indexPath) as! ListingCardCell
            cell.configure(config: config, listing: listing)
            return cell
        case .placeholder:
            return tableView.dequeueReusableCell(withIdentifier: PlaceholderCell.reuseId, for: indexPath)
        case .gamAd, .directAd, .banner:
            let cell = tableView.dequeueReusableCell(withIdentifier: AdRowCell.reuseId, for: indexPath) as! AdRowCell
            configureAdCell(cell, at: indexPath)
            return cell
        }
    }

    fileprivate func configureAdCell(_ cell: AdRowCell, at indexPath: IndexPath) {
        switch rows[indexPath.row] {
        case .gamAd(let zone), .directAd(let zone):
            // MREC can house-backfill with a listing when no CMS image is set.
            cell.configure(config: config, adSize: .mrec300x250, zoneId: zone, owner: self,
                           houseListing: houseListing(for: indexPath.row),
                           gpid: gpidByRowIndex[indexPath.row], row: indexPath.row)
        case .banner(let zone):
            // 320x50 is too small for a listing card — CMS house image only.
            cell.configure(config: config, adSize: .banner320x50, zoneId: zone, owner: self,
                           houseListing: nil,
                           gpid: gpidByRowIndex[indexPath.row], row: indexPath.row)
        default:
            break
        }
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if case .listing(let listing) = rows[indexPath.row] {
            handleListingTap(listing)
        }
    }
}

// MARK: - PlaceholderCell (blank stand-in for a listing that has not arrived)

private final class PlaceholderCell: UITableViewCell {
    static let reuseId = "SellwildFeedPlaceholderCell"

    /// About the height of a listing card, so the feed barely moves when the
    /// listings replace their stand-ins.
    private static let height: CGFloat = 280

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        let height = contentView.heightAnchor.constraint(equalToConstant: Self.height)
        height.priority = UILayoutPriority(999)
        height.isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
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
        self.onTitleTap = onTitleTap
        self.onPoweredByTap = onPoweredByTap
    }

    /// Configured colors, swapped for light or dark text where they can't be
    /// read on `backdrop`.
    func applyColors(config: SellwildConfig, backdrop: UIColor?) {
        titleLabel.textColor = SellwildTextContrast.readable(
            SellwildFeedView.parseColor(config.titleColor) ?? .white, on: backdrop)
        poweredByLabel.textColor = SellwildTextContrast.readable(
            SellwildFeedView.parseColor(config.linkColor) ?? UIColor(white: 0.7, alpha: 1), on: backdrop)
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

        addSubview(photoView)
        addSubview(titleLabel)
        addSubview(priceLabel)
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
            priceLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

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

    func configure(config: SellwildConfig, listing: SellwildListing) {
        titleLabel.text = listing.title
        priceLabel.text = Self.formatPrice(currency: listing.currency, price: listing.price)
        priceLabel.textColor = SellwildFeedView.parseColor(config.linkColor) ?? UIColor(red: 0.15, green: 0.39, blue: 0.92, alpha: 1)
        sellerLabel.text = Self.formatSeller(listing.user)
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

    func configure(config: SellwildConfig, listing: SellwildListing) {
        cardView.configure(config: config, listing: listing)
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
    // The feed row this cell last showed. Cells are reused, rows are not: the
    // refresh cap and the GPID belong to the row.
    private var boundRow: Int?
    private weak var owner: SellwildFeedView?
    private var config: SellwildConfig?
    private var houseListing: SellwildListing?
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
            guard let self, let listing = self.houseListing else { return }
            self.owner?.handleListingTap(listing)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(config: SellwildConfig, adSize: AdSize, zoneId: String, owner: SellwildFeedView,
                   houseListing: SellwildListing?, gpid: String?, row: Int) {
        self.owner = owner
        self.config = config
        self.houseListing = houseListing
        self.hasHouseImage = SellwildHouseAd.resolve(
            remoteValues: config.remoteValues, zoneId: zoneId, size: adSize.cgSize
        ) != nil
        if boundZoneId == zoneId, adView != nil {
            // Reused for the same zone: keep the ad view (and its refresh cadence).
            // For another row of that zone, the row gets its own refresh cap and
            // GPID; the same row again (a reload) changes nothing.
            if boundRow != row {
                boundRow = row
                adView?.bannerPosition = SellwildAdRules.bannerPosition(enabled: owner.sendsBannerPos, rowIndex: row)
                adView?.feedRow = row
                adView?.beginNewPlacement(gpid: gpid)
            }
            // Refresh the fallback content if it's currently showing.
            if !fallbackCard.isHidden, let listing = houseListing {
                fallbackCard.configure(config: config, listing: listing)
            }
            return
        }
        boundZoneId = zoneId
        boundRow = row
        adView?.removeFromSuperview()

        let ad = SellwildAdView(config: config, adSize: adSize, zoneId: zoneId)
        // Share the feed's surface guard so firstAdViewed fires once for the whole
        // feed, not once per ad row (web parity).
        ad.firstAdViewedGuard = owner.firstAdViewedGuard
        ad.feedRow = row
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
        ad.bannerPosition = SellwildAdRules.bannerPosition(enabled: owner.sendsBannerPos, rowIndex: row)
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

    /// Show the fixed MREC ad slot (paid creative or in-slot house image).
    private func showAdSlot() {
        NSLayoutConstraint.deactivate(cardConstraints)
        fallbackCard.isHidden = true
        adView?.isHidden = false
        NSLayoutConstraint.activate(adConstraints)
    }

    /// Swap to the full-width listing fallback and grow the row to fit it.
    private func showFallbackCard() {
        guard let listing = houseListing, let config = config else { showAdSlot(); return }
        NSLayoutConstraint.deactivate(adConstraints)
        adView?.isHidden = true
        fallbackCard.configure(config: config, listing: listing)
        fallbackCard.isHidden = false
        NSLayoutConstraint.activate(cardConstraints)
        owner?.handleHouseAdImpression(boundZoneId ?? "")
        SellwildAPIClient.shared.sendDetail(owner?.firstAdViewedGuard.houseAdImpression(
            row: boundRow, zoneId: boundZoneId ?? "", size: adView?.adSize.cgSize ?? .zero, listingId: listing.id
        ))
        owner?.reflowRowHeights()
    }

    // MARK: SellwildAdViewDelegate

    func sellwildAdViewDidLoad(_ adView: SellwildAdView) {
        // Paid creative filled — ensure the ad slot is showing (shrinks the row
        // back if a fallback card had grown it).
        let wasCard = !fallbackCard.isHidden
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
        if hasHouseImage || houseListing == nil {
            showAdSlot()
        } else {
            showFallbackCard()
        }
    }

    func sellwildAdViewDidRecordClick(_ adView: SellwildAdView) {
        if let z = boundZoneId { owner?.handleAdClick(z) }
    }
}
