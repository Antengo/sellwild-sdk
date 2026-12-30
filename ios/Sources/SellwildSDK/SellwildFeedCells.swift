// SellwildFeedCells.swift — the feed's table cells: the header, a listing
// card, its blank stand-in, and an ad row (with its house card on no-fill). Thin: each draws
// what `SellwildFeedView` hands it and reports back through its owner.

import UIKit

/// A feed cell registered under its own reuse id.
protocol SellwildFeedReusableCell {
    static var reuseId: String { get }
}

// MARK: - SellwildFeedHeaderCell (title + Powered by Sellwild)

final class SellwildFeedHeaderCell: UITableViewCell, SellwildFeedReusableCell {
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
            poweredByLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor)
        ])
    }

    // sellwild-coverage:exclude-begin(crash-guard) init(coder:) traps by design; the feed registers this cell by class.
    required init?(coder: NSCoder) { fatalError() }
    // sellwild-coverage:exclude-end

    func configure(config: SellwildConfig, onTitleTap: @escaping () -> Void, onPoweredByTap: @escaping () -> Void) {
        titleLabel.text = config.title ?? "Marketplace"
        self.onTitleTap = onTitleTap
        self.onPoweredByTap = onPoweredByTap
    }

    /// Configured colors, swapped for light or dark text where they can't be
    /// read on `backdrop`.
    func applyColors(config: SellwildConfig, backdrop: UIColor?) {
        titleLabel.textColor = SellwildTextContrast.readable(
            SellwildFormat.color(config.titleColor) ?? .white, on: backdrop)
        poweredByLabel.textColor = SellwildTextContrast.readable(
            SellwildFormat.color(config.linkColor) ?? UIColor(white: 0.7, alpha: 1), on: backdrop)
    }

    @objc private func titleTapped() { onTitleTap?() }
    @objc private func poweredByTapped() { onPoweredByTap?() }
}

// MARK: - SellwildFeedListingCardCell (thin wrapper hosting a SellwildListingCardView)

final class SellwildFeedListingCardCell: UITableViewCell, SellwildFeedReusableCell {
    static let reuseId = "SellwildFeedListingCardCell"

    private let cardView = SellwildListingCardView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        accessibilityIdentifier = SellwildFeedView.listingCardAccessibilityID

        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        ])
    }

    // sellwild-coverage:exclude-begin(crash-guard) init(coder:) traps by design; the feed registers this cell by class.
    required init?(coder: NSCoder) { fatalError() }
    // sellwild-coverage:exclude-end

    override func prepareForReuse() {
        super.prepareForReuse()
        cardView.reset()
    }

    func configure(config: SellwildConfig, listing: SellwildListing, place: String?) {
        cardView.configure(config: config, listing: listing, place: place)
    }
}

// MARK: - SellwildFeedPlaceholderCell (blank stand-in for a listing that has not arrived)

final class SellwildFeedPlaceholderCell: UITableViewCell, SellwildFeedReusableCell {
    static let reuseId = "SellwildFeedPlaceholderCell"

    /// About the height of a listing card, so the feed barely moves when the
    /// listings replace their stand-ins.
    static let height: CGFloat = 280

    func configure() {
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize,
                                          withHorizontalFittingPriority horizontal: UILayoutPriority,
                                          verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        CGSize(width: targetSize.width, height: Self.height)
    }
}

// MARK: - SellwildFeedAdRowCell (wraps SellwildAdView)

final class SellwildFeedAdRowCell: UITableViewCell, SellwildFeedReusableCell, SellwildAdViewDelegate {
    static let reuseId = "SellwildFeedAdRowCell"

