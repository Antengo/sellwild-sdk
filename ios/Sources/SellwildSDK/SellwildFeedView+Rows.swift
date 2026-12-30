import UIKit

// SellwildFeedView's rows: built from the COL1 schedule, shown before the
// listings when MOBILE_FEED_ADS_BEFORE_LISTINGS is on, and changed in place so
// ads on screen stay. Also the feed surface's own events.
extension SellwildFeedView {

    /// What the rows need beside themselves.
    struct RowState {
        /// Effective GPID per ad row, keyed by row index. Repopulated on every
        /// `rebuildRows()` so `base#n` disambiguation reflects the current screen.
        var gpids: [Int: String] = [:]
        /// The ad rows' own cells (`dequeueAdCell`), by the row's name.
        var ownCells: [String: SellwildFeedAdRowCell] = [:]
        /// The feed has been in a window, so the table can hold live ads.
        var wasOnScreen = false
        /// A change that waits until the feed is in a window again.
        var waiting: RowChange?
    }

    // MARK: Rows

    private var adsBeforeListings: Bool {
        SellwildAdRules.flag(config.remoteValues, SellwildAdRules.keyFeedAdsBeforeListings)
    }

    /// Whether the rows on screen still wait for listings.
    var showsPlaceholders: Bool {
        rows.contains { if case .placeholder = $0 { return true } else { return false } }
    }

    /// Whether the rows hold a listing card.
    var hasListingRows: Bool {
        rows.contains { if case .listing = $0 { return true } else { return false } }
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
        rowState.gpids = gpids(for: full).filter { $0.key < rows.count }
    }

    /// How new rows take the place of the ones on screen.
    enum RowChange {
        /// A new feed load or config.
        case replace
        /// The listings join ad rows that were drawn without any.
        case joinAds
        /// The local files changed rows below the first this many, which stay.
        case mixBelow(Int)

        var keptRows: Int {
            if case .mixBelow(let kept) = self { return kept }
            return 0
        }
        var isReplace: Bool {
            if case .replace = self { return true }
            return false
        }
    }

    /// The feed is in a window (again): make the change that waited for it.
    func cameOnScreen() {
        rowState.wasOnScreen = true
        if let change = rowState.waiting { rebuildRows(change) }
    }

    func rebuildRows(_ change: RowChange = .replace) {
        // Out of a window the table cannot change in place, and a full reload
        // would tear down the ads the reader comes back to: wait for them.
        if !change.isReplace, tableView.window == nil, rowState.wasOnScreen {
            rowState.waiting = change
            return
        }
        rowState.waiting = nil
        let old = rows
        var oldKeys = rowKeys
        let inPlace = (adsBeforeListings || !change.isReplace) && tableView.window != nil
        // Asked before the rows change: the table may lay out its cells to answer.
        let tops = (inPlace ? visibleRows : []).map { (row: $0, top: screenTop(of: $0)) }
        let layout = buildLayout()
        reportSkipped(layout.skipped)
        rows = layout.rows
        rowState.gpids = gpids(for: rows)
        dropGoneAds()
        if case .mixBelow(let kept) = change {
            // A listing below may move past another: draw them all anew.
            for (i, row) in old.enumerated().dropFirst(kept) {
                if case .listing = row { oldKeys[i] = "old:\(i)" }
            }
        }
        // Within a load, and always with MOBILE_FEED_ADS_BEFORE_LISTINGS: take
        // out and put in only the rows that changed, so the ad rows already on
        // screen keep their cells and their ads. Anything unexpected falls
        // back to a full reload.
        guard inPlace,
              tableView.numberOfRows(inSection: 0) == old.count,
              let changes = SellwildFeedDiff.changes(old: oldKeys, new: rowKeys)
        else { return tableView.reloadData() }
        // The first row on screen that stays.
        let anchors = tops.compactMap { seen in
            rowKeys.firstIndex(of: oldKeys[seen.row]).map { Anchor(oldRow: seen.row, newRow: $0, top: seen.top) }
        }
        apply(changes, anchor: anchors.first, kept: change.keptRows)
    }

    /// A row on screen that the new rows still have: its place in both, and
    /// how far down the screen it starts.
    private struct Anchor {
        let oldRow: Int
        let newRow: Int
        let top: CGFloat
    }

