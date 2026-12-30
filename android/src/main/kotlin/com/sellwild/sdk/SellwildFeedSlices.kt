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

        /** A slices reader who is shown the feed file: under the pub's code when it is one. */
        fun fallback(pubCode: String): SellwildFeedTag = SellwildFeedTag(
            SellwildFeedSlices.EXPERIMENT,
            FALLBACK,
            swc = if (SellwildFeedSlices.isPubCode(pubCode)) pubCode else "",
        )
    }
}

/**
 * The slice library (remote config `SLICES`): pure parts. Mirrors the web
 * widget's `src/utils/slices.ts` and the pick of `src/core/utils/stateSlices.ts`
 * (spec/FEED-PARITY.md section 2). The fetching lives in [SellwildFeedLoader].
 */
@Suppress("TooManyFunctions") // one small pure helper per spec 2 rule, each matched by a vector
internal object SellwildFeedSlices {

    const val EXPERIMENT = "slices"

    /** How long the manifest, and then each slice file, may take. */
    const val FETCH_MS = 1500L

    /** SLICE_COUNT past this reads this many: each slice is a request. */
    const val MAX_SLICE_COUNT = 4

    private val SLICE_ID = Regex("^s-[a-z0-9]{1,12}$")
    private val PUB_CODE = Regex("^[A-Za-z0-9_-]{1,40}$")
    private val FEED_CODE = Regex("listings-img-data-sm(?:-(?:avif|rss))?(?:-([^/?#]+))?(?:[?#]|$)")
    private val SCHEME_AND_HOST = Regex("^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?//[^/]*")
    private const val MAX_FEED_CODE = 64

    fun isPubCode(code: String): Boolean = PUB_CODE.matches(code)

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
