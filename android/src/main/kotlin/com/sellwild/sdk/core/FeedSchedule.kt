package com.sellwild.sdk.core

import com.sellwild.sdk.SellwildHouseAd
import com.sellwild.sdk.SellwildListing
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity

/** One row of the native feed. Ad rows carry the GPID for their slot (base, or base#n). */
internal sealed class FeedRow {
    object Header : FeedRow()

    data class Listing(val listing: SellwildListing) : FeedRow()

    /** A blank stand-in for the nth listing, until listings arrive (MOBILE_FEED_ADS_BEFORE_LISTINGS only). */
    data class Placeholder(val index: Int) : FeedRow()

    /** An ad row: its zone and the GPID for its slot. */
    sealed class Ad : FeedRow() {
        abstract val zoneId: String
        abstract val gpid: String?

        abstract fun withGpid(gpid: String): Ad
    }

    /** A `G` token: a 300x250 GAM ad. */
    data class GamAd(override val zoneId: String, override val gpid: String? = null) : Ad() {
        override fun withGpid(gpid: String) = copy(gpid = gpid)
    }

    /** A `D` token: a 300x250 direct ad unit (identical to [GamAd] until a direct-served path lands). */
    data class DirectAd(override val zoneId: String, override val gpid: String? = null) : Ad() {
        override fun withGpid(gpid: String) = copy(gpid = gpid)
    }

    /** A `B` token: a 320x50 banner. */
    data class Banner(override val zoneId: String, override val gpid: String? = null) : Ad() {
        override fun withGpid(gpid: String) = copy(gpid = gpid)
    }
}

/**
 * The COL1 row scheduler, pure: one row per token, left to right, after a header.
 * `L` is the next listing, `G`/`D` a 300x250 ad on the next MOBILE_ZID zone (round robin),
 * `B` a 320x50 banner on the banner zone. Unknown tokens are ignored for forward
 * compatibility.
 */
internal object FeedSchedule {
    const val DEFAULT = "LLGLLGLLG"

    /** How many listing stand-ins [placeholderRows] shows. */
    const val PLACEHOLDER_LISTINGS = 4

    private const val LISTING_KEY = "listing:"

    /** COL1 upper-cased, or [DEFAULT] when it is unset or blank. */
    fun normalize(col1: String?): String = (col1?.takeIf { it.isNotBlank() } ?: DEFAULT).uppercase()

    /**
     * The banner zone: the first non-blank of MOBILE_BANNER_ZID, BANNER_ZID and
     * BOTTOM_BANNER_ZID. The CDN can ship MOBILE_BANNER_ZID as "", which must not shadow
     * the BANNER_ZID fallback.
     */
    fun bannerZone(mobileBannerZid: String?, bannerZid: String?, bottomBannerZid: String?): String? =
        listOf(mobileBannerZid, bannerZid, bottomBannerZid).firstOrNull { !it.isNullOrBlank() }

    /**
     * The rows for [schedule]. Null [listings] have not arrived yet: every `L` is then a
     * [FeedRow.Placeholder]. An ad token with no zone to fill is dropped and reported as
     * feed.ad_zone.missing, one issue per kind with the count dropped.
     *
     * [kept] are the first rows of this schedule as the reader has seen them, header included:
     * they come out the same, a listing slot that was empty among them stays empty, and
     * [listings] (which starts with their listings) fills the slots below.
     *
     * GPIDs: [gpidBase] resolves each ad slot's base. A base used by exactly one slot is used
     * as is; a base shared by k slots becomes base#1 … base#k in row order.
     */
    @Suppress("LongParameterList") // the schedule, what fills its slots, and the rows to keep
    fun build(
        schedule: String,
        listings: List<SellwildListing>?,
        gamZones: List<String>,
        bannerZone: String?,
        kept: List<FeedRow> = emptyList(),
        gpidBase: (String) -> String?,
    ): Resolved<List<FeedRow>> {
        val rows = mutableListOf<FeedRow>(FeedRow.Header)
        val slots = ListingSlots(listings, kept)
        var gamIdx = 0
        var droppedGam = 0
        var droppedBanner = 0

        for (token in schedule) {
            when (token) {
                'L' -> slots.next()?.let { rows += it }
                'G', 'D' -> {
                    val zone = pickZone(gamZones, gamIdx++)
                    when {
                        zone == null -> droppedGam++
                        token == 'G' -> rows += slots.pass(FeedRow.GamAd(zone))
                        else -> rows += slots.pass(FeedRow.DirectAd(zone))
                    }
                }
                'B' -> when {
                    bannerZone.isNullOrEmpty() -> droppedBanner++
                    else -> rows += slots.pass(FeedRow.Banner(bannerZone))
                }
            }
        }

        val issues = listOfNotNull(
            dropped(droppedGam, "COL1 G/D rows dropped: no MOBILE_ZID zone"),
            dropped(droppedBanner, "COL1 B rows dropped: no banner zone"),
        )
        return Resolved(withGpids(rows, gpidBase), issues)
    }

