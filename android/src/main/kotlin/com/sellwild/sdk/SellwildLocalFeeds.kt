package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject

/** Which local file a listing came from: the reader's state's cars, or a sports (localized) file. */
internal enum class SellwildLocalKind(val prefix: String) { CARS("pf_c"), LOCAL("pf_l") }

/** A local listing's file: its kind and file id (a slice id, or a numbered file's id). */
internal data class SellwildLocalTag(val kind: SellwildLocalKind, val file: String)

/** The local cars of one feed load: its one lane, the lanes' total percent, the numbered files per state. */
internal data class SellwildLocalCars(
    val lane: String,
    val baseUrl: String,
    val urlTemplate: String,
    val frequency: Double,
    val slices: Int,
)

/** One lane of LOCAL_CAR_LANES: a good id and a percent above 0. */
internal data class SellwildCarLane(val lane: String, val percent: Double)

/**
 * Local cars (`LOCAL_CAR_LANES`), sports slices and the state-slice reads:
 * pure parts. Mirrors the web widget's `src/core/utils/localizedListings.ts`,
 * `src/core/utils/stateSlices.ts` and `src/core/utils/localizedMix.ts`
 * (spec/FEED-PARITY.md sections 3 and 4).
 */
// One small pure helper per spec 3/4 rule, each matched by a vector; the percents and
// HTTP statuses are the spec's.
@Suppress("TooManyFunctions", "MagicNumber")
internal object SellwildLocalFeeds {

    /** The manifest version this SDK reads. */
    const val MANIFEST_VERSION = 1

    /** How long a state manifest, and then its slice file, may take. */
    const val FETCH_MS = 1000L

    /** The one wait for all local files, from when the cards came. */
    const val LOCAL_WAIT_MS = 2000L

    /** A slice of more cars than this is read from its light file ([carSliceLightUrl]). */
    private const val WHOLE_FILE_CARS = 3

    /** The bucket's own address, as the light files name their photos. */
    private const val PHOTO_BUCKET = "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/"

    const val CARS_BASE_URL = "https://cache.sellwild.com/"

    /** Numbered car files per lane and state. */
    const val CARS_SLICES = 80

    /** A lane's percent set to true: every 10th slot. */
    const val CARS_DEFAULT_PERCENT = 10.0

    /** The extra car slices a load picks for house ads. */
    const val EXTRA_CAR_SLICES = 2

    /** How long a house card waits for the extra car files. */
    const val EXTRA_CARS_WAIT_MS = 1500L

    /** Numbered sports files per state. */
    const val SPORTS_FILES = 100
    const val SPORTS_LANE = "sports"

    /** The sports state files' template: an integration with it reads the sports slices. */
    const val SPORTS_TEMPLATE = "sports-img-data-sm-{state}.json"

    /** At most this many local files of a kind beyond the first are counted (pf_cx / pf_lx). */
    const val MAX_EXTRA_LOCAL_FILES = 4

    private const val HOUR_MS = 3_600_000L

    private val CAR_LANE = Regex("^[a-z0-9][a-z0-9-]{0,24}$")
    private val SLICE_ID = Regex("^[a-z0-9][a-z0-9-]{0,63}$")
    private val FILE_ID = Regex("^[a-z0-9][a-z0-9-]{0,63}$")
    private val STATE = Regex("^[a-zA-Z]{2}$")

    // ── Car lanes ────────────────────────────────────────────────────────────

    /** A lane's percent: a number or numeric text above 0 (at most 100), or true for 10. Else 0. */
    fun carsPercent(value: Any?): Double {
        val percent = if (value == true || value == "true") CARS_DEFAULT_PERCENT else SellwildJs.numeric(value)
        return if (percent != null && percent > 0) minOf(100.0, percent) else 0.0
    }

