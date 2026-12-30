import UIKit

// SellwildFeedView's feed load, drawn in steps so a slow or dead host never
// holds the ads back (spec/FEED-PARITY.md section 8.3):
//   1. The feed file answers: its listings and the ad rows are drawn at once.
//   2. The slices, sports and cars answer: they are mixed in below the last
//      row the reader has had on screen. Every ad row stays.
//   3. The feed file's first try misses: the ad rows are drawn alone while it
//      is tried again; the listings then join them.
extension SellwildFeedView {

    /// How far one `load()` has come.
    struct LoadProgress {
        /// When the listings fetch started, for the detailed `listingsLoaded`.
        var startedAt = Date()
        /// The delegate has heard that the feed loaded.
        var announced = false
        /// The rows the reader has had on screen, by name (`rowKeys`).
        var shown = Set<String>()
    }

    /// Fetch listings and render the feed. A failed fetch is reported by the
    /// API client; the feed only passes it to the delegate (FAILURES.md 9).
    public func load() {
        // A new feed load ends the last one: its feedView goes now.
        sendFeedView()
        sendView()
        loadGeneration += 1
        progress = LoadProgress()
        let generation = loadGeneration
        if firstListingTimer == nil { firstListingTimer = SellwildTiming.start("feed.firstListing") }
        let config = self.config
        SellwildLog.debug("[Sellwild] feed load() partner=\(config.partnerCode) col1=\(config.col1 ?? "(nil)") "
                          + "listingsUrl=\(config.effectiveListingsUrl)")
        refreshControl.beginRefreshing()
        apiClient.fetchListings(config: config, onFirstMiss: { [weak self] in
            self?.firstTryMissed(generation: generation)
        }, completion: { [weak self] result in
            DispatchQueue.main.async { self?.listingsFetched(result, config: config, generation: generation) }
        })
    }

    /// The listings are being tried once more: with nothing on screen yet,
    /// show the ad rows now. Stand-ins (MOBILE_FEED_ADS_BEFORE_LISTINGS)
    /// already hold ad rows, and keep waiting with them.
    private func firstTryMissed(generation: Int) {
        guard generation == loadGeneration, rows.count <= 1 else { return }
        rebuildRows()
    }

    private func listingsFetched(_ result: Result<SellwildListingsResponse, Error>, config: SellwildConfig,
                                 generation: Int) {
        guard generation == loadGeneration else { return }
        refreshControl.endRefreshing()
        switch result {
        case .success(let response):
            draw(feedLoader.firstDraw(primary: response, config: config))
            // Slices, sports and cars each fail open to this feed.
            feedLoader.load(primary: response, config: config, geoState: SellwildGeoStore.current?.state,
                            keeping: { [weak self] in self?.keptListings ?? 0 },
                            completion: { [weak self] load in
                                guard let self = self, generation == self.loadGeneration else { return }
                                self.mixIn(load)
                            })
        case .failure(let error):
            SellwildAPIClient.shared.sendEvent(
                ifAny: firstAdViewedGuard.listingsErrorEvent(error.localizedDescription)
            )
            delegate?.sellwildFeed(self, didFailWithError: error.localizedDescription)
            renderAdsAfterListingsFailure()
        }
    }

    /// The feed file's listings, with the ad rows.
    private func draw(_ load: SellwildFeedLoad) {
        exposure = SellwildFeedExposure(load: load)
        houseCars = nil
        houseShown = [:]
        viewableTracker.reset()
        listings = load.listings
        // Ad rows without listings, from this load or one that failed, stay as
        // they are. What was seen of them says nothing about the cards that
        // now go between them: the count of seen rows starts here.
        let joinsAds = rows.count > 1 && !hasListingRows
        progress.shown = []
        rebuildRows(joinsAds ? .joinAds : .replace)
        if joinsAds { noteShownRows() }
        // Only slices can still fill an empty feed: tell the host then.
        if !listings.isEmpty || !SellwildFeedSlices.isOn(config.remoteValues) { announce() }
        updateViewableTimer()
    }

    /// The slices, sports and cars, mixed in below what the reader has seen.
    private func mixIn(_ load: SellwildFeedLoad) {
        exposure?.mixed(load, shown: Set(houseShown.keys))
        houseCars = load.houseCars
        if load.listings.map(\.id) != listings.map(\.id) {
            listings = load.listings
            // A slice that fills an empty feed joins its ads, as a feed would;
            // so do listings that still wait to join them.
            rebuildRows(hasListingRows ? .mixBelow(keptRows) : .joinAds)
        } else if window != nil {
            // No row changes, but the cars can fill an ad slot left blank.
            for case let cell as SellwildFeedAdRowCell in tableView.visibleCells { cell.fillBlank() }
        }
        if !progress.announced { announce() }
    }

    private func announce() {
        progress.announced = true
        sendListingsLoaded(since: progress.startedAt)
        SellwildLog.debug("[Sellwild] feed rows=\(rows.count) listings=\(listings.count)")
        delegate?.sellwildFeedDidLoad(self)
        // Reliable "listings bound" signal (count == 0 ⇒ empty/header-only).
        delegate?.sellwildFeed(self, didBecomeReadyWithListingCount: listings.count)
    }

    /// A listings failure must not take the ads down with it. If nothing but
    /// the header, or listing stand-ins, is on screen (first load failed), build the rows from the
    /// schedule with whatever listings we hold — none — so the ad rows still
    /// render. This is NOT a successful load: neither `sellwildFeedDidLoad` nor
    /// `didBecomeReadyWithListingCount` fires; the delegate has already been
    /// told `didFailWithError`. If a previous load, or this one's first miss,
    /// already rendered rows, they stay untouched (no reload, so on-screen ads
    /// aren't torn down). The next successful `load()` / pull-to-refresh
    /// replaces the rows as usual.
    private func renderAdsAfterListingsFailure() {
        guard rows.count <= 1 || showsPlaceholders else { return }
        rebuildRows()
    }

    // MARK: What the reader has seen

    /// The rows from the top to the last one the reader has had on screen.
    private var keptRows: Int {
        (rowKeys.lastIndex(where: progress.shown.contains) ?? -1) + 1
    }

    /// How many listings those rows hold.
    private var keptListings: Int {
        noteShownRows()
        return rows.prefix(keptRows).filter { if case .listing = $0 { return true } else { return false } }.count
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
        if tableView.convert(cell.frame, to: window).intersects(screen) { progress.shown.insert(rowKeys[row]) }
    }
}
