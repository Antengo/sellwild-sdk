package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject

/**
 * The feed's click tag: experiment, arm and ranking version (`swx`, `swr`,
 * `swv`), plus the pub code a slice reader carries (`swc`). Every sellwild.com
 * listing link carries it as `sw=<feedTag>`, and clicks and the feedView
 * event send it (spec/FEED-PARITY.md sections 2.8, 5.3 and 7).
 */
internal data class SellwildFeedTag(
    val swx: String,
    val swr: String,
    val swv: String = "",
    val swc: String = "",
) {
    companion object {
        const val BASE = "base"
        const val CONTROL = "control"
        const val FALLBACK = "fallback"

        /** A feed with no test: base, control, the file's rv. */
        fun base(rv: String?): SellwildFeedTag = SellwildFeedTag(BASE, CONTROL, rv.orEmpty())

        /** A slices reader who is shown the feed file, and why ([SellwildSliceMiss]): under a valid code only. */
        fun fallback(pubCode: String, reason: String): SellwildFeedTag = SellwildFeedTag(
            SellwildFeedSlices.EXPERIMENT,
            FALLBACK,
            swv = reason,
            swc = if (SellwildFeedSlices.isPubCode(pubCode)) pubCode else "",
        )
    }
}

/** Why a reader on the slices side was shown the listings feed (spec 2.10). */
internal object SellwildSliceMiss {
    const val NO_CODE = "no-code"
    const val MANIFEST = "manifest"
    const val NO_SLICES = "no-slices"
    const val FETCH = "fetch"
    const val EMPTY = "empty"

    /** Only slow: counted by its tag, never reported. */
    const val TIMEOUT = "timeout"
}

/** One slice's listings, as its file gave them, and the file's own rv. */
internal class SellwildSliceFile(val id: String, val listings: List<SellwildListing>, val rv: String?)

/** Slices as one list, the slice each listing id counts for, and the tag they are counted under. */
internal class SellwildJoinedSlices(
    val listings: List<SellwildListing>,
    val sliceOf: Map<String, String>,
    val tag: SellwildFeedTag,
)

/**
 * The slice library (remote config `SLICES`): pure parts. Mirrors the web
 * widget's `src/utils/slices.ts` and the pick of `src/core/utils/stateSlices.ts`
 * (spec/FEED-PARITY.md section 2). The fetching lives in [SellwildFeedLoader].
 */
@Suppress("TooManyFunctions") // one small pure helper per spec 2 rule, each matched by a vector
internal object SellwildFeedSlices {

    const val EXPERIMENT = "slices"

    /** How long the manifest, and then each slice file, may take. The two waits below decide long before. */
    const val FETCH_MS = 15_000L

    /** With no slice here this long after the load started, the listings feed is asked for too. */
    const val BACKUP_MS = 1500L

    /** How long after the load started the slices may still take the place of a listings feed that is in. */
    const val WAIT_MS = 3000L

    /** SLICE_COUNT past this reads this many: each slice is a request. */
    const val MAX_SLICE_COUNT = 4

    /** Appended to the reader id before hashing, so a reader's side says nothing about where their slices start. */
    private const val SHARE_SALT = ":slices-share"
    private const val ALL_PERCENT = 100

    private val SHARE_TEXT = Regex("^\\s*[0-9]{1,3}\\s*$")
    private val SLICE_ID = Regex("^s-[a-z0-9]{1,12}$")
    private val PUB_CODE = Regex("^[A-Za-z0-9_-]{1,40}$")
    private val FEED_CODE = Regex("listings-img-data-sm(?:-(?:avif|rss))?(?:-([^/?#]+))?(?:[?#]|$)")
    private val SCHEME_AND_HOST = Regex("^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?//[^/]*")
    private const val MAX_FEED_CODE = 64

    fun isPubCode(code: String): Boolean = PUB_CODE.matches(code)

    /** SLICES_SHARE as a percent of readers: a whole 0 to 100, as a number or 1 to 3 digits of text; else 100. */
    fun slicesShareOf(share: Any?): Int {
        val percent = when {
            share is Number -> share.toDouble()
            share is String && SHARE_TEXT.matches(share) -> share.trim().toDouble()
            else -> Double.NaN
        }
        val whole = percent % 1.0 == 0.0
        return if (whole && percent >= 0 && percent <= ALL_PERCENT) percent.toInt() else ALL_PERCENT
    }

    /** Whether a reader reads slices: their id decides, so they stay on one side; with none, [random] (0 to 1). */
    fun onSlicesSide(share: Any?, readerId: String?, random: Double): Boolean {
        val percent = slicesShareOf(share)
        return when {
            percent == ALL_PERCENT || percent == 0 -> percent == ALL_PERCENT
            readerId.isNullOrEmpty() -> random * ALL_PERCENT < percent
            else -> SellwildFeedHash.fnv1a32(readerId + SHARE_SALT) % ALL_PERCENT < percent
        }
    }

    private var roll: Double? = null

    /** One random number (0 to 1) per app run, so a reader with no id stays on one side of SLICES_SHARE. */
    @Synchronized fun appRoll(rng: () -> Double): Double = roll ?: rng().also { roll = it }