    /**
     * The lanes of LOCAL_CAR_LANES that are on, in order: a list of
     * `{lane, percent}` or its JSON text. A bad lane id or a percent of 0 is
     * dropped; a lane listed twice is one lane with the sum (at most 100).
     */
    @Suppress("LoopWithTooManyJumpStatements") // skip rows that are not lanes, as the web's loop does
    fun carLanes(value: Any?): List<SellwildCarLane> {
        val list = (if (value is String) SellwildJs.parse(value) else value) as? JSONArray ?: return emptyList()
        val lanes = ArrayList<SellwildCarLane>()
        for (i in 0 until list.length()) {
            val row = list.opt(i) as? JSONObject ?: continue
            val lane = row.opt("lane")
            val percent = carsPercent(if (row.isNull("percent")) null else row.opt("percent"))
            if (lane !is String || !CAR_LANE.matches(lane) || percent <= 0) continue
            val at = lanes.indexOfFirst { it.lane == lane }
            if (at >= 0) {
                lanes[at] = lanes[at].copy(percent = minOf(100.0, lanes[at].percent + percent))
            } else {
                lanes.add(SellwildCarLane(lane, percent))
            }
        }
        return lanes
    }

    /**
     * This load's local cars, or null with no lane on: one lane, picked by
     * its share of the lanes' total ([rng] is not called with one lane), at
     * the total percent (at most 100).
     */
    fun carsIntegration(setting: Any?, rng: () -> Double): SellwildLocalCars? {
        val lanes = carLanes(setting)
        if (lanes.isEmpty()) return null
        val total = lanes.sumOf { it.percent }
        var lane = lanes.last().lane
        if (lanes.size > 1) {
            var draw = rng() * total
            for (l in lanes) {
                if (draw < l.percent) {
                    lane = l.lane
                    break
                }
                draw -= l.percent
            }
        }
        return SellwildLocalCars(
            lane = lane,
            baseUrl = CARS_BASE_URL,
            urlTemplate = "vehicles/$lane/vehicles-img-data-sm-{state}.json",
            frequency = minOf(100.0, total),
            slices = CARS_SLICES,
        )
    }

    fun carManifestUrl(lane: String, state: String): String? =
        if (CAR_LANE.matches(lane) && STATE.matches(state)) {
            "${CARS_BASE_URL}vehicles/$lane/states/${state.lowercase()}.json"
        } else {
            null
        }

    fun carSliceUrl(lane: String, id: String): String? =
        if (CAR_LANE.matches(lane) && SLICE_ID.matches(id)) carSlicePath(lane, id) else null

    /** [carSliceUrl] for a lane that has a manifest URL and an id from [manifestSlices]: both already checked. */
    fun carSlicePath(lane: String, id: String): String = "${CARS_BASE_URL}vehicles/$lane/s/$id.json"

    /** The same slice with photo addresses in place of the photos: about 1 KB against 114 KB. */
    fun carSliceLightUrl(lane: String, id: String): String? =
        if (CAR_LANE.matches(lane) && SLICE_ID.matches(id)) carSliceLightPath(lane, id) else null

    /** [carSliceLightUrl] for a lane and an id already checked, as [carSlicePath]. */
    fun carSliceLightPath(lane: String, id: String): String = "${CARS_BASE_URL}vehicles/$lane/s/$id-webp.json"

    /** Whether a manifest's slices hold more cars than a phone should download with their photos. */
    fun bigSlices(manifest: Any?): Boolean {
        val n = (manifest as? JSONObject)?.opt("perSlice") as? Number ?: return false
        return n.toDouble() > WHOLE_FILE_CARS
    }

    /** A light file's photo address, read through the CDN and not from the bucket itself. */
    fun photoOnCdn(url: String): String =
        if (url.startsWith(PHOTO_BUCKET)) CARS_BASE_URL + url.substring(PHOTO_BUCKET.length) else url

    /** [listings] with their photos' addresses through [photoOnCdn]. */
    fun photosOnCdn(listings: List<SellwildListing>): List<SellwildListing> = listings.map { l ->
        l.copy(photos = l.photos.map { it.copy(url = photoOnCdn(it.url), thumbUrl = photoOnCdn(it.thumbUrl)) })
    }

    /** The step store key of a lane's (or the sports') slices in a state. */
    fun stepKey(lane: String, state: String): String = "$lane:${state.lowercase()}"

    // ── Sports ───────────────────────────────────────────────────────────────

    fun hasSportsSlices(integration: SellwildLocalizedListings.Integration): Boolean =
        integration.urlTemplate == SPORTS_TEMPLATE

    private fun under(baseUrl: String, key: String): String =
        (if (baseUrl.endsWith("/")) baseUrl else "$baseUrl/") + key

    fun sportsManifestUrl(integration: SellwildLocalizedListings.Integration, state: String): String? =
        if (hasSportsSlices(integration) && STATE.matches(state)) {
            under(
                integration.baseUrl,
                "sports-slices/states/${state.lowercase()}.json"
            )
        } else {
            null
        }

