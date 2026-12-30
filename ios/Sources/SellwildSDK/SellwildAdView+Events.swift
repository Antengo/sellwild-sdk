import UIKit

// SellwildAdView's analytics events: the surface's once-only ones, each ad
// result, and the detailed ones of MOBILE_EVENTS_DETAIL.
extension SellwildAdView {

    /// The zone as an event label: "" when there is none.
    var zoneLabel: String {
        zoneId ?? ""
    }

    /// The surface's `view`, then `viewSeen` once it has been on screen. Does
    /// nothing in a feed, which has already sent its own.
    func sendView() {
        guard let view = firstAdViewedGuard.viewEvent(from: .ad) else { return }
        environment.events.sendEvent(view)
        viewSeenWatch.start(self) { [weak self] in
            self?.environment.events.sendEvent(ifAny: self?.firstAdViewedGuard.seenEvent())
        }
    }

    /// Every ad request the SDK starts comes through here, right before it goes
    /// out. The surface's first one sends `firstAdViewed`, as the web widget does
    /// when an auction starts: on `.gamOnly` the plain Google request stands in.
    func noteAdRequest(_ reason: SellwildAdRequestReason) {
        firstAdViewedGuard.auctionStartEvents().forEach(environment.events.sendEvent)
        adRequestedAt = environment.now()
        var attributes = slotAttributes
        attributes["stack"] = "\(resolvedAdStack)"
        environment.events.sendDetail(SellwildEvent(
            event: "adRequest", action: reason.rawValue, label: zoneLabel, attributes: attributes
        ))
    }

    /// Which slot of which surface, for the detailed events.
    private var slotAttributes: [String: String] {
        var attributes = firstAdViewedGuard.attributes
        attributes["slot"] = slotId
        if let feedRow { attributes["row"] = "\(feedRow)" }
        return attributes
    }

    /// Added to an ad result while `MOBILE_EVENTS_DETAIL` is on: the slot, and
    /// `ms` since the request, unless Prebid started it.
    private func takeResultDetail() -> [String: String] {
        let requestedAt = adRequestedAt
        adRequestedAt = nil
        guard environment.events.eventsDetail else { return [:] }
        var attributes = slotAttributes
        if let requestedAt {
            attributes["ms"] = "\(max(0, Int(environment.now().timeIntervalSince(requestedAt) * 1000)))"
        }
        return attributes
    }

    func emitAdError(_ message: String) {
        adSeenWatch.stop()
        let detail = takeResultDetail()
        environment.events.sendEvent(SellwildEvent(
            event: "adError", action: message, label: zoneLabel, attributes: detail.isEmpty ? nil : detail
        ))
    }

    /// Emit `adRenderSucceeded`: an ad was drawn, on every render and refresh.
    /// Bidder, bid CPM and size where Prebid drew the ad and so knows the
    /// winner — the same fields the web widget sends.
    func emitAdRender(bidder: String? = nil, cpm: Double? = nil, size: CGSize? = nil) {
        recordFirstLoad()
        var attributes = takeResultDetail()
        if let size, size.width > 0, size.height > 0 {
            attributes["size"] = "\(Int(size.width))x\(Int(size.height))"
        }
        environment.events.sendEvent(SellwildEvent(
            event: "adRenderSucceeded", action: bidder, label: zoneLabel,
            amount: cpm.flatMap { $0 > 0 && $0.isFinite ? $0 : nil },
            attributes: attributes.isEmpty ? nil : attributes
        ))
        guard environment.events.eventsDetail else { return adSeenWatch.stop() }
        adSeenWatch.start(self) { [weak self] in self?.sendAdSeen(bidder: bidder) }
    }

    private func sendAdSeen(bidder: String?) {
        environment.events.sendDetail(SellwildEvent(
            event: "adSeen", action: bidder, label: zoneLabel, attributes: slotAttributes
        ))
    }

    /// Fire the house-impression callback when the backdrop is actually visible.
    /// The callback fires on every no-fill; the detailed `houseAdImpression` event
    /// goes once per row and listing (or image), as on web.
    func recordHouseImpressionIfShowing() {
        guard let houseView, !houseView.isHidden else { return }
        environment.events.sendDetail(firstAdViewedGuard.houseAdImpression(
            row: feedRow, zoneId: zoneLabel, size: adSize.cgSize, listingId: houseListingId
        ))
        delegate?.sellwildAdView?(self, didRecordHouseImpressionForZoneId: zoneLabel)
    }
}
