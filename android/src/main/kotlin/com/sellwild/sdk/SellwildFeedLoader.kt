package com.sellwild.sdk

import com.sellwild.sdk.core.ListingsParser
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.selects.select
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.coroutineContext

/** The partner code the feed uses (spec words 3): the config's, trimmed and lower-cased. */
internal val SellwildConfig.feedPartnerCode: String get() = partnerCode.trim().lowercase()

/**
 * Loads one feed the way the web widget does (spec/FEED-PARITY.md sections
 * 2, 3, 4 and 8). First the cards: the pub's slices (`SLICES`), else the listings
 * feed. Then the same cards with the reader's state's sports listings
 * (`LOCALIZED_LISTINGS`) and local cars (`LOCAL_CAR_LANES`) mixed in. Every
 * optional part fails open to the feed as it was. Network, storage, randomness and
 * time are injected, so the whole flow runs in JVM tests.
 *
 * What is no longer waited for is cancelled, so nothing after it runs or reports.
 */
@Suppress("LongParameterList", "TooManyFunctions") // every seam injected for JVM tests; one function per step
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

    private val sliceReads = SellwildSliceReads()
    private val locals = SellwildLocalSides(fetcher, steps, readerId, rng, nowMs, delayMs, sliceReads)

    /** A load's first cards, and the tag they are counted under. */
    private class Cards(
        val listings: List<SellwildListing>,
        val tag: SellwildFeedTag,
        val sliceOf: Map<String, String> = emptyMap(),
    )

    /** A kind of local listings to mix in: its file, on its way, and at which places. */
    private class Side(
        val kind: SellwildLocalKind,
        val file: Deferred<SellwildLocalSides.LocalFile>,
        val insert: (List<SellwildListing>, List<SellwildListing>) -> List<SellwildListing>,
    )

    /**
     * One feed load. [draws] gets what can go on screen before the end: the ads alone when the
     * cards are late or missed, and then always the cards, with their local files still on their
     * way. The result is the cards with the local listings mixed in; a failure when none came.
     */
    suspend fun load(
        config: SellwildConfig,
        draws: SellwildFeedDraws = SellwildFeedDraws.None,
    ): Result<SellwildFeedLoad> {
        val url = config.effectiveListingsUrl
        val ads = AdsAlone(draws)
        val cards = (if (readsSlices(config)) slicesOrFeed(config, url, ads) else feedOnly(url, ads))
            .getOrElse { return Result.failure(it) }

        val localized = SellwildLocalizedListings.resolve(config)
        val cars = SellwildLocalFeeds.carsIntegration(SellwildJs.remoteValue(config.remoteJson, "LOCAL_CAR_LANES"), rng)
        // The reply that brought the cards said where the reader is, if the app did not.
        val geo = geoState()
        val carsState = cars?.let { SellwildLocalizedListings.normState(geo) }
        val carSide = if (cars != null && carsState != null) locals.carSide(cars, carsState) else null
        val tags = SellwildLocalTags()
        val load = SellwildFeedLoad(
            cards = cards.listings,
            feedUrl = url,
            tag = cards.tag,
            localTags = tags,
            sliceOfListing = cards.sliceOf,
            sliceReads = sliceReads,
            hasCarLanes = cars != null,
            moreCars = carSide?.let { side -> suspend { extraCars(side, tags) } },
        )
        return coroutineScope {
            // The local files' one clock starts with the cards, not when they are drawn.
            val clock = async { delayMs(SellwildLocalFeeds.LOCAL_WAIT_MS) }
            val sides = ArrayList<Side>()
            // No async inside a stdlib lambda here or below: Android lint's compose detector
            // cannot read the stdlib's metadata there and fails the lint run.
            val everyN = if (localized != null) SellwildLocalizedListings.everyN(localized.frequency) else 0
            val state = localized?.takeIf { everyN > 0 }?.let { SellwildLocalizedListings.resolveState(it, geo) }
            if (localized != null && state != null) {
                sides += Side(SellwildLocalKind.LOCAL, async { locals.stateSide(localized, state) }) { feed, local ->
                    SellwildLocalFeeds.insertShuffled(feed, local, everyN, rng, ::idOf)
                }
            }
            if (cars != null && carSide != null) {
                sides += Side(SellwildLocalKind.CARS, async { carSide.first() }) { feed, local ->
                    SellwildLocalFeeds.insertEveryNth(feed, local, everyNth(cars.frequency), ::idOf)
                }
            }
            draws.feed(load)
            val mixed = mix(cards.listings, sides, tags, clock)
            coroutineContext.cancelChildren()
            Result.success(if (mixed.size > cards.listings.size) load.showing(mixed) else load)
        }
    }

    /**
     * [feed] with every side's listings that are here before [clock] is over: one wait for all
     * of them, and one mix. A file that comes later is left out.
     */
    private suspend fun mix(
        feed: List<SellwildListing>,
        sides: List<Side>,
        tags: SellwildLocalTags,
        clock: Deferred<Unit>,
    ): List<SellwildListing> {
        val files = sides.map { side ->
            // The first clause wins when both are ready: a file that is here is mixed in.
            select<SellwildLocalSides.LocalFile?> {
                side.file.onAwait { it }
                clock.onAwait { null }
            }
        }
        var mixed = feed
        for ((side, file) in sides.zip(files)) {
            val local = file?.list ?: continue
            tags.tag(local, side.kind, file.arm)
            mixed = side.insert(mixed, local)
        }
        return mixed
    }

    /** The extra cars for house cards. Never throws. */
    private suspend fun extraCars(side: SellwildLocalSides.CarSide, tags: SellwildLocalTags): List<SellwildListing> {
        val out = ArrayList<SellwildListing>()
        for (file in side.more()) {
            tags.tag(file.list, SellwildLocalKind.CARS, file.arm)
            out.addAll(file.list.orEmpty())
        }
        return out
    }

    // ── The first cards (sections 2 and 8.3) ─────────────────────────────────

    /** The ad rows alone, at most once a load. */
    private class AdsAlone(private val draws: SellwildFeedDraws) {
        private val drawn = AtomicBoolean()

        suspend fun up() {
            if (drawn.compareAndSet(false, true)) draws.adsAlone()
        }
    }

    /** The listings feed. Its first try missing, or 1500 ms without an answer, puts the ad rows up. */
    private suspend fun feedOnly(url: String, ads: AdsAlone): Result<Cards> = coroutineScope {
        val backup = launch {
            delayMs(SellwildFeedSlices.BACKUP_MS)
            ads.up()
        }
        val reply = primary(url) { ads.up() }
        backup.cancelAndJoin()
        reply.map { Cards(it.listings, SellwildFeedTag.base(it.config["rv"] as? String)) }
    }

    private suspend fun primary(url: String, onFirstMiss: suspend () -> Unit = {}): Result<SellwildListingsResponse> =
        SellwildAPIClient.fetchPrimaryListings(fetcher, url, onPrimaryHeaders, delayMs, onFirstMiss)

    /** Whether SLICES is on and the reader is on its side of SLICES_SHARE. */
    private fun readsSlices(config: SellwildConfig): Boolean {
        if (!SellwildJs.envFlag(SellwildJs.remoteValue(config.remoteJson, "SLICES"))) return false
        val share = SellwildFeedSlices.slicesShareOf(SellwildJs.remoteValue(config.remoteJson, "SLICES_SHARE"))
        return SellwildFeedSlices.onSlicesSide(share, readerId, SellwildFeedSlices.appRoll(rng))
    }

    /** What can happen while the reader waits for their first cards. */
    private sealed class Turn {
        /** The first slice can be shown; the extra ones may still be on their way. */
        object FirstSlice : Turn()

        /** [SellwildFeedSlices.BACKUP_MS] went by. */
        object Backup : Turn()

        /** [SellwildFeedSlices.WAIT_MS] went by. */
        object Late : Turn()
        class Slices(val read: SlicesRead) : Turn()
        class Feed(val reply: Result<SellwildListingsResponse>) : Turn()
    }

    /**
     * The reader's slices, or the listings feed when they miss or take too long (spec 2.7). The
     * feed is asked for on a miss, or 1500 ms in with no slice here; it is shown on a miss, or
     * 3000 ms in. A feed that failed is no reason to stop waiting for the slices.
     */
    private suspend fun slicesOrFeed(
        config: SellwildConfig,
        url: String,
        ads: AdsAlone,
    ): Result<Cards> = coroutineScope {
        val code = config.feedPartnerCode
        val count = SellwildFeedSlices.sliceCountOf(SellwildJs.remoteValue(config.remoteJson, "SLICE_COUNT"))
        val turns = Channel<Turn>(Channel.UNLIMITED)
        val extrasOver = CompletableDeferred<Unit>()
        launch {
            delayMs(SellwildFeedSlices.BACKUP_MS)
            turns.send(Turn.Backup)
            delayMs(SellwildFeedSlices.WAIT_MS - SellwildFeedSlices.BACKUP_MS)
            turns.send(Turn.Late)
        }
        launch { turns.send(Turn.Slices(readSlices(url, code, count, extrasOver) { turns.trySend(Turn.FirstSlice) })) }

        var firstIn = false
        var late = false
        var asked = false
        var miss: String? = null
        var reply: Result<SellwildListingsResponse>? = null
        var shown: Result<Cards>? = null
        while (shown == null) {
            var askFeed = false
            when (val turn = turns.receive()) {
                is Turn.FirstSlice -> firstIn = true
                is Turn.Backup -> askFeed = !firstIn
                is Turn.Late -> {
                    late = true
                    extrasOver.complete(Unit)
                }
                is Turn.Feed -> reply = turn.reply
                is Turn.Slices -> when (turn.read) {
                    is SlicesRead.Here -> shown = Result.success(turn.read.cards)
                    is SlicesRead.Missed -> {
                        report(turn.read)
                        miss = turn.read.reason
                        askFeed = true
                    }
                }
            }
            if (askFeed) {
                if (!asked) launch { turns.send(Turn.Feed(primary(url))) }
                asked = true
                ads.up()
            }
            if (shown == null && reply != null) shown = instead(reply, code, miss, late && !firstIn)
        }
        // The one not shown is dropped, whenever it answers.
        coroutineContext.cancelChildren()
        shown
    }

    /** The listings feed's [reply] in place of the slices that missed ([miss]) or are [late]; null to go on waiting. */
    private fun instead(
        reply: Result<SellwildListingsResponse>,
        code: String,
        miss: String?,
        late: Boolean,
    ): Result<Cards>? {
        val reason = miss ?: if (late && reply.isSuccess) SellwildSliceMiss.TIMEOUT else return null
        return reply.map { Cards(it.listings, SellwildFeedTag.fallback(code, reason)) }
    }

    // ── Feed slices (section 2) ──────────────────────────────────────────────

    /** The reader's slices as cards, or why they cannot be shown. */
    private sealed class SlicesRead {
        class Here(val cards: Cards) : SlicesRead()

        /** [file] is the URL that missed, [ms] how long the reader waited, [reply] what it answered. */
        class Missed(
            val reason: String,
            val file: String,
            val ms: Long? = null,
            val reply: SliceReply.Miss? = null,
        ) : SlicesRead()
    }

    /** A manifest's or slice's JSON, or what the request gave instead. */
    private sealed class SliceReply {
        class Json(val value: Any, val headers: Map<String, String>) : SliceReply()
        class Miss(val status: Int? = null, val error: Throwable? = null) : SliceReply()
    }

    /** `feed.slice.missing`, once a load. A slice that is only slow is not reported: its tag counts it. */
    private fun report(miss: SlicesRead.Missed) = logFeedWarning(
        SellwildFailureCode.FEED_SLICE_MISSING,
        SellwildFailureComponent.FEED,
        "slice not used (${miss.reason}); reader shown the feed file, tagged fallback",
        mapOf("reason" to miss.reason, "file" to SellwildFeedSlices.urlFileName(miss.file), "ms" to miss.ms),
        httpStatus = miss.reply?.status,
        error = miss.reply?.error,
    )

    /**
     * A manifest's or slice's JSON. No answer or a cut-off body is asked for once more at once,
     * past any cache (spec 2.8); an HTTP error or a body that is not JSON is settled.
     */
    private suspend fun sliceJson(url: String): SliceReply {
        var fetched = fetcher.fetch(url, SellwildFeedSlices.FETCH_MS, false)
        if (fetched is SellwildFetch.Network) fetched = fetcher.fetch(url, SellwildFeedSlices.FETCH_MS, true)
        coroutineContext.ensureActive()
        return when (fetched) {
            is SellwildFetch.Body -> when (val value = SellwildJs.parse(fetched.text)) {
                is JSONObject, is JSONArray -> SliceReply.Json(value, fetched.headers)
                else -> SliceReply.Miss(error = JSONException("not JSON"))
            }
            is SellwildFetch.Http -> SliceReply.Miss(status = fetched.status)
            is SellwildFetch.Network -> SliceReply.Miss(error = fetched.error)
            is SellwildFetch.Timeout -> SliceReply.Miss()
        }
    }

    /**
     * The reader's next [count] slices, joined, or why the first cannot be shown. [onFirst] is
     * called once it can; an extra one that failed, or is not here when [extrasOver], is left
     * out. Throws only when cancelled.
     */
    private suspend fun readSlices(
        feedUrl: String,
        code: String,
        count: Int,
        extrasOver: Deferred<Unit>,
        onFirst: () -> Unit,
    ): SlicesRead = try {
        readSlicesOrThrow(feedUrl, code, count, extrasOver, onFirst)
    } catch (c: CancellationException) {
        throw c
    } catch (t: Throwable) {
        SlicesRead.Missed(SellwildSliceMiss.EMPTY, feedUrl, reply = SliceReply.Miss(error = t))
    }

    @Suppress("ReturnCount") // spec 2.10: one return per reason
    private suspend fun readSlicesOrThrow(
        feedUrl: String,
        code: String,
        count: Int,
        extrasOver: Deferred<Unit>,
        onFirst: () -> Unit,
    ): SlicesRead {
        if (!SellwildFeedSlices.isPubCode(code)) return SlicesRead.Missed(SellwildSliceMiss.NO_CODE, feedUrl)
        val started = nowMs()
        val manifestUrl = SellwildFeedSlices.manifestUrl(feedUrl, code)
        val manifest = when (val reply = sliceJson(manifestUrl)) {
            is SliceReply.Json -> reply
            is SliceReply.Miss ->
                return SlicesRead.Missed(SellwildSliceMiss.MANIFEST, manifestUrl, nowMs() - started, reply)
        }
        // The feed may not be asked for at all: this reply says where the reader is (spec 2.3).
        onPrimaryHeaders(manifest.headers)
        val listed = SellwildFeedSlices.manifestSliceIds(manifest.value)
        val ids = steps.pickSlices(SellwildFeedSlices.stepKey(code), listed, readerId, count, rng)
        if (ids.isEmpty()) return SlicesRead.Missed(SellwildSliceMiss.NO_SLICES, manifestUrl)

        return coroutineScope {
            val extras = ArrayList<Deferred<SliceReply>>()
            for (id in ids.drop(1)) extras.add(async { sliceJson(SellwildFeedSlices.sliceUrl(feedUrl, id)) })
            val url = SellwildFeedSlices.sliceUrl(feedUrl, ids[0])
            val files = ArrayList<SellwildSliceFile>()
            val missed = when (val reply = sliceJson(url)) {
                is SliceReply.Miss -> SlicesRead.Missed(SellwildSliceMiss.FETCH, url, nowMs() - started, reply)
                is SliceReply.Json -> {
                    fileOf(ids[0], reply)?.let { files.add(it) }
                    if (files.isEmpty()) SlicesRead.Missed(SellwildSliceMiss.EMPTY, url) else null
                }
            }
            if (missed == null) {
                onFirst()
                for ((i, extra) in extras.withIndex()) {
                    // The first clause wins when both are ready: a slice that is here is shown.
                    val reply = select<SliceReply?> {
                        extra.onAwait { it }
                        extrasOver.onAwait { null }
                    }
                    fileOf(ids[i + 1], reply)?.let { files.add(it) }
                }
            }
            coroutineContext.cancelChildren()
            missed ?: joined(files, manifest.value, code)
        }
    }

    private fun joined(files: List<SellwildSliceFile>, manifest: Any, code: String): SlicesRead {
        // An object: only an object's `slices` gives ids (manifestSliceIds).
        val slices = SellwildFeedSlices.joinSlices(files, manifest as JSONObject, code)
        return SlicesRead.Here(Cards(slices.listings, slices.tag, slices.sliceOf))
    }

    /** A slice file is a feed file: its listings are `result.rs`. Null for one with none. */
    private fun fileOf(id: String, reply: SliceReply?): SellwildSliceFile? {
        val json = (reply as? SliceReply.Json)?.value
        val listings = ListingsParser.sliceListings(json) ?: return null
        // It has listings, so it has a `result`.
        val config = (json as JSONObject).getJSONObject("result").optJSONObject("config")
        return SellwildSliceFile(id, listings, config?.opt("rv") as? String)
    }

    companion object {
        /** A listing's id for de-duping, or null for one with none. */
        fun idOf(listing: SellwildListing): String? = listing.id.takeIf { it.isNotEmpty() }

        /** Slots between local listings for a percent: 25 is every 4th, 0 off, 100 or more every slot. */
        fun everyNth(percent: Double): Int = when {
            !(percent > 0) -> 0
            percent >= ALL_PERCENT -> 1
            else -> Math.round(ALL_PERCENT / percent).coerceIn(1, Int.MAX_VALUE.toLong()).toInt()
        }

        private const val ALL_PERCENT = 100.0
    }
}