    fun sportsSliceUrl(integration: SellwildLocalizedListings.Integration, id: String): String? =
        if (hasSportsSlices(integration) && SLICE_ID.matches(id)) sportsSlicePath(integration, id) else null

    /** [sportsSliceUrl] for sports files and an id from [manifestSlices]: both already checked. */
    fun sportsSlicePath(integration: SellwildLocalizedListings.Integration, id: String): String =
        under(integration.baseUrl, "sports-slices/s/$id.json")

    // ── State manifests ──────────────────────────────────────────────────────

    /**
     * The distinct slice ids of a state manifest, in order, or null for one
     * this SDK cannot read: not an object, another version, lane or state,
     * or no slice id.
     */
    @Suppress("ReturnCount") // one guard per manifest field, as spec 3 lists them
    fun manifestSlices(json: Any?, lane: String, state: String): List<String>? {
        val m = json as? JSONObject ?: return null
        val v = m.opt("v")
        if (v !is Number || v.toDouble() != MANIFEST_VERSION.toDouble()) return null
        if (m.opt("lane") != lane) return null
        val st = m.opt("state") as? String ?: return null
        if (st.lowercase() != state.lowercase()) return null
        val list = m.opt("slices") as? JSONArray ?: return null
        val ids = ArrayList<String>()
        for (i in 0 until list.length()) {
            val id = list.opt(i)
            if (id is String && SLICE_ID.matches(id) && id !in ids) ids.add(id)
        }
        return ids.ifEmpty { null }
    }

    /**
     * The numbered file (1..[slices]) a reader reads this hour, or null for
     * the un-numbered file (slices unset or 1). With an id: fnv1a32 of
     * `slices:<id>` plus the hour; without: random.
     */
    fun rotationSlice(slices: Int?, readerId: String?, nowMs: Long, rng: () -> Double): Int? {
        if (slices == null || slices <= 1) return null
        val id = readerId.orEmpty().trim()
        val start = if (id.isNotEmpty()) SellwildFeedHash.fnv1a32("slices:$id") else Math.floor(rng() * slices).toLong()
        return (((start + Math.floorDiv(nowMs, HOUR_MS)) % slices).toInt()) + 1
    }

    /** The [count] numbered files after [slice] (1..[slices]), wrapping, never [slice] itself. */
    fun nextSlices(slice: Int?, slices: Int, count: Int): List<Int> {
        if (slice == null || slices <= 1 || slice !in 1..slices) return emptyList()
        val out = ArrayList<Int>()
        var k = 1
        while (k <= count && k < slices) {
            out.add(((slice - 1 + k) % slices) + 1)
            k++
        }
        return out
    }

    /** A state file's id: `tx`, or `tx-7` for its numbered file. Null for one that is not a file id. */
    fun localFileId(state: String, slice: Int? = null): String? {
        val id = (if (slice != null && slice != 0) "$state-$slice" else state).lowercase()
        return id.takeIf { FILE_ID.matches(it) }
    }

    /** A car file's id: the lane, then the state file's id (`examplecars-tx-7`). */
    fun localCarsFileId(lane: String, state: String, slice: Int? = null): String? {
        val id = localFileId(state, slice) ?: return null
        return if (CAR_LANE.matches(lane)) "$lane-$id".takeIf { FILE_ID.matches(it) } else null
    }

    /** The cars' numbered (or un-numbered) file URL. */
    fun carsFileUrl(cars: SellwildLocalCars, state: String, slice: Int?): String =
        SellwildLocalizedListings.buildCacheUrl(cars.baseUrl, cars.urlTemplate, state, slice)

    // ── Slice reads (pf_cr / pf_lr) ──────────────────────────────────────────

    /** A manifest's or slice file's reply: its JSON, or why it is not used. */
    sealed class SliceRead {
        data class Ok(val value: Any?) : SliceRead()

        /** [why] one of the SLICE_READS codes; [broken] `http` or `parse` for a file of ours that answered wrong. */
        data class Miss(val why: String, val broken: String? = null, val status: Int? = null) : SliceRead()
    }

