package com.sellwild.sdk

/** One analytics event as the feed builds it, before the queue stamps `uid` and `createdTime`. */
internal data class SellwildFeedEvent(
    val event: String,
    val label: String? = null,
    val attributes: Map<String, String> = emptyMap(),
)

/**
 * The feed's events (spec/FEED-PARITY.md section 7): pure builders. Every
 * attribute is a string; empty ones are left out.
 */
internal object SellwildFeedEvents {

    const val WIDGET_TYPE = "app"

    private fun clean(vararg pairs: Pair<String, String?>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        for ((k, v) in pairs) if (!v.isNullOrEmpty()) out[k] = v
        return out
    }

    /**
     * The one event of a tap on a listing, in a feed card or a house ad: the dealer
     * rule's click event for a listing of its data source (the car dealer feed),
     * else `click`. `label` is the listing id, as on web. Ad clicks are also `click`,
     * with the zone in `label` ([SellwildSurfaceEvents.adClick]): `target` tells them
     * apart. Null without an id. [tag] is null outside a feed.
     */
    fun click(
        listing: SellwildListing,
        slug: String,
        partnerCode: String,
        tag: SellwildFeedTag?,
        rules: SellwildLinkRules,
    ): SellwildFeedEvent? {
        if (listing.id.isEmpty()) return null
        val dealer = rules.dealer
        val event = if (dealer != null && dealer.dataSource == listing.dataSourceId) dealer.clickEvent else "click"
        return SellwildFeedEvent(
            event,
            listing.id,
            clean(
                "target" to "listing",
                "dataSourceId" to listing.dataSourceId,
                "widgetType" to WIDGET_TYPE,
                "widgetName" to slug,
                "code" to partnerCode,
                "version" to SellwildSDK.SDK_VERSION,
                "release" to SellwildSDK.SDK_VERSION,
                "swx" to tag?.swx,
                "swr" to tag?.swr,
                "swv" to tag?.swv,
            ),
        )
    }

    /** The load's `feedView` with the pf_* fields, or null when there is nothing to send. */
    fun feedView(exposure: SellwildFeedExposure, partnerCode: String): SellwildFeedEvent? {
        val pf = exposure.attributes()
        if (pf.isEmpty()) return null
        return SellwildFeedEvent(
            "feedView",
            null,
            clean("code" to partnerCode, "release" to SellwildSDK.SDK_VERSION) + pf
        )
    }
}

/**
 * One feed load's exposure: the web's blockerCheck feed fields (the pf_*
 * attributes of its `src/failures/perf.ts`), sent as `feedView`. Thread-safe.
 *
 * - pf_fx / pf_fr / pf_fv / pf_fc once a card of the feed was viewable, with
 *   pf_fk (clicks on non-local cards), pf_fo (of them, the ones that left
 *   sellwild.com) and pf_ids (the listings whose cards were viewable, house
 *   cards apart).
 * - Per local kind (cars pf_c*, sports pf_l*), once a card of that kind was
 *   drawn: f the first file drawn, s its listings seen (viewable, each once),
 *   k its clicks, o its off-site clicks; x the next files seen or clicked as
 *   `file:seen:clicks:offsite`, comma-separated, at most 4.
 * - pf_cr / pf_lr: why the load's slice of a kind was or was not shown,
 *   whether or not a card was drawn.
 */
internal class SellwildFeedExposure(
    private val tag: SellwildFeedTag?,
    private val feedUrl: String,
    /** The load's own, which fills up while its local files answer: read when the event is sent. */
    private val sliceReads: SellwildSliceReads = SellwildSliceReads(),
) {

    private class LocalCounts(val file: String) {
        val seen = HashSet<String>()
        var clicks = 0
        var offsite = 0
    }

    private var feedSeen = false
    private var feedClicks = 0
    private var feedClicksOffsite = 0
    private val idsSeen = LinkedHashSet<String>()
    private val locals = HashMap<SellwildLocalKind, MutableList<LocalCounts>>()

    @Synchronized fun noteFeedSeen() { feedSeen = true }

    /** A listing card of the feed (not a house card) was viewable: one of pf_ids, in the order seen. */
    @Synchronized fun noteListingSeen(id: String) {
        if (idsSeen.size < MAX_IDS && LISTING_ID.matches(id)) idsSeen += id
    }

    @Synchronized fun noteFeedClick(offsite: Boolean) {
        feedClicks++
        if (offsite) feedClicksOffsite++
    }

    /** A card drew a listing of a local file: the first file of a kind is pf_cf / pf_lf, the next 4 pf_cx / pf_lx. */
    @Synchronized fun noteLocalDrawn(kind: SellwildLocalKind, file: String) {
        val files = locals.getOrPut(kind) { ArrayList() }
        if (files.size > SellwildLocalFeeds.MAX_EXTRA_LOCAL_FILES || files.any { it.file == file }) return
        files.add(LocalCounts(file))
    }

    @Synchronized fun noteLocalSeen(kind: SellwildLocalKind, file: String, listingId: String) {
        counts(kind, file)?.let { it.seen.add(listingId) }
    }

    @Synchronized fun noteLocalClick(kind: SellwildLocalKind, file: String, offsite: Boolean) {
        val c = counts(kind, file) ?: return
        c.clicks++
        if (offsite) c.offsite++
    }

    /** Whether the reader has seen or tapped anything the `feedView` counts. */
    @get:Synchronized
    val hasCounts: Boolean get() = feedSeen || locals.values.any { files -> files.any { it.clicks > 0 } }

    private fun counts(kind: SellwildLocalKind, file: String) = locals[kind]?.firstOrNull { it.file == file }

    @Synchronized fun attributes(): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        if (feedSeen) {
            val t = tag ?: SellwildFeedTag.base("")
            out["pf_fx"] = t.swx
            out["pf_fr"] = t.swr
            if (t.swv.isNotEmpty()) out["pf_fv"] = t.swv
            val code = t.swc.ifEmpty { SellwildFeedSlices.feedCode(feedUrl) }
            if (code.isNotEmpty()) out["pf_fc"] = code
            out["pf_fk"] = count(feedClicks)
            out["pf_fo"] = count(feedClicksOffsite)
            if (idsSeen.isNotEmpty()) out["pf_ids"] = idsSeen.joinToString(",")
        }
        for (kind in SellwildLocalKind.values()) {
            val p = kind.prefix
            sliceReads.of(kind)?.let { out["${p}r"] = it }
            val files = locals[kind].orEmpty()
            if (files.isEmpty()) continue
            val first = files[0]
            out["${p}f"] = first.file
            out["${p}s"] = count(first.seen.size)
            out["${p}k"] = count(first.clicks)
            out["${p}o"] = count(first.offsite)
            val extra = files.drop(1).filter { it.seen.isNotEmpty() || it.clicks > 0 }
            if (extra.isNotEmpty()) {
                out["${p}x"] = extra.joinToString(",") {
                    listOf(it.file, count(it.seen.size), count(it.clicks), count(it.offsite)).joinToString(":")
                }
            }
        }
        return out
    }

    private fun count(n: Int): String = n.coerceIn(0, MAX_COUNT).toString()

    companion object {
        const val MAX_COUNT = 9999

        /** The most listings pf_ids names. */
        const val MAX_IDS = 40
        private val LISTING_ID = Regex("^[0-9]{1,20}$")
    }
}

/** Queue [e], or do nothing when its builder had nothing to send. */
internal fun SellwildEventQueue.track(e: SellwildFeedEvent?) {
    if (e == null) return
    track(e.event, label = e.label, attributes = e.attributes)
}