    /** What fills the `L` slots of a [build], in order: the kept rows' own, then the listings left. */
    private class ListingSlots(listings: List<SellwildListing>?, kept: List<FeedRow>) {
        private val keptLeft = ArrayDeque(kept.drop(1))
        private val left = listings?.run { drop(kept.count { it is FeedRow.Listing }).iterator() }
        private var placeholders = 0

        /** The next `L` slot's row, or null for a slot that stays empty. */
        fun next(): FeedRow? = when {
            left == null -> FeedRow.Placeholder(placeholders++)
            keptLeft.isNotEmpty() -> if (keptLeft.first() is FeedRow.Listing) keptLeft.removeFirst() else null
            left.hasNext() -> FeedRow.Listing(left.next())
            else -> null
        }

        /** An ad slot goes by with [row]. The kept rows hold the same ad there. */
        fun pass(row: FeedRow): FeedRow {
            keptLeft.removeFirstOrNull()
            return row
        }
    }

    /** [rows] with each ad row's GPID: its base when only it uses it, else base#n in row order. */
    private fun withGpids(rows: List<FeedRow>, gpidBase: (String) -> String?): List<FeedRow> {
        val bases = rows.map { row -> (row as? FeedRow.Ad)?.let { gpidBase(it.zoneId) } }
        val counts = bases.filterNotNull().groupingBy { it }.eachCount()
        val seen = mutableMapOf<String, Int>()
        return rows.zip(bases) { row, base ->
            when {
                row !is FeedRow.Ad || base == null -> row
                counts.getValue(base) == 1 -> row.withGpid(base)
                else -> {
                    val n = (seen[base] ?: 0) + 1
                    seen[base] = n
                    row.withGpid("$base#$n")
                }
            }
        }
    }

    /**
     * The top of the feed before any listing has arrived: the schedule's rows
     * with a blank stand-in for each listing, cut off after [count] of them.
     * Ad rows get the GPID they will have in the full feed. Just the header
     * when that stretch holds no ad row, since the only point is to start those
     * ads early.
     */
    fun placeholderRows(
        schedule: String,
        gamZones: List<String>,
        bannerZone: String?,
        count: Int = PLACEHOLDER_LISTINGS,
        gpidBase: (String) -> String?,
    ): Resolved<List<FeedRow>> {
        val full = build(schedule, null, gamZones, bannerZone, gpidBase = gpidBase)
        val top = full.value.takeWhile { it !is FeedRow.Placeholder || it.index < count }
        val hasAd = top.any { it is FeedRow.Ad }
        return full.copy(value = if (hasAd && count > 0) top else listOf(FeedRow.Header))
    }

    /**
     * A name for each row that stays the same while the row does: ad rows by
     * their order among the ads (and zone), listings by id, stand-ins by
     * number. Used by SellwildFeedDiff.
     */
    fun keys(rows: List<FeedRow>): List<String> {
        var ad = 0
        val seen = mutableMapOf<String, Int>()
        return rows.map { row ->
            when (row) {
                is FeedRow.Header -> "header"
                is FeedRow.Listing -> {
                    val n = (seen[row.listing.id] ?: 0) + 1
                    seen[row.listing.id] = n
                    "$LISTING_KEY${row.listing.id}#$n"
                }
                is FeedRow.Placeholder -> "placeholder:${row.index}"
                is FeedRow.GamAd -> "ad:${ad++}:G:${row.zoneId}"
                is FeedRow.DirectAd -> "ad:${ad++}:D:${row.zoneId}"
                is FeedRow.Banner -> "ad:${ad++}:B:${row.zoneId}"
            }
        }
    }

    /** Whether a row's name of [keys] is a listing's. */
    fun isListingKey(key: String): Boolean = key.startsWith(LISTING_KEY)

    /**
     * The listing that house-backfills the ad slot at [position] (MREC rows, when no CMS house
     * image is set): one with a photo, rotating by position, not already shown as a listing row
     * in [rows] or one of [inHouseCards] unless every candidate is. Null when there are no
     * listings.
     */
    fun houseListing(
        listings: List<SellwildListing>,
        rows: List<FeedRow>,
        position: Int,
        inHouseCards: Set<String> = emptySet(),
    ): SellwildListing? {
        val shownIds = rows.filterIsInstance<FeedRow.Listing>().map { it.listing.id }.toSet()
        return SellwildHouseAd.pickListing(listings, position, shownIds + inHouseCards)
    }

    /** The zone for the [idx]th G/D token: round robin over [zones]; null when there are none or it is empty. */
    fun pickZone(zones: List<String>, idx: Int): String? {
        if (zones.isEmpty()) return null
        return zones[idx % zones.size].takeIf { it.isNotEmpty() }
    }

    private fun dropped(count: Int, what: String): Issue? =
        if (count == 0) {
            null
        } else {
            Issue(
                SellwildFailureCode.FEED_AD_ZONE_MISSING,
                SellwildFailureComponent.FEED,
                SellwildFailureSeverity.WARN,
                message = "$what ($count)",
            )
        }
}
