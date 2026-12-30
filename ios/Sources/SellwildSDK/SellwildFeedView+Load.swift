import UIKit

// SellwildFeedView's feed load, drawn in steps so a slow or dead host never
// holds the ads back (spec/FEED-PARITY.md section 8.3). `SellwildFeedRun`
// decides when; this draws:
//   1. No cards yet: the ad rows alone, when nothing else is on screen.
//   2. The cards (slices or feed file), with the ad rows. They take the place
//      of the last load's, or join ad rows drawn alone.
//   3. The sports and cars, mixed in once below the last row the reader has
//      had on screen. Every ad row stays.
// A load that fails leaves what is on screen, and the load it belongs to, alone.
extension SellwildFeedView {

    /// Fetch listings and render the feed. A failed fetch is reported by the
    /// API client; the feed only passes it to the delegate (FAILURES.md 9).
    public func load() {
        sendView()
        run?.cancel()
        let startedAt = Date()
        if firstListingTimer == nil { firstListingTimer = SellwildTiming.start("feed.firstListing") }
        let config = self.config
        SellwildLog.debug("[Sellwild] feed load() partner=\(config.partnerCode) col1=\(config.col1 ?? "(nil)") "
                          + "listingsUrl=\(config.effectiveListingsUrl)")
        refreshControl.beginRefreshing()
        let apiClient = self.apiClient
        let run = SellwildFeedRun(
            config: config, loader: feedLoader, scheduler: environment.scheduler,
            geoState: { SellwildGeoStore.current?.state },
            askFeed: { firstMiss, done in
                apiClient.fetchListings(config: config, onFirstMiss: firstMiss, completion: { result in
                    DispatchQueue.main.async { done(result) }
                })
            },
            draws: SellwildFeedRun.Draws(
                adsAlone: { [weak self] in self?.drawAdsAlone() },
                cards: { [weak self] in self?.draw($0, config: config, startedAt: startedAt) },
                mix: { [weak self] in self?.mixIn($0) },
                read: { [weak self] in self?.exposure?.noteRead($0, $1) },
                failed: { [weak self] in self?.loadFailed($0) }))
        self.run = run
        run.start()
    }

    /// With nothing on screen yet, show the ad rows now. Stand-ins
    /// (MOBILE_FEED_ADS_BEFORE_LISTINGS) already hold ad rows, and keep
    /// waiting with them.
    private func drawAdsAlone() {
        if rows.count <= 1 { rebuildRows() }
    }

    /// The load's cards, with the ad rows.
    private func draw(_ load: SellwildFeedLoad, config: SellwildConfig, startedAt: Date) {
        refreshControl.endRefreshing()
        // The last load ends as this one takes its place on screen.
        exposure?.sendFeedView()
        exposure = SellwildFeedExposure(load: load, config: config)
        houseCars = load.houseCars
        houseCards = [:]
        viewableTracker.reset()
        listings = load.listings
        // Ad rows without listings, from this load or one that failed, stay as
        // they are. What was seen of them says nothing about the cards that
        // now go between them: the count of seen rows starts here.
        let joinsAds = rows.count > 1 && !hasListingRows
        shownRows = []
        rebuildRows(joinsAds ? .joinAds : .replace)
        if joinsAds { noteShownRows() }
        sendListingsLoaded(since: startedAt)
        SellwildLog.debug("[Sellwild] feed rows=\(rows.count) listings=\(listings.count)")
        delegate?.sellwildFeedDidLoad(self)
        // Reliable "listings bound" signal (count == 0 ⇒ empty/header-only).
        delegate?.sellwildFeed(self, didBecomeReadyWithListingCount: listings.count)
        updateViewableTimer()
    }

    /// The sports and cars that came in time, below what the reader has seen.
    private func mixIn(_ files: [SellwildLocalFile]) {
        guard let exposure else { return }
        noteShownRows()
        let kept = Array(rows.prefix(keptRows))
        var load = exposure.load
        load.mix(files, kept: kept.filter(\.isListing).count, rng: feedLoader.rng)
        guard load.listings.count != listings.count else { return }
        exposure.mixed(load)
        listings = load.listings
        // Listings that still wait to join their ads take the local ones along.
        rebuildRows(hasListingRows ? .mixBelow(kept.count) : .joinAds)
    }

    private func loadFailed(_ error: Error) {
        refreshControl.endRefreshing()
        SellwildAPIClient.shared.sendEvent(
            ifAny: firstAdViewedGuard.listingsErrorEvent(error.localizedDescription)
        )
        delegate?.sellwildFeed(self, didFailWithError: error.localizedDescription)
        // A listings failure must not take the ads down with it. If nothing but
        // the header, or listing stand-ins, is on screen (first load failed),
        // the ad rows are drawn without listings. This is NOT a successful
        // load: neither `sellwildFeedDidLoad` nor `didBecomeReadyWithListingCount`
        // fires. Rows already there stay untouched (no reload, so on-screen ads
        // aren't torn down) until a load succeeds.
        if rows.count <= 1 || showsPlaceholders { rebuildRows() }
    }

    // MARK: What the reader has seen

    /// The rows from the top to the last one the reader has had on screen.
    private var keptRows: Int {
        (rowKeys.lastIndex(where: shownRows.contains) ?? -1) + 1
    }

    /// Remember the rows on screen now. The table says when it shows a row,
    /// but not when a host scrolls the whole feed (`scrollEnabled` off).
    func noteShownRows() {
        guard window != nil else { return }
        for cell in tableView.visibleCells {
            _ = tableView.indexPath(for: cell).map { noteShown(cell, row: $0.row) }
        }
    }

    /// Remember `row` if any of its cell is inside the feed and the window.
    func noteShown(_ cell: UITableViewCell, row: Int) {
        guard let window = window, rowKeys.indices.contains(row) else { return }
        let screen = window.bounds.intersection(convert(bounds, to: window))
        if tableView.convert(cell.frame, to: window).intersects(screen) { shownRows.insert(rowKeys[row]) }
    }
}
