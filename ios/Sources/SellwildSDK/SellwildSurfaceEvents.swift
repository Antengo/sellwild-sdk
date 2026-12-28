import CoreGraphics
import Foundation

/// The once-only events of one ad *surface*: a feed, or a banner used on its own.
///
/// - `view`: the surface was set up and asked to load. No ad request needed.
/// - `firstAdViewed`: its first auction started, as on web. Despite the name it
///   does not mean an ad was drawn or seen (`adRenderSucceeded` says that).
///
/// A standalone `SellwildAdView` owns its own guard and `SellwildFeedView`
/// shares one across its ad rows, so each event goes once per surface however
/// many slots, refreshes or reloads it has. A new view (navigation) sends both
/// again. In memory only. Main thread only, like the views that use it.
public final class SellwildFirstAdViewedGuard {
    enum Surface: String { case feed, ad }

    /// On both events, so a `view` can be matched to its `firstAdViewed`.
    let viewId = UUID().uuidString.lowercased()
    private(set) var surface: Surface?
    private var fired = false

    public init() {}

    /// Runs `block` the first time only; subsequent calls are no-ops.
    public func fireOnce(_ block: () -> Void) {
        if fired { return }
        fired = true
        block()
    }

    /// The `view` event the first time, nil after. The first caller names the
    /// surface: a feed calls this before any of its ad rows can.
    func viewEvent(_ surface: Surface) -> SellwildEvent? {
        guard self.surface == nil else { return nil }
        self.surface = surface
        return SellwildEvent(event: "view", attributes: attributes)
    }

    /// The `firstAdViewed` event the first time, nil after.
    func auctionStartEvent() -> SellwildEvent? {
        var event: SellwildEvent?
        fireOnce { event = SellwildEvent(event: "firstAdViewed", attributes: attributes) }
        return event
    }

    private var attributes: [String: String] {
        ["surface": (surface ?? .ad).rawValue, "view_id": viewId]
    }
}

/// `houseAdImpression` and listing `click`, with the fields the web widget sends.
enum SellwildSurfaceEvents {
    /// A slot got no paid ad and showed a listing, or the house image
    /// (`listingId` nil).
    static func houseAdImpression(zoneId: String, size: CGSize, listingId: String?) -> SellwildEvent {
        var attributes = ["size": "\(Int(size.width))x\(Int(size.height))"]
        if let listingId { attributes["listingId"] = listingId }
        return SellwildEvent(
            event: "houseAdImpression", action: listingId == nil ? "image" : "listing",
            label: zoneId, attributes: attributes
        )
    }

    /// A tap on a listing. `label` is the listing ID, as on web. Ad clicks are
    /// also `click`, with the zone in `label`: `target` tells them apart.
    static func listingClick(_ listing: SellwildListing) -> SellwildEvent? {
        guard !listing.id.isEmpty else { return nil }
        var attributes = ["target": "listing"]
        if let source = listing.dataSourceId, !source.isEmpty { attributes["dataSourceId"] = source }
        return SellwildEvent(event: "click", label: listing.id, attributes: attributes)
    }

    static func adClick(zoneId: String?, bidder: String? = nil) -> SellwildEvent {
        SellwildEvent(event: "click", action: bidder, label: zoneId ?? "", attributes: ["target": "ad"])
    }
}

extension SellwildAPIClient {
    /// `sendEvent`, for the builders above that return nil when there is nothing to send.
    func sendEvent(ifAny event: SellwildEvent?) {
        if let event { sendEvent(event) }
    }

    /// Take the kill switch and partner code from `config`. Before any event is sent.
    func applyEventSettings(_ config: SellwildConfig) {
        eventsEnabled = SellwildEvents.isEnabled(remoteValues: config.remoteValues)
        partnerCode = config.partnerCode
    }
}
