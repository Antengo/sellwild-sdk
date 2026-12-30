package com.sellwild.sdk

import java.util.Collections
import java.util.IdentityHashMap

/**
 * Which local file each mixed-in listing came from, by object identity (a feed listing
 * with the same id is not local).
 */
internal class SellwildLocalTags {
    private val tags = IdentityHashMap<SellwildListing, SellwildLocalTag>()

    @Synchronized fun tag(listings: List<SellwildListing>?, kind: SellwildLocalKind, file: String?) {
        if (listings == null || file == null) return
        for (l in listings) tags[l] = SellwildLocalTag(kind, file)
    }

    @Synchronized fun of(listing: SellwildListing): SellwildLocalTag? = tags[listing]
}

/** pf_cr / pf_lr: why a load's slice of each kind was or was not shown. Filled as the local files answer. */
internal class SellwildSliceReads {
    private val reads = HashMap<SellwildLocalKind, String>()

    @Synchronized fun note(kind: SellwildLocalKind, why: String) {
        reads[kind] = why
    }

    @Synchronized fun of(kind: SellwildLocalKind): String? = reads[kind]
}

/** What a load draws before all of it is in (spec 8.3). Each call returns when the view has drawn it. */
internal interface SellwildFeedDraws {
    /** No cards so far: the ad rows can go up alone. */
    suspend fun adsAlone()

    /** The cards are in, their local files are not: [feed] has the listings without them. */
    suspend fun feed(feed: SellwildFeedLoad)

    /** Draws nothing: the caller waits for the whole load. */
    object None : SellwildFeedDraws {
        override suspend fun adsAlone() = Unit
        override suspend fun feed(feed: SellwildFeedLoad) = Unit
    }
}

/** One feed load's result: the listings in order, and what the view needs to count and tag them. */
@Suppress("LongParameterList") // a plain result holder, one field per thing the view reads
internal class SellwildFeedLoad(
    /** The cards that came first: the slices or the listings feed, with no local listing. */
    private val cards: List<SellwildListing>,
    val feedUrl: String,
    /** The click tag of the feed shown (base, a slice, or the slices fallback). */
    val tag: SellwildFeedTag,
    val localTags: SellwildLocalTags = SellwildLocalTags(),
    /** The slice each slice listing came from, by listing id. */
    private val sliceOfListing: Map<String, String> = emptyMap(),
    val sliceReads: SellwildSliceReads = SellwildSliceReads(),
    /** Whether a car lane is on (slice cards then take the car card's look). */
    val hasCarLanes: Boolean = false,
    /** Reads the extra car files for house cards; null with no lane on. */
    val moreCars: (suspend () -> List<SellwildListing>)? = null,
    /** The cards to show: [cards], or those with the local listings among them. */
    val listings: List<SellwildListing> = cards,
) {
    /** Whether [listings] has local listings among the cards. */
    val isMixed: Boolean get() = listings !== cards

    /** This load showing [listings]. */
    fun showing(listings: List<SellwildListing>) = SellwildFeedLoad(
        cards = cards,
        feedUrl = feedUrl,
        tag = tag,
        localTags = localTags,
        sliceOfListing = sliceOfListing,
        sliceReads = sliceReads,
        hasCarLanes = hasCarLanes,
        moreCars = moreCars,
        listings = listings,
    )

    /**
     * This load under the first [kept] of its cards, which the reader has already seen (spec
     * 8.3.5): they stay in their places. They come out of the mixed list, and the rest of it
     * follows in its order, no id twice.
     */
    fun keeping(kept: Int): SellwildFeedLoad {
        val out = ArrayList(cards.take(kept))
        val placed = Collections.newSetFromMap(IdentityHashMap<SellwildListing, Boolean>()).apply { addAll(out) }
        val ids = out.mapNotNullTo(HashSet()) { SellwildFeedLoader.idOf(it) }
        for (listing in listings) {
            val id = SellwildFeedLoader.idOf(listing)
            if (listing !in placed && (id == null || ids.add(id))) out.add(listing)
        }
        return showing(out)
    }

    fun localTagOf(listing: SellwildListing): SellwildLocalTag? = localTags.of(listing)

    fun sliceOf(listing: SellwildListing): String? = SellwildFeedLoader.idOf(listing)?.let { sliceOfListing[it] }

    /** The slice or local file whose step a viewable card of [listing] moves on, or null. */
    fun stepFileOf(listing: SellwildListing): String? {
        val local = localTagOf(listing)
        return if (local != null) local.file else sliceOf(listing)
    }
}