    private var adView: SellwildAdView?
    // Full-width listing fallback shown when the ad no-fills and no CMS house
    // IMAGE is configured — rendered with the SAME card as organic listings so
    // it's pixel-identical, and it grows the row to its natural height.
    private let fallbackCard = SellwildListingCardView()
    private var boundZoneId: String?
    /// The zone this row reports its ad events under.
    private var zone = ""
    private weak var owner: SellwildFeedView?
    /// Whether a listing card may stand in for an ad that does not fill.
    private var takesHouseCard = false
    /// The listing the house card shows now; nil while the ad slot shows.
    private var shownHouseListing: SellwildListing?
    /// The feed row this cell shows, and the row's name. Cells are reused, rows
    /// are not: the refresh cap, the GPID and the house card belong to the row,
    /// also when rows put in above it move it down.
    private var row = 0
    private var slot = ""
    /// The placement's own size, whatever creative rendered in it.
    private var placementSize: CGSize = .zero
    /// The ad last answered with no fill.
    private var isUnfilled = false
    /// Inside `configure`: the table measures the row after it, by itself.
    private var isConfiguring = false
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
        accessibilityIdentifier = SellwildFeedView.adRowAccessibilityID

        fallbackCard.translatesAutoresizingMaskIntoConstraints = false
        fallbackCard.isHidden = true
        contentView.addSubview(fallbackCard)
        cardConstraints = [
            fallbackCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            fallbackCard.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            fallbackCard.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            fallbackCard.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        ]
        fallbackCard.onTap = { [weak self] in self?.fallbackTapped() }
    }

    // sellwild-coverage:exclude-begin(crash-guard) init(coder:) traps by design; the feed registers this cell by class.
    required init?(coder: NSCoder) { fatalError() }
    // sellwild-coverage:exclude-end

    private func fallbackTapped() {
        guard let listing = shownHouseListing else { return }
        owner?.handleListingTap(listing)
    }

    func configure(adSize: AdSize, zoneId: String, owner: SellwildFeedView, row: Int,
                   takesHouseCard: Bool) {
        isConfiguring = true
        defer { isConfiguring = false }
        let config = owner.config
        let gpid = owner.gpid(forRow: row)
        self.owner = owner
        self.zone = zoneId
        self.takesHouseCard = takesHouseCard
        let slot = owner.rowKeys[row]
        let changedSlot = self.slot != slot
        self.slot = slot
        self.row = row
        self.placementSize = adSize.cgSize
        self.hasHouseImage = SellwildHouseAd.resolve(
            remoteValues: config.remoteValues, zoneId: zoneId, size: adSize.cgSize
        ) != nil
        if boundZoneId == zoneId, let adView {
            // Reused for the same zone: keep the ad view (and its refresh cadence).
            // For another row of that zone, the row gets its own refresh cap and
            // GPID; the same row again (a reload) changes nothing.
            bind(adView, to: row, owner: owner)
            if changedSlot { adView.beginNewPlacement(gpid: gpid) }
            // An ad that did not fill, for this row or the one the cell came
            // from, shows the row's own house card. The ads can be drawn before
            // there is a listing to show (spec 8.3): they get one now, not at a
            // refresh that may never come.
            if isUnfilled { showNoFill(isNew: false) }
            return
        }
        dropAd()
        boundZoneId = zoneId

        let ad = owner.environment.makeAdView(config, adSize, zoneId)
        // Share the feed's surface guard so firstAdViewed fires once for the whole
        // feed, not once per ad row (web parity).
        ad.firstAdViewedGuard = owner.firstAdViewedGuard
        bind(ad, to: row, owner: owner)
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
        adConstraints = slotConstraints(for: ad)
        adView = ad
        showAdSlot()   // start on the fixed ad slot; swap to the card only on no-fill
        ad.load()
    }

    /// Let go of the ad and what the slot waits for.
    func dropAd() {
        houseToken += 1
        isUnfilled = false
        boundZoneId = nil
        adView?.removeFromSuperview()
        adView = nil
    }

    /// The ad has no fill. A CMS house image (if any) renders in-slot via the
    /// ad view, so keep the fixed slot; otherwise show the full-width listing
    /// fallback. A car lane can supply the house card even when the feed has
    /// no listing to spare. `isNew`: the ad answered just now; else the row is
    /// drawn again.
    private func showNoFill(isNew: Bool) {
        let hasListing = takesHouseCard && owner?.hasHouseListing == true
        if SellwildFeedLayout.noFillView(hasHouseImage: hasHouseImage, hasListing: hasListing) == .fallbackCard {
            showHouseCard(isNew: isNew)
        } else {
            showAdSlot()
        }
    }

    /// Whether the house card is up, which has its own height.
    var showsHouseCard: Bool { !fallbackCard.isHidden }

    /// The ad slot at `adSlotSize`.
    private func slotConstraints(for ad: SellwildAdView) -> [NSLayoutConstraint] {
        // Width yields to the row's width (priority 999 + the <= cap), so a
        // creative wider than the feed can't break the layout.
        let width = ad.widthAnchor.constraint(equalToConstant: adSlotSize.width)
        width.priority = UILayoutPriority(999)
        let height = ad.heightAnchor.constraint(equalToConstant: adSlotSize.height)
        adWidthConstraint = width
        adHeightConstraint = height
        return [
            ad.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            ad.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            ad.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            ad.widthAnchor.constraint(lessThanOrEqualTo: contentView.widthAnchor),
            width,
            height
        ]
    }

    /// What the ad sends about its feed row: the row, and `banner.pos` when
    /// MOBILE_BANNER_POS is on.
    private func bind(_ ad: SellwildAdView, to row: Int, owner: SellwildFeedView) {
        ad.feedRow = row
        ad.bannerPosition = SellwildAdRules.bannerPosition(enabled: owner.sendsBannerPos, rowIndex: row)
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
    /// take a moment), then show it; the ad slot stays until then. An answer
    /// that comes after the slot moved on (a fill, another row) is dropped.
    private func showHouseCard(isNew: Bool) {
        houseToken += 1
        let token = houseToken
        // A card still up is another row's, or another feed load's.
        if owner?.houseCards[slot] == nil { showAdSlot() }
        owner?.resolveHouseListing(slot: slot) { [weak self] listing in
            guard let self, token == self.houseToken else { return }
            guard let listing, let owner = self.owner else { return self.showAdSlot() }
            self.showFallbackCard(listing, owner: owner, isNew: isNew)
        }
    }

    /// Swap to the full-width listing fallback and grow the row to fit it.
    private func showFallbackCard(_ listing: SellwildListing, owner: SellwildFeedView, isNew: Bool) {
        NSLayoutConstraint.deactivate(adConstraints)
        adView?.isHidden = true
        fallbackCard.configure(config: owner.config, listing: listing, place: owner.place(of: listing))
        fallbackCard.isHidden = false
        shownHouseListing = listing
        NSLayoutConstraint.activate(cardConstraints)
        // Drawing the same row again counts nothing new.
        let isFirst = owner.houseCardShown(listing, slot: slot)
        if isFirst || isNew {
            owner.handleHouseAdImpression(zone)
            SellwildAPIClient.shared.sendDetail(owner.firstAdViewedGuard.houseAdImpression(
                row: row, zoneId: zone, size: placementSize, listingId: listing.id
            ))
        }
        if !isConfiguring { owner.reflowRowHeights() }
    }

    // MARK: SellwildAdViewDelegate

    func sellwildAdViewDidLoad(_ adView: SellwildAdView) {
        // Paid creative filled — ensure the ad slot is showing (shrinks the row
        // back if a fallback card had grown it).
        let wasCard = !fallbackCard.isHidden
        houseToken += 1
        isUnfilled = false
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
        isUnfilled = true
        if shownHouseListing != nil && !fallbackCard.isHidden {
            // Another no-fill while the house card shows: it stays, and counts again.
            owner?.handleHouseAdImpression(zone)
        } else {
            showNoFill(isNew: true)
        }
    }

    func sellwildAdViewDidRecordClick(_ adView: SellwildAdView) {
        owner?.handleAdClick(zone)
    }
}