    /** A fetch result as a [SliceRead] for [stage] `m` (manifest) or `s` (slice file). */
    fun sliceReadOf(fetched: SellwildFetch, stage: Char): SliceRead = when (fetched) {
        is SellwildFetch.Timeout -> SliceRead.Miss("${stage}to")
        is SellwildFetch.Network -> SliceRead.Miss("${stage}net")
        is SellwildFetch.Http -> when {
            fetched.status == 403 || fetched.status == 404 -> SliceRead.Miss("${stage}404")
            fetched.status >= 500 -> SliceRead.Miss("${stage}5xx", "http", fetched.status)
            else -> SliceRead.Miss("${stage}4xx", "http", fetched.status)
        }
        is SellwildFetch.Body -> {
            val value = SellwildJs.parse(fetched.text)
            if (value is JSONObject || value is JSONArray) {
                SliceRead.Ok(
                    value
                )
            } else {
                SliceRead.Miss("${stage}bad", "parse")
            }
        }
    }

    // ── Mixing ───────────────────────────────────────────────────────────────

    /**
     * Put each of [secondary] (in its order, each once, none already in
     * [primary]) at every [everyN]th place, keeping every listing of
     * [primary] in order: the list grows.
     */
    fun <L> insertEveryNth(primary: List<L>, secondary: List<L>, everyN: Int, idOf: (L) -> String?): List<L> {
        if (everyN <= 0 || secondary.isEmpty() || primary.isEmpty()) return primary
        val ids = primary.mapNotNullTo(HashSet()) { idOf(it) }
        val pool = secondary.filter { l ->
            val id = idOf(l)
            id != null && ids.add(id)
        }
        val out = ArrayList<L>(primary.size + pool.size)
        var p = 0
        var s = 0
        while (p < primary.size) {
            if ((out.size + 1) % everyN == 0 && s < pool.size) out.add(pool[s++]) else out.add(primary[p++])
        }
        return out
    }

    /** Fisher-Yates with an injectable RNG: the reader's state's listings go in shuffled. */
    fun <T> shuffle(list: List<T>, rng: () -> Double): List<T> {
        val a = list.toMutableList()
        for (i in a.size - 1 downTo 1) {
            val j = Math.floor(rng() * (i + 1)).toInt().coerceIn(0, i)
            val t = a[i]
            a[i] = a[j]
            a[j] = t
        }
        return a
    }

    /** [insertEveryNth] with [secondary] shuffled first. */
    fun <L> insertShuffled(
        primary: List<L>,
        secondary: List<L>,
        everyN: Int,
        rng: () -> Double,
        idOf: (L) -> String?,
    ): List<L> =
        insertEveryNth(primary, shuffle(secondary, rng), everyN, idOf)

    // ── House cards from the extra car files ─────────────────────────────────

    /** A title for comparing cars: lower case, letters and digits only. */
    fun titleKey(title: String?): String = title.orEmpty().lowercase().replace(Regex("[^a-z0-9]"), "")

    /** A car's kind: the first two words of its title after a leading year, lower case. */
    fun carKind(title: String?): String {
        val words = title.orEmpty().lowercase().replace(Regex("[^a-z0-9\\s-]"), " ")
            .split(Regex("\\s+")).filter { it.isNotEmpty() }
        val start = if (words.isNotEmpty() && Regex("^(19|20)\\d{2}$").matches(words[0])) 1 else 0
        return words.drop(start).take(2).joinToString(" ")
    }

    /** What a house slot sees of the feed: the listings on it and the cards beside the slot. */
    data class PageCars(
        val ids: Set<String>,
        val titles: Set<String>,
        val kinds: Set<String>,
        val neighborKinds: Set<String>,
    )

    /**
     * The extra car for a house card, or null for the feed's own pick: never
     * a car whose id or title is on the feed; of the rest, in file order, the
     * first whose kind no card shows, else the first whose kind differs from
     * the cards beside the slot. Only cars with a photo.
     */
    fun pickExtraCar(cars: List<SellwildListing>, page: PageCars): SellwildListing? {
        var besideOk: SellwildListing? = null
        for (car in cars) {
            val noPhoto = car.photos.firstOrNull()?.url.isNullOrEmpty()
            if (noPhoto || car.id in page.ids || titleKey(car.title) in page.titles) continue
            val kind = carKind(car.title)
            if (kind !in page.kinds) return car
            if (besideOk == null && kind !in page.neighborKinds) besideOk = car
        }
        return besideOk
    }
}
