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
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONException

/**
 * Reads the local files of one feed load: the reader's state's sports listings and local cars
 * (spec/FEED-PARITY.md sections 3 and 4). A state slice first, else its numbered file. Nothing
 * here throws but a cancelled load.
 */
@Suppress("LongParameterList", "TooManyFunctions") // SellwildFeedLoader's own seams; one function per step
internal class SellwildLocalSides(
    private val fetcher: SellwildFetcher,
    private val steps: SellwildSliceSteps,
    private val readerId: String?,
    private val rng: () -> Double,
    private val nowMs: () -> Long,
    private val delayMs: suspend (Long) -> Unit,
    private val sliceReads: SellwildSliceReads,
) {

    /** A local file's listings and the file id its cards count for. */
    data class LocalFile(val list: List<SellwildListing>?, val arm: String?)

    private val noFile = LocalFile(null, null)

    /** A state's slices: a car lane's or the sports files'. */
    private class SliceSource(
        val key: String,
        val kind: SellwildLocalKind,
        val lane: String,
        val state: String,
        val manifestUrl: String?,
        /** The file of an id from the manifest (checked there), or its light one. */
        val sliceUrl: (id: String, light: Boolean) -> String,
    )

    /** The slice ids a state's manifest gives the reader, or why there are none; [light]: read their light files. */
    private class Picks(val ids: List<String>, val why: String, val light: Boolean = false)

    /** A slice's listings, or none and why. */
    private class SliceList(val list: List<SellwildListing>?, val why: String)

    // ── Slices ───────────────────────────────────────────────────────────────

    /** A manifest's or slice file's JSON, or why it is not used; a file of ours that answered wrong is reported. */
    private suspend fun readSliceJson(url: String, stage: Char, src: SliceSource): SellwildLocalFeeds.SliceRead {
        val fetched = fetcher.fetch(url, SellwildLocalFeeds.FETCH_MS, false)
        currentCoroutineContext().ensureActive()
        val r = SellwildLocalFeeds.sliceReadOf(fetched, stage)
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

    /** The state's picked slice ids, or why there are none (`mnone` for no slice or no manifest URL). */
    @Suppress("ReturnCount") // no manifest, a manifest that missed, then the picks
    private suspend fun slicePicks(src: SliceSource, n: Int): Picks {
        val none = Picks(emptyList(), "mnone")
        val url = src.manifestUrl ?: return none
        val manifest = when (val r = readSliceJson(url, 'm', src)) {
            is SellwildLocalFeeds.SliceRead.Miss -> return Picks(emptyList(), r.why)
            is SellwildLocalFeeds.SliceRead.Ok -> r.value
        }
        val ids = SellwildLocalFeeds.manifestSlices(manifest, src.lane, src.state) ?: return none
        return Picks(steps.pickSlices(src.key, ids, readerId, n, rng), "ok", SellwildLocalFeeds.bigSlices(manifest))
    }

    /** The [n]th picked slice's listings, or none and why: the manifest's reason when it gave no such slice. */
    @Suppress("ReturnCount") // no such slice, a slice that missed, then its listings
    private suspend fun sliceList(src: SliceSource, picks: Picks, n: Int): SliceList {
        val id = picks.ids.getOrNull(n) ?: return SliceList(null, picks.why)
        val json = when (val r = readSliceJson(src.sliceUrl(id, picks.light), 's', src)) {
            is SellwildLocalFeeds.SliceRead.Miss -> return SliceList(null, r.why)
            is SellwildLocalFeeds.SliceRead.Ok -> r.value
        }
        val list = ListingsParser.sliceListings(json) ?: return SliceList(null, "sempty")
        return SliceList(if (picks.light) SellwildLocalFeeds.photosOnCdn(list) else list, "ok")
    }

    /**
     * The load's own slice, counted as its id, else [fallback]. Why is noted before the
     * fallback is asked for: the mix may not wait for that.
     */
    private suspend fun mainSlice(src: SliceSource, picks: Picks, fallback: suspend () -> LocalFile): LocalFile {
        val slice = sliceList(src, picks, 0)
        sliceReads.note(src.kind, slice.why)
        return if (slice.list != null) LocalFile(slice.list, picks.ids[0]) else fallback()
    }

    private suspend fun sliceThrew(src: SliceSource, t: Throwable, fallback: suspend () -> LocalFile): LocalFile {
        logFeedWarning(
            SellwildFailureCode.LOCALIZED_SLICE_EXCEPTION,
            SellwildFailureComponent.LOCALIZED,
            "${src.lane} slice threw; numbered or state file shown",
            mapOf("kind" to src.kind.name.lowercase()),
            error = t,
        )
        sliceReads.note(src.kind, "x")
        return guarded("${src.lane} fallback file", noFile, fallback)
    }

    /** [read], or [none] when it threw something other than a miss: it is left out, and reported. */
    private suspend fun <T> guarded(what: String, none: T, read: suspend () -> T): T = try {
        read()
    } catch (c: CancellationException) {
        throw c
    } catch (t: Throwable) {
        localWarning(
            SellwildFailureCode.LOCALIZED_FETCH_EXCEPTION,
            "$what threw; the feed shows without it",
            emptyMap(),
            error = t
        )
        none
    }

    // ── Numbered and state files ─────────────────────────────────────────────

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
        var fetched = fetcher.fetch(url, LOCAL_FILE_MS, false)
        if (SellwildAPIClient.isRetryable(fetched)) {
            delayMs(SellwildAPIClient.RETRY_DELAY_MS)
            fetched = fetcher.fetch(url, LOCAL_FILE_MS, true)
        }
        currentCoroutineContext().ensureActive()
        return when (fetched) {
            is SellwildFetch.Body -> listingsIn(fetched.text, file)
            is SellwildFetch.Http -> {
                if (!Fetch.isMissingStateCache(fetched.status)) {
                    localWarning(
                        SellwildFailureCode.LOCALIZED_FETCH_HTTP,
                        "local listings file answered with an HTTP error; feed shown without it",
                        file,
                        fetched.status,
                    )
                }
                null
            }
            is SellwildFetch.Network -> {
                localWarning(
                    SellwildFailureCode.LOCALIZED_FETCH_NETWORK,
                    "local listings file did not answer; feed shown without it",
                    file,
                    error = fetched.error
                )
                null
            }
            SellwildFetch.Timeout -> null
        }
    }

    private fun listingsIn(text: String, file: Map<String, Any?>): List<SellwildListing>? {
        val root = try {
            ListingsParser.jsonObject(text)
        } catch (e: JSONException) {
            localWarning(
                SellwildFailureCode.LOCALIZED_FETCH_PARSE,
                "local listings file is not JSON; feed shown without it",
                file,
                error = e
            )
            return null
        }
        if ((root.optJSONObject("result") ?: root).optJSONArray("rs") == null) {
            localWarning(SellwildFailureCode.LOCALIZED_PARSE_INVALID, "localized JSON has no result.rs list", file)
        }
        return ListingsParser.parse(root).listings
    }

    private fun localWarning(
        code: String,
        message: String,
        file: Map<String, Any?>,
        status: Int? = null,
        error: Throwable? = null,
    ) = logFeedWarning(code, SellwildFailureComponent.LOCALIZED, message, file, status, error)

    // ── Sports (section 4) ───────────────────────────────────────────────────

    /**
     * The reader's state's localized listings: for the sports files, the
     * slice at the reader's place, else the numbered file at their place
     * (1..100), else the state file; for any other integration the state file.
     */
    suspend fun stateSide(localized: SellwildLocalizedListings.Integration, state: String): LocalFile {
        val slice = SellwildLocalFeeds.rotationSlice(localized.slices, readerId, nowMs(), rng)
        fun url(n: Int?) = SellwildLocalizedListings.buildCacheUrl(localized.baseUrl, localized.urlTemplate, state, n)
        val file: suspend () -> LocalFile = {
            LocalFile(listingsAt(url(slice)), SellwildLocalFeeds.localFileId(state, slice))
        }
        if (!SellwildLocalFeeds.hasSportsSlices(localized)) return guarded("the state's localized file", noFile, file)
        val src = SliceSource(
            SellwildLocalFeeds.stepKey(SellwildLocalFeeds.SPORTS_LANE, state),
            SellwildLocalKind.LOCAL,
            SellwildLocalFeeds.SPORTS_LANE,
            state,
            SellwildLocalFeeds.sportsManifestUrl(localized, state),
        ) { id, _ -> SellwildLocalFeeds.sportsSlicePath(localized, id) }
        val numbered: suspend () -> LocalFile = {
            val fileId = { k: Int -> SellwildLocalFeeds.localFileId(state, k) }
            val n = steps.pickNumberedFile(src.key, SellwildLocalFeeds.SPORTS_FILES, readerId, fileId, rng)
            val list = listingsAt(url(n))
            if (!list.isNullOrEmpty()) LocalFile(list, fileId(n)) else file()
        }
        return try {
            mainSlice(src, slicePicks(src, 1), numbered)
        } catch (c: CancellationException) {
            throw c
        } catch (t: Throwable) {
            sliceThrew(src, t, file)
        }
    }

    // ── Cars (section 3) ─────────────────────────────────────────────────────

    /** A load's cars in a state: the main file, and the house cards' extra files. */
    class CarSide(val first: suspend () -> LocalFile, val more: suspend () -> List<LocalFile>)

    /**
     * The cars of a lane and state: the slice at the reader's place (and for
     * house cards the next 2), else this hour's numbered file (and the 2 after it).
     */
    fun carSide(cars: SellwildLocalCars, state: String): CarSide {
        val hour = SellwildLocalFeeds.rotationSlice(cars.slices, readerId, nowMs(), rng)
        val src = SliceSource(
            SellwildLocalFeeds.stepKey(cars.lane, state),
            SellwildLocalKind.CARS,
            cars.lane,
            state,
            SellwildLocalFeeds.carManifestUrl(cars.lane, state),
        ) { id, light ->
            if (light) {
                SellwildLocalFeeds.carSliceLightPath(cars.lane, id)
            } else {
                SellwildLocalFeeds.carSlicePath(cars.lane, id)
            }
        }
        val numbered: suspend (Int?) -> LocalFile = { n ->
            if (n == null) {
                noFile
            } else {
                LocalFile(
                    listingsAt(SellwildLocalFeeds.carsFileUrl(cars, state, n)),
                    SellwildLocalFeeds.localCarsFileId(cars.lane, state, n)
                )
            }
        }
        // One manifest read a load, shared by the main file and the extras. A read the mix gave
        // up on is not kept: the extras then ask again.
        val lock = Mutex()
        var picks: Picks? = null
        val picked: suspend () -> Picks = {
            lock.withLock { picks ?: slicePicks(src, 1 + SellwildLocalFeeds.EXTRA_CAR_SLICES).also { picks = it } }
        }
        val first: suspend () -> LocalFile = {
            try {
                mainSlice(src, picked()) { numbered(hour) }
            } catch (c: CancellationException) {
                throw c
            } catch (t: Throwable) {
                sliceThrew(src, t) { numbered(hour) }
            }
        }
        val more: suspend () -> List<LocalFile> = {
            guarded("the house cards' extra car files", emptyList()) {
                val ids = picked()
                val next = SellwildLocalFeeds.nextSlices(hour, cars.slices, SellwildLocalFeeds.EXTRA_CAR_SLICES)
                val count = if (ids.ids.isEmpty()) next.size else ids.ids.size - 1
                coroutineScope {
                    val files = ArrayList<Deferred<LocalFile>>()
                    for (k in 0 until count) {
                        val id = ids.ids.getOrNull(k + 1)
                        files.add(async { extraFile(sliceList(src, ids, k + 1), id) { numbered(next.getOrNull(k)) } })
                    }
                    files.awaitAll()
                }
            }
        }
        return CarSide(first, more)
    }

    /** An extra slice, else its numbered file, unreported. */
    private suspend fun extraFile(slice: SliceList, id: String?, numbered: suspend () -> LocalFile): LocalFile =
        if (slice.list != null) LocalFile(slice.list, id) else numbered()

    companion object {
        /** How long a localized or numbered car file may take, each try. */
        const val LOCAL_FILE_MS = 3_000L
    }
}
