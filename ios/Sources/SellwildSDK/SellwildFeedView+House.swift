import Foundation

// SellwildFeedView's house cards: the listing an ad row shows when its ad does
// not fill and no house image is set (spec/FEED-PARITY.md section 3.8). An ad
// row picks once a feed load, and is known by its name (`rowKeys`), which stays
// when rows are put in above it.
extension SellwildFeedView {

    /// What an ad row's house card shows for this feed load.
    struct HouseCard {
        let listing: SellwildListing
        /// It was on screen, and counted.
        var counted = false
    }

    /// Whether an empty ad slot can show a house card at all.
    var hasHouseListing: Bool { !listings.isEmpty || houseCars != nil }

    /// The listing ad row `slot` shows as a house card: with a car lane on, an
    /// extra car that adds variety (fetched on the first house card, waited for
    /// 1.5 s at most), else one from the feed. Nil when there is none.
    func resolveHouseListing(slot: String, done: @escaping (SellwildListing?) -> Void) {
        if let card = houseCards[slot] { return done(card.listing) }
        guard let houseCars else { return done(pickHouseListing(slot: slot, cars: [])) }
        houseCars.whenReady { [weak self] cars in self?.fill(slot, from: houseCars, cars: cars, done: done) }
    }

    private func fill(_ slot: String, from files: SellwildHouseCars, cars: [SellwildListing],
                      done: @escaping (SellwildListing?) -> Void) {
        // Another load's cards went up meanwhile: they fill the slot.
        guard files === houseCars else { return resolveHouseListing(slot: slot, done: done) }
        exposure?.addOrigins(files.origins)
        done(pickHouseListing(slot: slot, cars: cars))
    }

    private func pickHouseListing(slot: String, cars: [SellwildListing]) -> SellwildListing? {
        if let card = houseCards[slot] { return card.listing }
        guard let row = rowKeys.firstIndex(of: slot) else { return nil }
        let pick = SellwildHouseCarsPick.pickExtraCar(cars, page: page(around: row)) ?? feedListing(for: row)
        if let pick { houseCards[slot] = HouseCard(listing: pick) }
        return pick
    }

    /// The card at `row`: its listing, or its house card's.
    private func card(at row: Int) -> SellwildListing? {
        if case .listing(let listing) = rows[row] { return listing }
        return houseCards[rowKeys[row]]?.listing
    }

    /// What an ad row sees of the feed: every card on it, the other house
    /// cards included, and the nearest one before and after it.
    private func page(around row: Int) -> SellwildHouseCarsPick.Page {
        typealias Pick = SellwildHouseCarsPick
        var page = Pick.Page()
        for listing in rows.indices.compactMap(card) {
            page.ids.insert(listing.id)
            page.titles.insert(Pick.titleKey(listing.title))
            page.kinds.insert(Pick.carKind(listing.title))
        }
        let before = rows.indices[..<row].reversed().lazy.compactMap(card).first
        let after = rows.indices[(row + 1)...].lazy.compactMap(card).first
        page.neighborKinds = Set([before, after].compactMap { $0.map { Pick.carKind($0.title) } })
        return page
    }

    /// The feed's own pick for an ad row. Prefers listings that actually have a
    /// photo (a photoless listing renders a grey placeholder), rotating by row
    /// so adjacent ad slots don't repeat, and leaves out the ones the feed
    /// already shows while it has others (`SellwildHouseAd.pickListing`).
    private func feedListing(for row: Int) -> SellwildListing? {
        let shown = SellwildFeedLayout.shownListingIds(rows)
        let inHouseCards = Set(houseCards.values.map(\.listing.id))
        let pick = SellwildHouseAd.pickListing(from: listings, row: row, excludeIds: shown)
        guard let pick, inHouseCards.contains(pick.id) else { return pick }
        return SellwildHouseAd.pickListing(from: listings, row: row, excludeIds: shown.union(inHouseCards))
    }

    /// Ad row `slot` shows `listing` as its house card, which counts as a card
    /// of its file. True the first time in this feed load.
    func houseCardShown(_ listing: SellwildListing, slot: String) -> Bool {
        listingDrawn(listing)
        defer { houseCards[slot]?.counted = true }
        return houseCards[slot]?.counted == false
    }
}
