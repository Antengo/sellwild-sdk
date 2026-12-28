package com.sellwild.sdk

import org.json.JSONObject
import java.util.Locale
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
 * - `viewSeen`: the surface itself was on screen.
 * - `listingsError`: the feed's listings could not be fetched.
 *
 * A standalone [SellwildAdView] owns its own guard and [SellwildFeedView] shares
 * one across its ad rows, so each event goes once per surface however many
 * slots, refreshes or reloads it has. A new view (navigation) sends them again.
 * In memory only.
 */
class SellwildFirstAdViewedGuard internal constructor(
    /** Set by the owner, so an ad row can never name a feed's surface. */
    internal val surface: Surface,
) {
    constructor() : this(Surface.AD)

    internal enum class Surface(val key: String) { FEED("feed"), AD("ad") }

    /** On every event of the surface, to match them to each other. */
    internal val viewId: String = UUID.randomUUID().toString()

    internal var viewSent = false
        private set
    internal var seenSent = false
        private set
    private var listingsErrorSent = false
    @Volatile private var fired = false
    private val housesSent = mutableSetOf<String>()

    /** Runs [block] the first time only; subsequent calls are no-ops. */
    fun fireOnce(block: () -> Unit) {
        if (fired) return
        synchronized(this) {
            if (fired) return
            fired = true
        }
        block()
    }

    /** `view`, the first time its own surface loads. Null for an ad row in a feed. */
    @Synchronized
    internal fun viewEvent(caller: Surface): SellwildEventFields? {
        if (caller != surface || viewSent) return null
        viewSent = true
        return SellwildEventFields("view", attributes = attributes())
    }

    /**
     * `firstAdViewed` for the first ad request, nothing after. A request made
     * before the surface was asked to load sends the missing `view` first.
     */
    internal fun auctionStartEvents(): List<SellwildEventFields> {
        val events = mutableListOf<SellwildEventFields>()
        fireOnce {
            viewEvent(surface)?.let { events += it }
            events += SellwildEventFields("firstAdViewed", attributes = attributes())
        }
        return events
    }

    @Synchronized
    internal fun seenEvent(): SellwildEventFields? {
        if (seenSent) return null
        seenSent = true
        return SellwildEventFields("viewSeen", attributes = attributes())
    }

    @Synchronized
    internal fun listingsErrorEvent(message: String?): SellwildEventFields? {
        if (listingsErrorSent) return null
        listingsErrorSent = true
        return SellwildEventFields("listingsError", action = message, attributes = attributes())
    }

    /**
     * `houseAdImpression`: a slot got no paid ad and showed a listing, or the
     * house image ([listingId] null). Once per row and listing, as on web: the
     * house ad shows again after every failed refresh, and views are reused.
     */
    @Synchronized
    internal fun houseAdImpression(
        row: Int?,
        zoneId: String,
        width: Int,
        height: Int,
        listingId: String?,
    ): SellwildEventFields? {
        if (!housesSent.add("${row ?: -1}|$zoneId|${listingId.orEmpty()}")) return null
        return SellwildEventFields(
            event = "houseAdImpression",
            action = if (listingId == null) "image" else "listing",
            label = zoneId,
            attributes = attributes() + buildMap {
                put("size", "${width}x$height")
                row?.let { put("row", "$it") }
                listingId?.let { put("listingId", it) }
            },
        )
    }

    internal fun attributes(): Map<String, Any?> = mapOf("surface" to surface.key, "view_id" to viewId)
}

/** The `click` events. */
internal object SellwildSurfaceEvents {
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

/**
 * `MOBILE_EVENTS_DETAIL`: events per ad slot and per request, for looking into a
 * problem for a few days. Off unless set, because there are several per slot.
 *
 * The value is the percent of installs that send them, 0 to 100; `true` is all.
 * An install is always in or out for a given percent, so its events are complete.
 */
internal object SellwildEventDetail {
    const val KEY = "MOBILE_EVENTS_DETAIL"

    fun percent(remoteJson: String?): Double {
        val obj = remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return 0.0
        val raw = if (obj.has(KEY) && !obj.isNull(KEY)) obj.get(KEY) else return 0.0
        SellwildAdRules.number(raw)?.let { return it.coerceIn(0.0, 100.0) }
        return if (SellwildAdRules.truthy(raw)) 100.0 else 0.0
    }

    fun isOn(remoteJson: String?, uid: String): Boolean {
        val percent = percent(remoteJson)
        return percent > 0 && bucket(uid) < percent
    }

    /** 0 to 99.99 from the install ID (FNV-1a), the same on iOS. */
    fun bucket(uid: String): Double {
        var hash = 2_166_136_261u
        for (byte in uid.lowercase(Locale.ROOT).toByteArray()) {
            hash = (hash xor (byte.toUInt() and 0xFFu)) * 16_777_619u
        }
        return (hash % 10_000u).toDouble() / 100
    }
}

/**
 * Why the SDK asked for an ad: `action` of the detailed `adRequest`. Prebid's own
 * timed refreshes run inside Prebid and send no `adRequest`.
 */
internal enum class SellwildAdRequestReason(val key: String) {
    LOAD("load"), REFRESH("refresh"), REATTACH("reattach"), RETRY("retry"), NEW_ROW("new_row")
}

/** Queue [fields], or do nothing when a builder above had nothing to send. */
internal fun SellwildEventQueue.track(fields: SellwildEventFields?) {
    if (fields == null) return
    track(fields.event, action = fields.action, label = fields.label, attributes = fields.attributes)
}

/** Send only while `MOBILE_EVENTS_DETAIL` is on for this install; not built otherwise. */
internal inline fun SellwildEventQueue.trackDetail(fields: () -> SellwildEventFields?) {
    if (detail) track(fields())
}

/** Take the event switches and partner code from [config]. Before any event is sent. */
internal fun SellwildEventQueue.applySettings(config: SellwildConfig) {
    enabled = SellwildEvents.isEnabled(config.remoteJson)
    detail = SellwildEventDetail.isOn(config.remoteJson, uid)
    partnerCode = config.partnerCode
}
