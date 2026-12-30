package com.sellwild.sdk

import com.sellwild.sdk.core.Fetch
import com.sellwild.sdk.core.ListingsParser
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import org.json.JSONArray
import org.json.JSONObject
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

/** The feed's own listings (or its slices'), and the local files that go between them, in order. */
internal class SellwildFeedMix(
    private val base: List<SellwildListing>,
    private val locals: List<Local> = emptyList(),
) {
    /** One local file's listings, in at every [everyN]th place. */
    class Local(val listings: List<SellwildListing>, val everyN: Int)

    /**
     * The whole feed with [kept], the listings the reader has already seen, first and as they
     * are, and the ones of ids [last] at the end.
     */
    fun after(kept: List<SellwildListing>, last: Set<String> = emptySet()): List<SellwildListing> {
        val ids = kept.mapNotNullTo(HashSet()) { SellwildFeedLoader.idOf(it) }
        val rest = base.filter { l -> SellwildFeedLoader.idOf(l) !in ids && kept.none { it === l } }
        val (late, soon) = rest.partition { SellwildFeedLoader.idOf(it) in last }
        return locals.fold(kept + soon + late) { feed, local ->
            SellwildLocalFeeds.insertEveryNth(feed, local.listings, local.everyN, kept.size, SellwildFeedLoader::idOf)
        }
    }
}

/** What a load draws before all of it is in (spec 8.3). Each call returns when the view has drawn it. */
internal interface SellwildFeedDraws {
    /** The main feed has no listing so far: the ad rows can go up alone. */
    suspend fun adsAlone()

    /** The main feed is in, its local files are not: [feed] has the listings without them. */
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
    val listings: List<SellwildListing>,
    val feedUrl: String,
    /** The click tag of the feed shown (base, a slice, or the slices fallback). */
    val tag: SellwildFeedTag,
    val localTags: SellwildLocalTags,
    /** The slice each slice listing came from, by listing id. */
    val sliceOfListing: Map<String, String>,
    /** pf_cr / pf_lr: why the load's slice of a kind was or was not shown. */
    val sliceReads: Map<SellwildLocalKind, String>,
    /** Whether a car lane is on (slice cards then take the car card's look). */
    val hasCarLanes: Boolean,
    /** The extra car files for house cards, fetched on first call; null with no lane on. */
    val moreCars: (suspend () -> List<SellwildListing>)?,
    private val mix: SellwildFeedMix = SellwildFeedMix(listings),
) {
    /**
     * This load under [kept], the listings of the main feed the reader has already seen (spec
     * 8.3): they stay first, and are the feed's own even when a slice has them too. So are the
     * [inHouseCards], which go last: a row shows one only when there is nothing else to show.
     */
    fun keeping(kept: List<SellwildListing>, inHouseCards: List<SellwildListing> = emptyList()) = SellwildFeedLoad(
        listings = mix.after(kept, inHouseCards.mapNotNullTo(HashSet()) { SellwildFeedLoader.idOf(it) }),
        feedUrl = feedUrl,
        tag = tag,
        localTags = localTags,
        sliceOfListing = sliceOfListing - (kept + inHouseCards).map { it.id }.toSet(),
        sliceReads = sliceReads,
        hasCarLanes = hasCarLanes,
        moreCars = moreCars,
        mix = mix,
    )

    fun localTagOf(listing: SellwildListing): SellwildLocalTag? = localTags.of(listing)

    fun sliceOf(listing: SellwildListing): String? = listing.id.takeIf { it.isNotEmpty() }?.let { sliceOfListing[it] }

    /** The slice or local file whose step a viewable card of [listing] moves on, or null. */
    fun stepFileOf(listing: SellwildListing): String? {
        val local = localTagOf(listing)
        return if (local != null) local.file else sliceOf(listing)
    }
}

/**
 * Loads one feed the way the web widget does (spec/FEED-PARITY.md sections
 * 2, 3, 4 and 8): the listings feed (one retry), then the pub's slices
 * (`SLICES`), the reader's state's sports listings (`LOCALIZED_LISTINGS`)
 * and local cars (`LOCAL_CAR_LANES`), mixed in. Every optional part fails
 * open to the feed as it was. Network, storage, randomness and time are
 * injected, so the whole flow runs in JVM tests.
 */