    /** Forgets the app run's random number. Tests only. */
    @Synchronized internal fun resetForTests() {
        roll = null
    }

    /**
     * The slices as one list: one listing from each in turn, in pick order, for a slice is one
     * kind of thing and would fill a phone's screen with it. An id already placed is dropped,
     * and counts for the slice that placed it. The first of [files] is the slice the view is
     * counted for.
     */
    fun joinSlices(files: List<SellwildSliceFile>, manifest: JSONObject, pubCode: String): SellwildJoinedSlices {
        val listings = ArrayList<SellwildListing>()
        val sliceOf = HashMap<String, String>()
        for (i in 0 until files.maxOf { it.listings.size }) {
            for (file in files) {
                val listing = file.listings.getOrNull(i)
                val id = listing?.let { SellwildFeedLoader.idOf(it) }
                // One with no id has nothing to compare, so it is kept.
                if (listing == null || id != null && id in sliceOf) continue
                if (id != null) sliceOf[id] = file.id
                listings.add(listing)
            }
        }
        val rv = manifest.opt("rv") as? String ?: files[0].rv
        return SellwildJoinedSlices(listings, sliceOf, SellwildFeedTag(EXPERIMENT, files[0].id, rv.orEmpty(), pubCode))
    }

    /** Everything before the feed URL's file name: `https://cache.sellwild.com`. */
    fun cacheBase(feedUrl: String): String {
        val path = feedUrl.split('?', '#')[0]
        val slash = path.lastIndexOf('/')
        return if (slash < 0) "" else path.substring(0, slash)
    }

    fun manifestUrl(feedUrl: String, pubCode: String): String =
        "${cacheBase(feedUrl)}/slices/pubs/$pubCode.json"

    /** The slice's file in the feed's own image format (`-avif` when the feed URL has it). */
    fun sliceUrl(feedUrl: String, id: String): String =
        "${cacheBase(feedUrl)}/slices/$id${if (feedUrl.contains("-avif")) "-avif" else ""}"

    /** The step store key of a pub's slices. */
    fun stepKey(pubCode: String): String = "$EXPERIMENT:$pubCode"

    /**
     * The distinct slice ids of a manifest's `slices`, in order. An entry is
     * an id or a list whose first item is the id; anything that is not a
     * slice id is left out.
     */
    fun manifestSliceIds(manifest: Any?): List<String> {
        val list = (manifest as? JSONObject)?.opt("slices") as? JSONArray ?: return emptyList()
        val ids = ArrayList<String>()
        for (i in 0 until list.length()) {
            val entry = list.opt(i)
            val id = if (entry is JSONArray) entry.opt(0) else entry
            if (id is String && SLICE_ID.matches(id) && id !in ids) ids.add(id)
        }
        return ids
    }

    /** SLICE_COUNT as the number of slices read: a whole number from 1 to 4, 1 for anything else. */
    fun sliceCountOf(count: Any?): Int {
        val n = Math.floor(SellwildJs.number(count))
        return if (n >= 1) minOf(n, MAX_SLICE_COUNT.toDouble()).toInt() else 1
    }

    /**
     * Where a reader starts in a list of [count] slices: fnv1a32 of their
     * (trimmed) id mod the count, so readers spread evenly and one reader
     * keeps their place; random without an id.
     */
    fun sliceStart(count: Int, readerId: String?, rng: () -> Double): Int {
        if (count <= 0) return 0
        val id = readerId.orEmpty().trim()
        return if (id.isNotEmpty()) {
            (SellwildFeedHash.fnv1a32(id) % count).toInt()
        } else {
            (Math.floor(rng() * count).toInt() % count + count) % count
        }
    }

    /**
     * The [n] slices a load shows: from `start + step` on, wrapping, never
     * one twice (fewer when the list is shorter).
     */
    fun stepSlices(ids: List<String>, start: Int, step: Long, n: Int): List<String> {
        val count = ids.size
        if (count == 0) return emptyList()
        val at = (((start.toLong() + maxOf(0L, step)) % count + count) % count).toInt()
        val out = ArrayList<String>()
        var k = 0
        while (k < n && k < count) {
            out.add(ids[(at + k) % count])
            k++
        }
        return out
    }

    /**
     * A feed URL's code (pf_fc): `listings-img-data-sm-<code>` gives `<code>`,
     * the main feed `_main`; any other URL its last path part, `.json` dropped.
     */
    fun feedCode(url: String): String {
        // The code group, when there, is never empty ([^/?#]+).
        FEED_CODE.find(url)?.let { m -> return m.groups[1].let { g -> if (g == null) "_main" else g.value } }
        val path = SCHEME_AND_HOST.replaceFirst(url.split('?', '#')[0], "")
        val last = path.split('/').lastOrNull { it.isNotEmpty() }.orEmpty()
        return last.replace(Regex("\\.json$", RegexOption.IGNORE_CASE), "")
            .replace(Regex("[^A-Za-z0-9._-]+"), "-")
            .take(MAX_FEED_CODE)
    }

    /** The file name at the end of a URL's path, no query or fragment (failure context, never the URL). */
    fun urlFileName(url: String): String {
        val path = url.split('?', '#')[0]
        return path.substring(path.lastIndexOf('/') + 1)
    }
}
