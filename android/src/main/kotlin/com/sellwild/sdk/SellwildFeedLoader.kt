package com.sellwild.sdk

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import org.json.JSONArray
import org.json.JSONObject
import java.util.IdentityHashMap

/** Which local file each mixed-in listing came from, by object identity (a feed listing with the same id is not local). */
internal class SellwildLocalTags {
    private val tags = IdentityHashMap<SellwildListing, SellwildLocalTag>()

    @Synchronized fun tag(listings: List<SellwildListing>?, kind: SellwildLocalKind, file: String?) {
        if (listings == null || file == null) return
        for (l in listings) tags[l] = SellwildLocalTag(kind, file)
    }

    @Synchronized fun of(listing: SellwildListing): SellwildLocalTag? = tags[listing]
}

/** One feed load's result: the listings in order, and what the view needs to count and tag them. */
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
) {
    fun localTagOf(listing: SellwildListing): SellwildLocalTag? = localTags.of(listing)

    fun sliceOf(listing: SellwildListing): String? = listing.id.takeIf { it.isNotEmpty() }?.let { sliceOfListing[it] }

    /** The slice or local file whose step a viewable card of [listing] moves on, or null. */
    fun stepFileOf(listing: SellwildListing): String? = localTagOf(listing)?.file ?: sliceOf(listing)
}

/**
 * Loads one feed the way the web widget does (spec/FEED-PARITY.md sections
 * 2, 3, 4 and 8): the listings feed (one retry), then the pub's slices
 * (`SLICES`), the reader's state's sports listings (`LOCALIZED_LISTINGS`)
 * and local cars (`LOCAL_CAR_LANES`), mixed in. Every optional part fails
 * open to the feed as it was. Network, storage, randomness and time are
 * injected, so the whole flow runs in JVM tests.
 */
