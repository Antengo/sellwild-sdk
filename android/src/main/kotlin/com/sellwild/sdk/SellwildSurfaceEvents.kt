package com.sellwild.sdk

import java.util.UUID

/** One event's fields, before the queue stamps it. */
internal data class SellwildEventFields(
    val event: String,
    val action: String? = null,
    val label: String? = null,
    val attributes: Map<String, Any?>? = null,
)

/**
 * The once-only events of one ad *surface*: a feed, or a banner used on its own.
 *
 * - `view`: the surface was set up and asked to load. No ad request needed.
 * - `firstAdViewed`: its first auction started, as on web. Despite the name it
 *   does not mean an ad was drawn or seen (`adRenderSucceeded` says that).
 *
 * A standalone [SellwildAdView] owns its own guard and [SellwildFeedView] shares
 * one across its ad rows, so each event goes once per surface however many
 * slots, refreshes or reloads it has. A new view (navigation) sends both again.
 * In memory only.
 */
class SellwildFirstAdViewedGuard {
    internal enum class Surface(val key: String) { FEED("feed"), AD("ad") }

    /** On both events, so a `view` can be matched to its `firstAdViewed`. */
    internal val viewId: String = UUID.randomUUID().toString()
    private var surface: Surface? = null
    @Volatile private var fired = false

    /** Runs [block] the first time only; subsequent calls are no-ops. */
    fun fireOnce(block: () -> Unit) {
        if (fired) return
        synchronized(this) {
            if (fired) return
            fired = true
        }
        block()
    }

    /**
     * The `view` event the first time, null after. The first caller names the
     * surface: a feed calls this before any of its ad rows can.
     */
    @Synchronized
    internal fun viewEvent(surface: Surface): SellwildEventFields? {
        if (this.surface != null) return null
        this.surface = surface
        return SellwildEventFields("view", attributes = attributes())
    }

    /** The `firstAdViewed` event the first time, null after. */
    internal fun auctionStartEvent(): SellwildEventFields? {
        var event: SellwildEventFields? = null
        fireOnce { event = SellwildEventFields("firstAdViewed", attributes = attributes()) }
        return event
    }

    private fun attributes(): Map<String, Any?> =
        mapOf("surface" to (surface ?: Surface.AD).key, "view_id" to viewId)
}

/** `houseAdImpression` and listing `click`, with the fields the web widget sends. */
internal object SellwildSurfaceEvents {
    /**
     * A slot got no paid ad and showed a listing, or the house image
     * ([listingId] null).
     */
    fun houseAdImpression(zoneId: String, width: Int, height: Int, listingId: String?) = SellwildEventFields(
        event = "houseAdImpression",
        action = if (listingId == null) "image" else "listing",
        label = zoneId,
        attributes = buildMap {
            put("size", "${width}x$height")
            listingId?.let { put("listingId", it) }
        },
    )

    /**
     * A tap on a listing. `label` is the listing ID, as on web. Ad clicks are
     * also `click`, with the zone in `label`: `target` tells them apart.
     */
    fun listingClick(listing: SellwildListing): SellwildEventFields? {
        if (listing.id.isEmpty()) return null
        return SellwildEventFields(
            event = "click",
            label = listing.id,
            attributes = buildMap {
                put("target", "listing")
                listing.dataSourceId?.takeIf { it.isNotEmpty() }?.let { put("dataSourceId", it) }
            },
        )
    }

    fun adClick(zoneId: String?, bidder: String? = null) = SellwildEventFields(
        event = "click", action = bidder, label = zoneId.orEmpty(), attributes = mapOf("target" to "ad"),
    )
}

/** Queue [fields], or do nothing when a builder above had nothing to send. */
internal fun SellwildEventQueue.track(fields: SellwildEventFields?) {
    if (fields == null) return
    track(fields.event, action = fields.action, label = fields.label, attributes = fields.attributes)
}

/** Take the kill switch and partner code from [config]. Before any event is sent. */
internal fun SellwildEventQueue.applySettings(config: SellwildConfig) {
    enabled = SellwildEvents.isEnabled(config.remoteJson)
    partnerCode = config.partnerCode
}