    private func apply(_ changes: SellwildFeedDiff.Changes, anchor: Anchor?, kept: Int) {
        UIView.performWithoutAnimation {
            tableView.performBatchUpdates({
                tableView.deleteRows(at: changes.removed.map { IndexPath(row: $0, section: 0) }, with: .none)
                tableView.insertRows(at: changes.inserted.map { IndexPath(row: $0, section: 0) }, with: .none)
                // Rows put in above what the reader looks at must not push it
                // away: scroll along by their likely height, inside the update,
                // so the cells on screen stay on screen and keep their ads.
                if let anchor, anchor.newRow != anchor.oldRow {
                    let above = CGFloat(anchor.newRow - anchor.oldRow)
                    tableView.contentOffset.y += above * tableView.estimatedRowHeight
                }
            })
            // Then by what their real height leaves.
            if let anchor, anchor.newRow != anchor.oldRow {
                tableView.contentOffset.y += screenTop(of: anchor.newRow) - anchor.top
            }
        }
        // Kept ad rows: configure in place so they pick up their new row and a
        // listing to fall back on. The ones the reader has seen stay as they are.
        for case let cell as SellwildFeedAdRowCell in tableView.visibleCells {
            _ = tableView.indexPath(for: cell).map { path in
                if path.row < kept {
                    cell.keep(houseListing: houseListing(for: path.row))
                } else {
                    configureAdCell(cell, row: path.row)
                }
            }
        }
        // Kept listing rows are not asked for again: count them as drawn in
        // this feed load too, so its feedView has their file's counts.
        for row in visibleRows { rowDrawn(row) }
        // A house card that came up while its cell was configured.
        if tableView.visibleCells.contains(where: { ($0 as? SellwildFeedAdRowCell)?.showsHouseCard == true }) {
            reflowRowHeights()
        }
    }

    /// The rows on screen, top first.
    private var visibleRows: [Int] { (tableView.indexPathsForVisibleRows ?? []).map(\.row) }

    /// How far below the feed's top edge the row starts.
    private func screenTop(of row: Int) -> CGFloat {
        tableView.rectForRow(at: IndexPath(row: row, section: 0)).minY - tableView.contentOffset.y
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

    // MARK: Cells

    /// A dequeued cell of the registered type, else a blank cell and
    /// `feed.cell.invalid` (it used to be a force cast that crashed the app).
    func dequeue<Cell: UITableViewCell & SellwildFeedReusableCell>(
        _ type: Cell.Type, id: String = Cell.reuseId, for indexPath: IndexPath, in tableView: UITableView
    ) -> Cell? {
        let cell = tableView.dequeueReusableCell(withIdentifier: id, for: indexPath)
        if let typed = cell as? Cell { return typed }
        SellwildFailures.log(code: .feedCellInvalid, component: .feed, severity: .fatal,
                             message: "a dequeued feed cell had an unexpected type; the row is blank")
        return nil
    }

    /// An ad row's cell. One drawn while the feed has no listing is the row's
    /// own from then on: the listings that join push it off screen, and no
    /// other row may take it, with its live ad, for another zone (spec 8.3).
    func dequeueAdCell(for indexPath: IndexPath, in tableView: UITableView) -> SellwildFeedAdRowCell? {
        let key = rowKeys[indexPath.row]
        let isNew = rowState.ownCells[key] == nil
        guard !isNew || !hasListingRows else {
            return dequeue(SellwildFeedAdRowCell.self, for: indexPath, in: tableView)
        }
        let id = "\(SellwildFeedAdRowCell.reuseId) \(key)"
        if isNew { tableView.register(SellwildFeedAdRowCell.self, forCellReuseIdentifier: id) }
        let cell = dequeue(SellwildFeedAdRowCell.self, id: id, for: indexPath, in: tableView)
        rowState.ownCells[key] = cell
        return cell
    }

    /// A row that is gone (another config) takes its own cell's ad with it: no
    /// other row would ever use that cell again.
    private func dropGoneAds() {
        for (key, cell) in rowState.ownCells where !rowKeys.contains(key) {
            cell.dropAd()
            rowState.ownCells[key] = nil
        }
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
    func gpid(forRow row: Int) -> String? { rowState.gpids[row] }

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
