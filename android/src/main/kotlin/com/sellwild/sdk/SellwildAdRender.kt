package com.sellwild.sdk

/**
 * The per-render `adRenderSucceeded`, with the winning bidder and its CPM as
 * the web widget sends them (sellwild-widget src/core/surfaces/widgetEvents.ts
 * adRenderEvent: action = bidder, amount = CPM).
 *
 * Before 2026-12-08 the app sent only the zone. On WeatherBug that was
 * 380,016,196 renders 2026-11-23..12-06 with no bidder and no price, so the
 * dash's render check (next-sellwild utils/render-check) could not set app
 * renders against what the SSPs billed for the app.
 *
 * The bidder and price are known only on the Prebid-only path, where the
 * Prebid banner renders the winning bid itself. A GAM render (BOTH, GAM_ONLY)
 * or a native fill does not say which demand won, so it stays zone-only.
 */
object SellwildAdRender {
    const val EVENT = "adRenderSucceeded"

    /** What one render sends beside its zone: the bidder, and its CPM. */
    data class Render(val action: String?, val amount: Double?)

    /**
     * A bidder that is missing or blank sends the zone alone; a CPM that is
     * negative or not a number is left out.
     */
    fun of(bidder: String?, cpm: Double?): Render {
        val name = bidder?.trim()?.takeIf { it.isNotEmpty() } ?: return Render(null, null)
        return Render(name, cpm?.takeIf { it.isFinite() && it >= 0.0 })
    }
}