internal class SellwildFeedLoader(
    private val fetcher: SellwildFetcher,
    private val steps: SellwildSliceSteps,
    private val reporter: SellwildFailureReporter,
    private val readerId: String?,
    private val geoState: () -> String?,
    private val rng: () -> Double = { Math.random() },
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val delayMs: suspend (Long) -> Unit = { delay(it) },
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
        val sliceUrl: (String) -> String?,
    )

    private val sliceReads = HashMap<SellwildLocalKind, String>()

    suspend fun load(config: SellwildConfig): Result<SellwildFeedLoad> {
        val url = config.effectiveListingsUrl
        val primary = SellwildAPIClient.fetchPrimaryListings(fetcher, url, onPrimaryHeaders, delayMs)
            .getOrElse { return Result.failure(it) }
        val remote = config.remoteJson
        val code = config.partnerCode
        val tags = SellwildLocalTags()

        val slicesOn = SellwildJs.flag(SellwildJs.remoteValue(remote, "SLICES"), false)
        val sliceCount = SellwildFeedSlices.sliceCountOf(SellwildJs.remoteValue(remote, "SLICE_COUNT"))
        val baseTag = SellwildFeedTag.base(primary.config["rv"] as? String)

        val localized = runCatching { SellwildLocalizedListings.resolve(config) }.getOrNull()
        val localEveryN = localized?.let { SellwildLocalizedListings.everyN(it.frequency) } ?: 0
        val cars = runCatching { SellwildLocalFeeds.carsIntegration(SellwildJs.remoteValue(remote, "LOCAL_CAR_LANES"), rng) }.getOrNull()
        val geo = runCatching { geoState() }.getOrNull()

        return coroutineScope {
            val slices = if (slicesOn) async { withSlices(url, primary.listings, code, sliceCount) } else null
            val ipState = if (localized != null && localEveryN > 0) SellwildLocalizedListings.resolveState(localized, geo) else null
            val sports = if (localized != null && ipState != null) async { stateSide(localized, ipState) } else null
            val carsState = cars?.let { SellwildLocalizedListings.normState(geo) }
            val carSide = if (cars != null && carsState != null) carSide(cars, carsState) else null
            val carsMain = carSide?.let { side -> async { side.first() } }

            val sliced = slices?.await() ?: SliceResult(primary.listings, baseTag, emptyMap())
            var listings = sliced.listings
            if (sports != null && localized != null) {
                val ip = sports.await()
                tags.tag(ip.list, SellwildLocalKind.LOCAL, ip.arm)
                ip.list?.let { listings = SellwildLocalFeeds.insertShuffled(listings, it, localEveryN, rng, ::idOf) }
            }
            if (carsMain != null && cars != null) {
                val c = carsMain.await()
                tags.tag(c.list, SellwildLocalKind.CARS, c.arm)
                c.list?.let { listings = SellwildLocalFeeds.insertEveryNth(listings, it, everyNth(cars.frequency), ::idOf) }
            }
            val more: (suspend () -> List<SellwildListing>)? = carSide?.let { side ->
                suspend {
                    val files = side.more()
                    val out = ArrayList<SellwildListing>()
                    for (f in files) {
                        tags.tag(f.list, SellwildLocalKind.CARS, f.arm)
                        f.list?.let { out.addAll(it) }
                    }
                    out
                }
            }
            Result.success(
                SellwildFeedLoad(
                    listings = listings,
                    feedUrl = url,
                    tag = sliced.tag,
                    localTags = tags,
                    sliceOfListing = sliced.sliceOf,
                    sliceReads = synchronized(sliceReads) { HashMap(sliceReads) },
                    hasCarLanes = cars != null,
                    moreCars = more,
                ),
            )
        }
    }

    // ── Feed slices (section 2) ──────────────────────────────────────────────

    internal data class SliceResult(val listings: List<SellwildListing>, val tag: SellwildFeedTag, val sliceOf: Map<String, String>)

    /**
     * The reader's next [count] slices of the pub's manifest, joined in pick
     * order with repeated ids dropped, or [control] tagged fallback when the
     * manifest or first slice cannot be shown. Never throws.
     */
    internal suspend fun withSlices(
        feedUrl: String,
        control: List<SellwildListing>,
        pubCode: String,
        count: Int,
    ): SliceResult {
        val validCode = SellwildFeedSlices.isPubCode(pubCode)
        fun fallback(url: String, reason: String, ms: Long?): SliceResult {
            reporter.report(
                "feed.slice.missing", "feed", "warn",
                "slice not used ($reason); reader shown the feed file, tagged fallback",
                mapOf("reason" to reason, "file" to SellwildFeedSlices.urlFileName(url), "ms" to ms),
            )
            val tag = SellwildFeedTag(SellwildFeedSlices.EXPERIMENT, SellwildFeedTag.FALLBACK, "", if (validCode) pubCode else "")
            return SliceResult(control, tag, emptyMap())
        }
        return try {
            if (!validCode) return fallback(feedUrl, "no-code", null)
            val mUrl = SellwildFeedSlices.manifestUrl(feedUrl, pubCode)
            var start = nowMs()
            val manifest = when (val m = fetcher.fetch(mUrl, SellwildFeedSlices.FETCH_MS, false)) {
                is SellwildFetch.Body -> SellwildJs.parse(m.text).takeIf { it is JSONObject || it is JSONArray }
                    ?: return fallback(mUrl, "manifest", nowMs() - start)
                is SellwildFetch.Timeout -> return fallback(mUrl, "timeout", nowMs() - start)
                else -> return fallback(mUrl, "manifest", nowMs() - start)
            }
            val ids = steps.pickSlices(SellwildFeedSlices.stepKey(pubCode), SellwildFeedSlices.manifestSliceIds(manifest), readerId, count, rng)
            if (ids.isEmpty()) return fallback(mUrl, "no-slices", null)

            coroutineScope {
                // The extras start with the first; one that misses is left out, unreported.
                val extras = ids.drop(1).map { id ->
                    async {
                        when (val f = fetcher.fetch(SellwildFeedSlices.sliceUrl(feedUrl, id), SellwildFeedSlices.FETCH_MS, false)) {
                            is SellwildFetch.Body -> feedListings(SellwildJs.parse(f.text))
                            else -> null
                        }
                    }
                }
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
                val manifestRv = (manifest as? JSONObject)?.opt("rv") as? String
                val rv = manifestRv ?: first.rv ?: ""
                SliceResult(rs, SellwildFeedTag(SellwildFeedSlices.EXPERIMENT, id, rv, pubCode), sliceOf)
            }
        } catch (c: CancellationException) {
            throw c
        } catch (_: Throwable) {
            fallback(feedUrl, "fetch", null)
        }
    }

    /** A slice file's listings and rv, or null when it has none. */
    private class SliceFile(val listings: List<SellwildListing>, val rv: String?)

    /** A slice file is a feed file: its listings are `result.rs`. */
    private fun feedListings(json: Any?): SliceFile? {
        val result = (json as? JSONObject)?.optJSONObject("result") ?: return null
        val rs = result.optJSONArray("rs") ?: return null
        val listings = SellwildListingParser.listings(rs)
        if (listings.isEmpty()) return null
        return SliceFile(listings, result.optJSONObject("config")?.opt("rv") as? String)
    }

    // ── State slices: sports (section 4) and cars (section 3) ────────────────

    private fun note(kind: SellwildLocalKind, why: String?) {
        if (why != null) synchronized(sliceReads) { sliceReads[kind] = why }
    }

    /** A manifest's or slice file's JSON, or why it is not used; a file of ours that answered wrong is reported. */
    private suspend fun readSliceJson(url: String, stage: Char, src: SliceSource): SellwildLocalFeeds.SliceRead {
        val r = SellwildLocalFeeds.sliceReadOf(fetcher.fetch(url, SellwildLocalFeeds.FETCH_MS, false), stage)
        if (r is SellwildLocalFeeds.SliceRead.Miss && r.broken != null) {
            val what = if (stage == 'm') "manifest" else "file"
            reporter.report(
                if (r.broken == "http") "localized.slice.http" else "localized.slice.parse",
                "localized", "warn",
                "${src.lane} slice $what broken; numbered file shown",
                mapOf("kind" to src.kind.name.lowercase(), "stage" to what),
                r.status,
            )
        }
        return r
    }

    /** The state's manifest ids, or why there are none (`mnone` for no slice or no manifest URL). */
    private suspend fun slicePicks(src: SliceSource, n: Int): Pair<List<String>, String?> {
        val url = src.manifestUrl ?: return emptyList<String>() to "mnone"
        return when (val r = readSliceJson(url, 'm', src)) {
            is SellwildLocalFeeds.SliceRead.Miss -> emptyList<String>() to r.why
            is SellwildLocalFeeds.SliceRead.Ok -> {
                val ids = SellwildLocalFeeds.manifestSlices(r.value, src.lane, src.state)
                if (ids == null) emptyList<String>() to "mnone" else steps.pickSlices(src.key, ids, readerId, n, rng) to null
            }
        }
    }

    /**
     * Slice [id]'s file, counted as the id; else [fallback]. The load's own
     * slice ([main]) notes why it was or was not shown (pf_cr / pf_lr).
     */
    private suspend fun sliceFileOr(src: SliceSource, id: String?, main: Boolean, manifestMiss: String?, fallback: suspend () -> LocalFile): LocalFile {
        val url = id?.let { src.sliceUrl(it) }
        if (id == null || url == null) {
            if (main) note(src.kind, manifestMiss)
            return fallback()
        }
        val r = readSliceJson(url, 's', src)
        val list = (r as? SellwildLocalFeeds.SliceRead.Ok)?.let { sliceListings(it.value) }
        if (main) note(src.kind, if (list != null) "ok" else if (r is SellwildLocalFeeds.SliceRead.Miss) r.why else "sempty")
        return if (list != null) LocalFile(list, id) else fallback()
    }

    private fun sliceListings(json: Any?): List<SellwildListing>? {
        val rs = (json as? JSONObject)?.optJSONObject("result")?.optJSONArray("rs") ?: return null
        return SellwildListingParser.listings(rs).ifEmpty { null }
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
                val root = runCatching { org.json.JSONObject(f.text) }.getOrNull()
                if (root == null) {
                    reporter.report("localized.fetch.parse", "localized", "warn", "local listings file is not JSON; feed shown without it", file)
                    null
                } else {
                    if ((root.optJSONObject("result") ?: root).optJSONArray("rs") == null) {
                        reporter.report("localized.parse.invalid", "localized", "warn", "localized JSON has no result.rs list", file)
                    }
                    SellwildListingParser.parse(root).listings
                }
            }
            is SellwildFetch.Http -> {
                if (f.status != 403 && f.status != 404) {
                    reporter.report("localized.fetch.http", "localized", "warn", "local listings file answered with an HTTP error; feed shown without it", file, f.status)
                }
                null
            }
            SellwildFetch.Network -> {
                reporter.report("localized.fetch.network", "localized", "warn", "local listings file did not answer; feed shown without it", file)
                null
            }
            SellwildFetch.Timeout -> null
        }
    }

    private suspend fun sliceThrew(src: SliceSource, t: Throwable, fallback: suspend () -> LocalFile): LocalFile {
        if (t is CancellationException) throw t
        reporter.report(
            "localized.slice.exception", "localized", "warn",
            "${src.lane} slice threw; numbered or state file shown",
            mapOf("kind" to src.kind.name.lowercase(), "error" to t.javaClass.simpleName),
        )
        note(src.kind, "x")
        return try { fallback() } catch (c: CancellationException) { throw c } catch (_: Throwable) { noFile }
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
                listingsAt(SellwildLocalizedListings.buildCacheUrl(localized.baseUrl, localized.urlTemplate, state, slice)),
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
            ) { SellwildLocalFeeds.sportsSliceUrl(localized, it) }
            val numbered: suspend () -> LocalFile = {
                val n = steps.pickNumberedFile(src.key, SellwildLocalFeeds.SPORTS_FILES, readerId, { k -> SellwildLocalFeeds.localFileId(state, k) }, rng)
                val list = listingsAt(SellwildLocalizedListings.buildCacheUrl(localized.baseUrl, localized.urlTemplate, state, n))
                if (!list.isNullOrEmpty()) LocalFile(list, SellwildLocalFeeds.localFileId(state, n)) else file()
            }
            try {
                val (ids, why) = slicePicks(src, 1)
                sliceFileOr(src, ids.firstOrNull(), true, why, numbered)
            } catch (t: Throwable) {
                sliceThrew(src, t, file)
            }
        } catch (c: CancellationException) {
            throw c
        } catch (_: Throwable) {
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
        ) { SellwildLocalFeeds.carSliceUrl(cars.lane, it) }
        fun numbered(n: Int?): suspend () -> LocalFile = {
            if (n == null) noFile
            else LocalFile(listingsAt(SellwildLocalFeeds.carsFileUrl(cars, state, n)), SellwildLocalFeeds.localCarsFileId(cars.lane, state, n))
        }
        var picks: List<String>? = null
        val pickLock = Any()
        suspend fun picked(): Pair<List<String>, String?> {
            synchronized(pickLock) { picks?.let { return it to null } }
            val (ids, why) = slicePicks(src, 1 + SellwildLocalFeeds.EXTRA_CAR_SLICES)
            synchronized(pickLock) { picks = ids }
            return ids to why
        }
        val first: suspend () -> LocalFile = {
            try {
                val (ids, why) = picked()
                sliceFileOr(src, ids.firstOrNull(), true, why, numbered(slice))
            } catch (t: Throwable) {
                sliceThrew(src, t, numbered(slice))
            }
        }
        val more: suspend () -> List<LocalFile> = {
            try {
                val ids = synchronized(pickLock) { picks } ?: picked().first
                val next = SellwildLocalFeeds.nextSlices(slice, cars.slices, SellwildLocalFeeds.EXTRA_CAR_SLICES)
                coroutineScope {
                    if (ids.isNotEmpty()) {
                        ids.drop(1).mapIndexed { i, id -> async { sliceFileOr(src, id, false, null, numbered(next.getOrNull(i))) } }.map { it.await() }
                    } else {
                        next.map { n -> async { numbered(n)() } }.map { it.await() }
                    }
                }
            } catch (c: CancellationException) {
                throw c
            } catch (_: Throwable) {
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
        fun everyNth(percent: Double): Int {
            if (!(percent > 0)) return 0
            if (percent >= 100) return 1
            return maxOf(1, Math.round(100.0 / percent).toInt())
        }
    }
}
