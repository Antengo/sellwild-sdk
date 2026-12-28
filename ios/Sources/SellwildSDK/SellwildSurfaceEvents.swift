import CoreGraphics
import Foundation

/// The once-only events of one ad *surface*: a feed, or a banner used on its own.
///
/// - `view`: the surface was set up and asked to load. No ad request needed.
/// - `firstAdViewed`: its first auction started, as on web. Despite the name it
///   does not mean an ad was drawn or seen (`adRenderSucceeded` says that).
/// - `viewSeen`: the surface itself was on screen.
/// - `listingsError`: the feed's listings could not be fetched.
///
/// A standalone `SellwildAdView` owns its own guard and `SellwildFeedView`
/// shares one across its ad rows, so each event goes once per surface however
/// many slots, refreshes or reloads it has. A new view (navigation) sends them
/// again. In memory only. Main thread only, like the views that use it.
public final class SellwildFirstAdViewedGuard {
    enum Surface: String { case feed, ad }

    /// Set by the owner, so an ad row can never name a feed's surface.
    let surface: Surface
    /// On every event of the surface, to match them to each other.
    let viewId = UUID().uuidString.lowercased()

    private(set) var viewSent = false
    private(set) var seenSent = false
    private var listingsErrorSent = false
    private var fired = false
    private var housesSent: Set<String> = []

    public init() { surface = .ad }
    init(surface: Surface) { self.surface = surface }

    /// Runs `block` the first time only; subsequent calls are no-ops.
    public func fireOnce(_ block: () -> Void) {
        if fired { return }
        fired = true
        block()
    }

    /// `view`, the first time its own surface loads. Nil for an ad row in a feed.
    func viewEvent(from caller: Surface) -> SellwildEvent? {
        guard caller == surface, !viewSent else { return nil }
        viewSent = true
        return SellwildEvent(event: "view", attributes: attributes)
    }

    /// `firstAdViewed` for the first ad request, nothing after. A request made
    /// before the surface was asked to load sends the missing `view` first.
    func auctionStartEvents() -> [SellwildEvent] {
        var events: [SellwildEvent] = []
        fireOnce {
            if let view = viewEvent(from: surface) { events.append(view) }
            events.append(SellwildEvent(event: "firstAdViewed", attributes: attributes))
        }
        return events
    }

    func seenEvent() -> SellwildEvent? {
        guard !seenSent else { return nil }
        seenSent = true
        return SellwildEvent(event: "viewSeen", attributes: attributes)
    }

    func listingsErrorEvent(_ message: String) -> SellwildEvent? {
        guard !listingsErrorSent else { return nil }
        listingsErrorSent = true
        return SellwildEvent(event: "listingsError", action: message, attributes: attributes)
    }

    /// `houseAdImpression`: a slot got no paid ad and showed a listing, or the
    /// house image (`listingId` nil). Once per row and listing, as on web: the
    /// house ad shows again after every failed refresh, and views are reused.
    func houseAdImpression(row: Int?, zoneId: String, size: CGSize, listingId: String?) -> SellwildEvent? {
        guard housesSent.insert("\(row ?? -1)|\(zoneId)|\(listingId ?? "")").inserted else { return nil }
        var fields = attributes
        fields["size"] = "\(Int(size.width))x\(Int(size.height))"
        if let row { fields["row"] = "\(row)" }
        if let listingId { fields["listingId"] = listingId }
        return SellwildEvent(
            event: "houseAdImpression", action: listingId == nil ? "image" : "listing",
            label: zoneId, attributes: fields
        )
    }

    var attributes: [String: String] { ["surface": surface.rawValue, "view_id": viewId] }
}

/// The `click` events.
enum SellwildSurfaceEvents {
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

/// `MOBILE_EVENTS_DETAIL`: events per ad slot and per request, for looking into
/// a problem for a few days. Off unless set, because there are several per slot.
///
/// The value is the percent of installs that send them, 0 to 100; `true` is all.
/// An install is always in or out for a given percent, so its events are complete.
enum SellwildEventDetail {
    static let key = "MOBILE_EVENTS_DETAIL"

    static func percent(_ remoteValues: [String: Any]?) -> Double {
        let raw = remoteValues?[key]
        if let number = SellwildSDK.number(raw) { return min(max(number, 0), 100) }
        return SellwildAdRules.truthy(raw) ? 100 : 0
    }

    static func isOn(_ remoteValues: [String: Any]?, uid: String) -> Bool {
        let percent = percent(remoteValues)
        return percent > 0 && bucket(uid) < percent
    }

    /// 0 to 99.99 from the install ID (FNV-1a), the same on Android.
    static func bucket(_ uid: String) -> Double {
        var hash: UInt32 = 2_166_136_261
        for byte in uid.lowercased().utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Double(hash % 10_000) / 100
    }
}

/// Why the SDK asked for an ad: `action` of the detailed `adRequest`. Prebid's
/// own timed refreshes run inside Prebid and send no `adRequest`.
enum SellwildAdRequestReason: String {
    case load, refresh, reattach, retry
    case newRow = "new_row"
}

extension SellwildAPIClient {
    /// `sendEvent`, for the builders above that return nil when there is nothing to send.
    func sendEvent(ifAny event: SellwildEvent?) {
        if let event { sendEvent(event) }
    }

    /// Send only while `MOBILE_EVENTS_DETAIL` is on for this install. The event
    /// is not built otherwise.
    func sendDetail(_ event: @autoclosure () -> SellwildEvent?) {
        if eventsDetail { sendEvent(ifAny: event()) }
    }

    /// Take the event switches and partner code from `config`. Before any event is sent.
    func applyEventSettings(_ config: SellwildConfig) {
        let values = config.remoteValues
        eventsEnabled = SellwildEvents.isEnabled(remoteValues: values)
        eventsDetail = SellwildEventDetail.isOn(values, uid: SellwildSession.shared.uid)
        partnerCode = config.partnerCode
    }
}
