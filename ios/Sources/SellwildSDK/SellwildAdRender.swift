import Foundation

/// The per-render `adRenderSucceeded`, with the winning bidder and its CPM as
/// the web widget sends them (sellwild-widget src/core/surfaces/widgetEvents.ts
/// adRenderEvent: action = bidder, amount = CPM).
///
/// Before 2026-12-08 the app sent only the zone. On WeatherBug that was
/// 380,016,196 renders 2026-11-23..12-06 with no bidder and no price, so the
/// dash's render check (next-sellwild utils/render-check) could not set app
/// renders against what the SSPs billed for the app.
///
/// The bidder and price are known only on the Prebid-only path, where the
/// Prebid banner renders the winning bid itself. A GAM render (.both, .gamOnly)
/// or a native fill does not say which demand won, so it stays zone-only.
public enum SellwildAdRender {
    public static let eventName = "adRenderSucceeded"

    /// The event for one render. A bidder that is missing or blank sends the
    /// zone alone; a CPM that is negative or not a number is left out.
    public static func event(zoneId: String?, bidder: String?, cpm: Double?) -> SellwildEvent {
        let label = zoneId ?? ""
        guard let bidder = bidder?.trimmingCharacters(in: .whitespacesAndNewlines), !bidder.isEmpty else {
            return SellwildEvent(event: eventName, label: label)
        }
        let amount = cpm.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return SellwildEvent(event: eventName, action: bidder, label: label, amount: amount)
    }
}