@Suppress("LongParameterList", "TooManyFunctions") // every seam injected for JVM tests; one helper per spec step
internal class SellwildFeedLoader(
    private val fetcher: SellwildFetcher,
    private val steps: SellwildSliceSteps,
    private val readerId: String?,
    private val geoState: () -> String?,
    private val rng: () -> Double = Math::random,
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val delayMs: suspend (Long) -> Unit,
    private val onPrimaryHeaders: (Map<String, String>) -> Unit = {},
) {

    /** A local file's listings and the file id its cards count for. */
    internal data class LocalFile(val list: List<SellwildListing>?, val arm: String?)

    private val noFile = LocalFile(null, null)

    /** A state's slices: a car lane's or the sports files'. */
    private class SliceSource(
        val key: String,
        val kind: SellwildLocalKind,
        val lane: String,
        val state: String,
        val manifestUrl: String?,
        /** The file of an id from the manifest (checked there), in a lane or sports files already checked. */
        val sliceUrl: (String) -> String,
    )

    private val sliceReads = HashMap<SellwildLocalKind, String>()

    /** The load's main car file, on its way, and the house cards' extra ones. */
    private class Cars(val main: Deferred<LocalFile>, val side: CarSide)

    /**
     * One feed load. [draws] gets what can go on screen before the end: the ads alone when the
     * main feed is late or empty, and its listings while the local files are still on their way.
     * With no local file to wait for the result is all there is to draw.
     */
    @Suppress("CyclomaticComplexMethod", "LongMethod") // the web's load order, step by step (spec 2-4)
    suspend fun load(
        config: SellwildConfig,
        draws: SellwildFeedDraws = SellwildFeedDraws.None,
    ): Result<SellwildFeedLoad> {
        val url = config.effectiveListingsUrl
        val primary = SellwildAPIClient.fetchPrimaryListings(fetcher, url, onPrimaryHeaders, delayMs, draws::adsAlone)
            .getOrElse { return Result.failure(it) }
        val remote = config.remoteJson
        val code = config.partnerCode
        val tags = SellwildLocalTags()

        val slicesOn = SellwildJs.flag(SellwildJs.remoteValue(remote, "SLICES"), false)
        val sliceCount = SellwildFeedSlices.sliceCountOf(SellwildJs.remoteValue(remote, "SLICE_COUNT"))
        val baseTag = SellwildFeedTag.base(primary.config["rv"] as? String)

        val localized = SellwildLocalizedListings.resolve(config)
        val localEveryN = localized?.let { SellwildLocalizedListings.everyN(it.frequency) } ?: 0
        val cars = SellwildLocalFeeds.carsIntegration(SellwildJs.remoteValue(remote, "LOCAL_CAR_LANES"), rng)
        val geo = geoState()

        return coroutineScope {
            val slices = if (slicesOn) async { withSlices(url, primary.listings, code, sliceCount) } else null
            val ipState = localized?.takeIf { localEveryN > 0 }?.let { SellwildLocalizedListings.resolveState(it, geo) }
            val sports = if (localized != null && ipState != null) async { stateSide(localized, ipState) } else null
            val carsState = cars?.let { SellwildLocalizedListings.normState(geo) }
            val carSide = if (cars != null && carsState != null) carSide(cars, carsState) else null
            // No async inside a stdlib lambda here or below: Android lint's compose detector
            // cannot read the stdlib's metadata there and fails the lint run.
            val carFiles = if (carSide != null) Cars(async { carSide.first() }, carSide) else null
            val carsEveryN = if (cars != null) everyNth(cars.frequency) else 0
            val more: (suspend () -> List<SellwildListing>)? = carFiles?.let { files ->
                suspend {
                    // The main file picks the slices; the extra ones are the next after its own.
                    files.main.await()
                    val extra = files.side.more()
                    val out = ArrayList<SellwildListing>()
                    for (f in extra) {
                        tags.tag(f.list, SellwildLocalKind.CARS, f.arm)
                        f.list?.let { out.addAll(it) }
                    }
                    out
                }
            }

            // Every fetch is on its way: draw what there is, then wait for them (spec 8.3).
            if (slices != null || sports != null || carFiles != null) {
                if (primary.listings.isEmpty()) {
                    draws.adsAlone()
                } else {
                    // A slices reader sees the feed file for now, which is the fallback.
                    val tag = if (slicesOn) SellwildFeedTag.fallback(code) else baseTag
                    draws.feed(
                        SellwildFeedLoad(
                            listings = primary.listings,
                            feedUrl = url,
                            tag = tag,
                            localTags = tags,
                            sliceOfListing = emptyMap(),
                            sliceReads = emptyMap(),
                            hasCarLanes = cars != null,
                            moreCars = more,
                        ),
                    )
                }
            }

            val sliced = if (slices != null) slices.await() else SliceResult(primary.listings, baseTag, emptyMap())
            val locals = ArrayList<SellwildFeedMix.Local>()
            if (sports != null) {
                val ip = sports.await()
                tags.tag(ip.list, SellwildLocalKind.LOCAL, ip.arm)
                ip.list?.let { locals += SellwildFeedMix.Local(SellwildLocalFeeds.shuffle(it, rng), localEveryN) }
            }
            if (carFiles != null) {
                val c = carFiles.main.await()
                tags.tag(c.list, SellwildLocalKind.CARS, c.arm)
                c.list?.let { locals += SellwildFeedMix.Local(it, carsEveryN) }
            }
            val mix = SellwildFeedMix(sliced.listings, locals)
            Result.success(
                SellwildFeedLoad(
                    listings = mix.after(emptyList()),
                    feedUrl = url,
                    tag = sliced.tag,
                    localTags = tags,
                    sliceOfListing = sliced.sliceOf,
                    sliceReads = synchronized(sliceReads) { HashMap(sliceReads) },
                    hasCarLanes = cars != null,
                    moreCars = more,
                    mix = mix,
                ),
            )
        }
    }

    // ── Feed slices (section 2) ──────────────────────────────────────────────

    internal data class SliceResult(
        val listings: List<SellwildListing>,
        val tag: SellwildFeedTag,
        val sliceOf: Map<String, String>,
    )

    /**
     * The reader's next [count] slices of the pub's manifest, joined in pick
     * order with repeated ids dropped, or [control] tagged fallback when the
     * manifest or first slice cannot be shown. Never throws.
     */
    @Suppress("CyclomaticComplexMethod", "LongMethod", "ReturnCount") // spec 2: one fallback per miss, as the web reads
    internal suspend fun withSlices(
        feedUrl: String,
        control: List<SellwildListing>,
        pubCode: String,
        count: Int,
    ): SliceResult {
        fun fallback(url: String, reason: String, ms: Long?, error: Throwable? = null): SliceResult {
            logFeedWarning(
                SellwildFailureCode.FEED_SLICE_MISSING,
                SellwildFailureComponent.FEED,
                "slice not used ($reason); reader shown the feed file, tagged fallback",
                mapOf("reason" to reason, "file" to SellwildFeedSlices.urlFileName(url), "ms" to ms),
                error = error,
            )
            return SliceResult(control, SellwildFeedTag.fallback(pubCode), emptyMap())
        }
        return try {
            if (!SellwildFeedSlices.isPubCode(pubCode)) return fallback(feedUrl, "no-code", null)
            val mUrl = SellwildFeedSlices.manifestUrl(feedUrl, pubCode)
            var start = nowMs()
            val manifest = when (val m = fetcher.fetch(mUrl, SellwildFeedSlices.FETCH_MS, false)) {
                is SellwildFetch.Body -> SellwildJs.parse(m.text).takeIf { it is JSONObject || it is JSONArray }
                    ?: return fallback(mUrl, "manifest", nowMs() - start)
                is SellwildFetch.Timeout -> return fallback(mUrl, "timeout", nowMs() - start)
                else -> return fallback(mUrl, "manifest", nowMs() - start)
            }
            val ids = steps.pickSlices(
                SellwildFeedSlices.stepKey(pubCode),
                SellwildFeedSlices.manifestSliceIds(manifest),
                readerId,
                count,
                rng
            )
            if (ids.isEmpty()) return fallback(mUrl, "no-slices", null)

            coroutineScope {
                // The extras start with the first; one that misses is left out, unreported.
                val extras = ArrayList<Deferred<SliceFile?>>()
                for (extra in ids.drop(1)) extras.add(async { extraSlice(feedUrl, extra) })
                val id = ids[0]
                val sUrl = SellwildFeedSlices.sliceUrl(feedUrl, id)
                start = nowMs()
                val first = when (val f = fetcher.fetch(sUrl, SellwildFeedSlices.FETCH_MS, false)) {
                    is SellwildFetch.Body -> {
                        val parsed = SellwildJs.parse(f.text)
                        if (parsed !is JSONObject && parsed !is JSONArray) {
                            // Not JSON: the web's fetchJson throws, so this is a fetch miss.
                            extras.forEach { it.cancel() }
                            return@coroutineScope fallback(sUrl, "fetch", nowMs() - start)
                        }
                        feedListings(parsed)
                    }
                    is SellwildFetch.Timeout -> {
                        extras.forEach { it.cancel() }
                        return@coroutineScope fallback(sUrl, "timeout", nowMs() - start)
                    }
                    else -> {
                        extras.forEach { it.cancel() }
                        return@coroutineScope fallback(sUrl, "fetch", nowMs() - start)
                    }
                }
                if (first == null) {
                    extras.forEach { it.cancel() }
                    return@coroutineScope fallback(sUrl, "empty", null)
                }
                val more = extras.map { it.await() }
                val rs = ArrayList<SellwildListing>()
                val seen = HashSet<String>()
                val sliceOf = HashMap<String, String>()
                fun add(list: List<SellwildListing>?, slice: String) {
                    for (listing in list.orEmpty()) {
                        val key = idOf(listing)
                        if (key != null) {
                            if (!seen.add(key)) continue
                            sliceOf[key] = slice
                        }
                        rs.add(listing)
                    }
                }
                add(first.listings, id)
                more.forEachIndexed { k, list -> add(list?.listings, ids[k + 1]) }
                // An object: only an object's `slices` gives ids (manifestSliceIds).
                val manifestRv = (manifest as JSONObject).opt("rv") as? String
                val rv = manifestRv ?: first.rv.orEmpty()
                SliceResult(rs, SellwildFeedTag(SellwildFeedSlices.EXPERIMENT, id, rv, pubCode), sliceOf)
            }
        } catch (c: CancellationException) {
            throw c
        } catch (t: Throwable) {
            fallback(feedUrl, "fetch", null, t)
        }
    }

    /** An extra slice's file, or null when it misses (left out, unreported). */
    private suspend fun extraSlice(feedUrl: String, id: String): SliceFile? {
        val sliceUrl = SellwildFeedSlices.sliceUrl(feedUrl, id)
        return when (val f = fetcher.fetch(sliceUrl, SellwildFeedSlices.FETCH_MS, false)) {
            is SellwildFetch.Body -> feedListings(SellwildJs.parse(f.text))
            else -> null
        }
    }

    /** A slice file's listings and rv, or null when it has none. */
    private class SliceFile(val listings: List<SellwildListing>, val rv: String?)

    /** A slice file is a feed file: its listings are `result.rs`. */
    @Suppress("ReturnCount") // guard clauses: no result, no rs, no listings
    private fun feedListings(json: Any?): SliceFile? {
        val result = (json as? JSONObject)?.optJSONObject("result") ?: return null
        val rs = result.optJSONArray("rs") ?: return null
        val listings = ListingsParser.listings(rs)
        if (listings.isEmpty()) return null
        return SliceFile(listings, result.optJSONObject("config")?.opt("rv") as? String)
    }

    // ── State slices: sports (section 4) and cars (section 3) ────────────────

    private fun note(kind: SellwildLocalKind, why: String) {
        synchronized(sliceReads) { sliceReads[kind] = why }
    }

    /** A manifest's or slice file's JSON, or why it is not used; a file of ours that answered wrong is reported. */
    private suspend fun readSliceJson(url: String, stage: Char, src: SliceSource): SellwildLocalFeeds.SliceRead {
        val r = SellwildLocalFeeds.sliceReadOf(fetcher.fetch(url, SellwildLocalFeeds.FETCH_MS, false), stage)
        if (r is SellwildLocalFeeds.SliceRead.Miss && r.broken != null) {
            val what = if (stage == 'm') "manifest" else "file"
            logFeedWarning(
                if (r.broken == "http") {
                    SellwildFailureCode.LOCALIZED_SLICE_HTTP
                } else {
                    SellwildFailureCode.LOCALIZED_SLICE_PARSE
                },
                SellwildFailureComponent.LOCALIZED,
                "${src.lane} slice $what broken; numbered file shown",
                mapOf("kind" to src.kind.name.lowercase(), "stage" to what),
                r.status,
            )
        }
        return r
    }

    /**
     * The state's manifest ids, or none and why (`mnone` for no slice or no manifest URL).
     * Picked ids are never empty (a manifest lists at least one), and their why is "".
     */
    private suspend fun slicePicks(src: SliceSource, n: Int): Pair<List<String>, String> {
        val url = src.manifestUrl ?: return emptyList<String>() to "mnone"
        return when (val r = readSliceJson(url, 'm', src)) {
            is SellwildLocalFeeds.SliceRead.Miss -> emptyList<String>() to r.why
            is SellwildLocalFeeds.SliceRead.Ok -> {
                val ids = SellwildLocalFeeds.manifestSlices(r.value, src.lane, src.state)
                if (ids == null) {
                    emptyList<String>() to "mnone"
                } else {
                    steps.pickSlices(src.key, ids, readerId, n, rng) to ""
                }
            }
        }
    }

    /**
     * The load's own slice, the first of [picks]: its file, or with none picked, why
     * (pf_cr / pf_lr) and [fallback].
     */
    private suspend fun mainSlice(
        src: SliceSource,
        picks: Pair<List<String>, String>,
        fallback: suspend () -> LocalFile
    ): LocalFile {
        val id = picks.first.firstOrNull()
        if (id == null) {
            note(src.kind, picks.second)
            return fallback()
        }
        return sliceFileOr(src, id, true, fallback)
    }

    /**
     * Slice [id]'s file, counted as the id; else [fallback]. The load's own
     * slice ([main]) notes why it was or was not shown (pf_cr / pf_lr).
     */
    private suspend fun sliceFileOr(
        src: SliceSource,
        id: String,
        main: Boolean,
        fallback: suspend () -> LocalFile
    ): LocalFile {
        val r = readSliceJson(src.sliceUrl(id), 's', src)
        val list = (r as? SellwildLocalFeeds.SliceRead.Ok)?.let { sliceListings(it.value) }
        if (main) {
            val why = when {
                list != null -> "ok"
                r is SellwildLocalFeeds.SliceRead.Miss -> r.why
                else -> "sempty"
            }
            note(src.kind, why)
        }
        return if (list != null) LocalFile(list, id) else fallback()
    }

    private fun sliceListings(json: Any?): List<SellwildListing>? {
        val rs = (json as? JSONObject)?.optJSONObject("result")?.optJSONArray("rs") ?: return null
        return ListingsParser.listings(rs).ifEmpty { null }
    }

    /** A localized or car file's listings, or null when it did not load. */
    /**
     * A numbered or state file's listings, or null. A 403 / 404 (a state with
     * no file) or a slow answer is a normal skip; no answer, another HTTP
     * error, a body that is not JSON or JSON with no listings list is
     * reported, as the web's readLocalizedListings (spec 9). No answer, a 5xx
     * or a body that is not JSON is tried once more first, as the web's
     * fetchFeed (spec 8.1).
     */
    private suspend fun listingsAt(url: String): List<SellwildListing>? {
        val file = mapOf("file" to SellwildFeedSlices.urlFileName(url))
        var first = fetcher.fetch(url, LOCAL_FILE_MS, false)
        if (SellwildAPIClient.isRetryable(first)) {
            delayMs(SellwildAPIClient.RETRY_DELAY_MS)
            first = fetcher.fetch(url, LOCAL_FILE_MS, true)
        }
        return when (val f = first) {
            is SellwildFetch.Body -> {
                val root = try {
                    JSONObject(f.text)
                } catch (e: org.json.JSONException) {
                    localWarning(
                        SellwildFailureCode.LOCALIZED_FETCH_PARSE,
                        "local listings file is not JSON; feed shown without it",
                        file,
                        error = e
                    )
                    return null
                }
                if ((root.optJSONObject("result") ?: root).optJSONArray("rs") == null) {
                    localWarning(
                        SellwildFailureCode.LOCALIZED_PARSE_INVALID,
                        "localized JSON has no result.rs list",
                        file
                    )
                }
                ListingsParser.parse(root).listings
            }
            is SellwildFetch.Http -> {
                if (!Fetch.isMissingStateCache(f.status)) {
                    localWarning(
                        SellwildFailureCode.LOCALIZED_FETCH_HTTP,
                        "local listings file answered with an HTTP error; feed shown without it",
                        file,
                        f.status,
                    )
                }
                null
            }
            is SellwildFetch.Network -> {
                localWarning(
                    SellwildFailureCode.LOCALIZED_FETCH_NETWORK,
                    "local listings file did not answer; feed shown without it",
                    file,
                    error = f.error
                )
                null
            }
            SellwildFetch.Timeout -> null
        }
    }

    private fun localWarning(
        code: String,
        message: String,
        file: Map<String, Any?>,
        status: Int? = null,
        error: Throwable? = null,
    ) =
        logFeedWarning(code, SellwildFailureComponent.LOCALIZED, message, file, status, error)

    /** Reading a localized file threw something other than a miss: it is left out, and reported. */
    private fun localThrew(t: Throwable, what: String) =
        localWarning(
            SellwildFailureCode.LOCALIZED_FETCH_EXCEPTION,
            "$what threw; the feed shows without it",
            emptyMap(),
            error = t
        )

    private suspend fun sliceThrew(src: SliceSource, t: Throwable, fallback: suspend () -> LocalFile): LocalFile {
        if (t is CancellationException) throw t
        logFeedWarning(
            SellwildFailureCode.LOCALIZED_SLICE_EXCEPTION,
            SellwildFailureComponent.LOCALIZED,
            "${src.lane} slice threw; numbered or state file shown",
            mapOf("kind" to src.kind.name.lowercase()),
            error = t,
        )
        note(src.kind, "x")
        return try {
            fallback()
        } catch (c: CancellationException) {
            throw c
        } catch (e: Throwable) {
            localThrew(e, "${src.lane} fallback file")
            noFile
        }
    }

    /**
     * The reader's state's localized listings: for the sports files, the
     * slice at the reader's place, else the numbered file at their place
     * (1..100), else the state file; for any other integration the state
     * file. Never throws.
     */
    internal suspend fun stateSide(localized: SellwildLocalizedListings.Integration, state: String): LocalFile {
        val slice = SellwildLocalFeeds.rotationSlice(localized.slices, readerId, nowMs(), rng)
        val file: suspend () -> LocalFile = {
            LocalFile(
                listingsAt(
                    SellwildLocalizedListings.buildCacheUrl(localized.baseUrl, localized.urlTemplate, state, slice)
                ),
                SellwildLocalFeeds.localFileId(state, slice),
            )
        }
        return try {
            if (!SellwildLocalFeeds.hasSportsSlices(localized)) return file()
            val src = SliceSource(
                SellwildLocalFeeds.stepKey(SellwildLocalFeeds.SPORTS_LANE, state),
                SellwildLocalKind.LOCAL,
                SellwildLocalFeeds.SPORTS_LANE,
                state,
                SellwildLocalFeeds.sportsManifestUrl(localized, state),
            ) { SellwildLocalFeeds.sportsSlicePath(localized, it) }
            val numbered: suspend () -> LocalFile = {
                val n = steps.pickNumberedFile(
                    src.key,
                    SellwildLocalFeeds.SPORTS_FILES,
                    readerId,
                    { k -> SellwildLocalFeeds.localFileId(state, k) },
                    rng
                )
                val list =
                    listingsAt(
                        SellwildLocalizedListings.buildCacheUrl(localized.baseUrl, localized.urlTemplate, state, n)
                    )
                if (!list.isNullOrEmpty()) LocalFile(list, SellwildLocalFeeds.localFileId(state, n)) else file()
            }
            try {
                mainSlice(src, slicePicks(src, 1), numbered)
            } catch (t: Throwable) {
                sliceThrew(src, t, file)
            }
        } catch (c: CancellationException) {
            throw c
        } catch (t: Throwable) {
            localThrew(t, "the state's localized file")
            noFile
        }
    }

    /** A load's cars in a state: the main file, and the house cards' extra files. */
    internal class CarSide(val first: suspend () -> LocalFile, val more: suspend () -> List<LocalFile>)

    /**
     * The cars of a lane and state: the slice at the reader's place (and for
     * house cards the next 2), else this hour's numbered file (and the 2 after
     * it). Never throws.
     */
    internal fun carSide(cars: SellwildLocalCars, state: String): CarSide {
        val slice = SellwildLocalFeeds.rotationSlice(cars.slices, readerId, nowMs(), rng)
        val src = SliceSource(
            SellwildLocalFeeds.stepKey(cars.lane, state),
            SellwildLocalKind.CARS,
            cars.lane,
            state,
            SellwildLocalFeeds.carManifestUrl(cars.lane, state),
        ) { SellwildLocalFeeds.carSlicePath(cars.lane, it) }
        fun numbered(n: Int?): suspend () -> LocalFile = {
            if (n == null) {
                noFile
            } else {
                LocalFile(
                    listingsAt(SellwildLocalFeeds.carsFileUrl(cars, state, n)),
                    SellwildLocalFeeds.localCarsFileId(cars.lane, state, n)
                )
            }
        }
        var picks: List<String>? = null
        val pickLock = Any()
        suspend fun picked(): Pair<List<String>, String> {
            val r = slicePicks(src, 1 + SellwildLocalFeeds.EXTRA_CAR_SLICES)
            synchronized(pickLock) { picks = r.first }
            return r
        }
        val first: suspend () -> LocalFile = {
            try {
                mainSlice(src, picked(), numbered(slice))
            } catch (t: Throwable) {
                sliceThrew(src, t, numbered(slice))
            }
        }
        val more: suspend () -> List<LocalFile> = {
            try {
                val ids = synchronized(pickLock) { picks } ?: picked().first
                val next = SellwildLocalFeeds.nextSlices(slice, cars.slices, SellwildLocalFeeds.EXTRA_CAR_SLICES)
                coroutineScope {
                    val files = ArrayList<Deferred<LocalFile>>()
                    if (ids.isNotEmpty()) {
                        for ((i, id) in ids.drop(1).withIndex()) {
                            files.add(async { sliceFileOr(src, id, false, numbered(next.getOrNull(i))) })
                        }
                    } else {
                        for (n in next) files.add(async { numbered(n)() })
                    }
                    files.awaitAll()
                }
            } catch (c: CancellationException) {
                throw c
            } catch (t: Throwable) {
                localThrew(t, "the house cards' extra car files")
                emptyList()
            }
        }
        return CarSide(first, more)
    }

    companion object {
        /** How long a localized or numbered car file may take. */
        const val LOCAL_FILE_MS = 3_000L

        /** A listing's id for de-duping, or null for one with none. */
        fun idOf(listing: SellwildListing): String? = listing.id.takeIf { it.isNotEmpty() }

        /** Slots between local listings for a percent: 25 is every 4th, 0 off, 100 or more every slot. */
        fun everyNth(percent: Double): Int = when {
            !(percent > 0) -> 0
            percent >= ALL_PERCENT -> 1
            else -> maxOf(1, Math.round(ALL_PERCENT / percent).toInt())
        }

        private const val ALL_PERCENT = 100.0
    }
}
