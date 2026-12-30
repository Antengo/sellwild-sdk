import UIKit

// SellwildFeedView's rows: built from the COL1 schedule, shown before the
// listings when MOBILE_FEED_ADS_BEFORE_LISTINGS is on, and changed in place so
// ads on screen stay. Also the feed surface's own events.
extension SellwildFeedView {

    // MARK: Rows

    private var adsBeforeListings: Bool {
        SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyFeedAdsBeforeListings)
    }

    /// Whether the rows on screen still wait for listings.
    var showsPlaceholders: Bool {
        rows.contains { if case .placeholder = $0 { return true } else { return false } }
    }

    private func buildLayout(placeholders: Bool = false) -> SellwildFeedLayout.Layout {
        SellwildFeedLayout.build(
            schedule: schedule,
            listings: listings,
            adZones: SellwildFeedLayout.adZones(config.mobileZids),
            bannerZone: SellwildFeedLayout.bannerZone(mobile: config.mobileBannerZid, banner: config.bannerZid,
                                                      bottom: config.bottomBannerZid),
            placeholders: placeholders
        )
    }

    private func gpids(for rows: [Row]) -> [Int: String] {
        let remoteValues = config.remoteValues
        return SellwildFeedLayout.gpids(rows: rows) { zone in
            SellwildGpid.resolveBase(remoteValues: remoteValues, zoneId: zone)
        }
    }

    /// MOBILE_FEED_ADS_BEFORE_LISTINGS: show the first ad rows now, among
    /// stand-ins for the listings, so their auctions don't wait for the
    /// listings fetch. They get the GPIDs they have in the full feed. Off
    /// (default): the header alone, as before.
    func showPlaceholderRows() {
        guard adsBeforeListings else { return }
        // These rows hold ads, which can load before the host calls load().
        sendView()
        let full = buildLayout(placeholders: true).rows
        rows = SellwildFeedLayout.placeholderRows(full)
        gpidByRowIndex = gpids(for: full).filter { $0.key < rows.count }
    }

    func rebuildRows() {
        let old = rows
        let layout = buildLayout()
        reportSkipped(layout.skipped)
        rows = layout.rows
        gpidByRowIndex = gpids(for: rows)
        // MOBILE_FEED_ADS_BEFORE_LISTINGS: take out and put in only the rows
        // that changed, so the ad rows already on screen keep their cells and
        // their ads. Anything unexpected falls back to a full reload.
        guard adsBeforeListings,
              tableView.window != nil,
              tableView.numberOfRows(inSection: 0) == old.count,
              let changes = SellwildFeedDiff.changes(old: SellwildFeedLayout.keys(old),
                                                     new: SellwildFeedLayout.keys(rows))
        else { return tableView.reloadData() }
        apply(changes)
    }

    private func apply(_ changes: SellwildFeedDiff.Changes) {
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates({
                tableView.deleteRows(at: changes.removed.map { IndexPath(row: $0, section: 0) }, with: .none)
                tableView.insertRows(at: changes.inserted.map { IndexPath(row: $0, section: 0) }, with: .none)
            })
        }
        // Kept ad rows: configure in place so they pick up their new row and a
        // listing to fall back on.
        for case let cell as SellwildFeedAdRowCell in tableView.visibleCells {
            _ = tableView.indexPath(for: cell).map { configureAdCell(cell, row: $0.row) }
        }
        // Kept listing rows are not asked for again: count them as drawn in
        // this feed load too, so its feedView has their file's counts.
        for path in tableView.indexPathsForVisibleRows ?? [] { rowDrawn(path.row) }
    }

    /// The row at `row` is on screen: a listing card counts for this feed load.
    func rowDrawn(_ row: Int) {
        if rows.indices.contains(row), case .listing(let listing) = rows[row] { listingDrawn(listing) }
    }

    /// COL1 tokens that did not become rows, once a launch each.
    private func reportSkipped(_ skipped: [SellwildFeedLayout.Skip]) {
        for skip in skipped {
            switch skip {
            case .noAdZone:
                reportAdZoneMissing("ad", "COL1 asks for an ad row but no mobile ad zone is configured; "
                                    + "the row is dropped")
            case .noBannerZone:
                reportAdZoneMissing("banner", "COL1 asks for a banner row but no banner zone is configured; "
                                    + "the row is dropped")
            case .unknownToken(let token):
                guard SellwildReportOnce.first(.feedLayoutInvalid, String(token)) else { continue }
                SellwildFailures.log(code: .feedLayoutInvalid, component: .feed, severity: .warn,
                                     message: "COL1 holds the unknown token \"\(token)\"; it is ignored")
            }
        }
    }

    private func reportAdZoneMissing(_ kind: String, _ message: String) {
        guard SellwildReportOnce.first(.feedAdZoneMissing, kind) else { return }
        SellwildFailures.log(code: .feedAdZoneMissing, component: .feed, severity: .warn, message: message)
    }

    // MARK: Ad rows

    /// Binds `cell` to the ad row at `row`.
    func configureAdCell(_ cell: SellwildFeedAdRowCell, row: Int) {
        guard let zone = rows[row].adZoneId else { return }
        if case .banner = rows[row] {
            // 320x50 is too small for a listing card — CMS house image only.
            cell.configure(adSize: .banner320x50, zoneId: zone, owner: self, row: row, houseListing: nil)
        } else {
            // MREC can house-backfill with a listing when no CMS image is set.
            cell.configure(adSize: .mrec300x250, zoneId: zone, owner: self, row: row,
                           houseListing: houseListing(for: row))
        }
    }

    /// The GPID of the ad row at `row`, or nil to let the ad view resolve it.
    func gpid(forRow row: Int) -> String? { gpidByRowIndex[row] }

    /// Pick a listing to house-backfill an ad slot with when no CMS house image
    /// is configured. Prefers listings that actually have a photo (a photoless
    /// listing renders a grey placeholder), rotating by row so adjacent ad slots
    /// don't repeat. Excludes listings already rendered as a normal `.listing`
    /// row in `rows` so an ad-slot backfill never duplicates a listing already
    /// shown elsewhere in the feed — falls back to a duplicate only if every
    /// candidate is already shown (see `SellwildHouseAd.pickListing`). Returns
    /// nil when there are no listings to draw from.
    private func houseListing(for row: Int) -> SellwildListing? {
        SellwildHouseAd.pickListing(from: listings, row: row, excludeIds: SellwildFeedLayout.shownListingIds(rows))
    }

    // MARK: Surface events

    /// The feed's one `view` event, then `viewSeen` once it has been on screen.
    func sendView() {
        SellwildAPIClient.shared.applyEventSettings(config)
        SellwildAPIClient.shared.sendEvent(ifAny: firstAdViewedGuard.viewEvent(from: .feed))
        // Not tied to `view`: an ad row's request may have sent that one.
        guard !watchesSeen else { return }
        watchesSeen = true
        viewSeenWatch.start(self) { [weak self] in
            SellwildAPIClient.shared.sendEvent(ifAny: self?.firstAdViewedGuard.seenEvent())
        }
    }

    /// The detailed `listingsLoaded`: how many listings, and how long they took.
    func sendListingsLoaded(since start: Date) {
        var attributes = firstAdViewedGuard.attributes
        attributes["count"] = "\(listings.count)"
        attributes["ms"] = "\(max(0, Int(Date().timeIntervalSince(start) * 1000)))"
        SellwildAPIClient.shared.sendDetail(SellwildEvent(event: "listingsLoaded", attributes: attributes))
    }
}
