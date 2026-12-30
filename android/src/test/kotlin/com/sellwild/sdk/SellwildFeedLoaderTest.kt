package com.sellwild.sdk

import com.sellwild.sdk.core.ListingsParser
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A [SellwildFetcher] that answers from a table, each URL's answers in turn (the last
 * repeats). Unknown URLs are 404.
 */
internal class FakeFetcher(vararg routes: Pair<String, Any>) : SellwildFetcher {
    data class Call(val url: String, val timeoutMs: Long, val noCache: Boolean)

    private val answers = HashMap<String, MutableList<SellwildFetch>>()
    val calls = mutableListOf<Call>()
    var throwFor: Set<String> = emptySet()

    /** URLs whose fetch never answers: it waits until the load is cancelled. */
    var hangFor: Set<String> = emptySet()

    init {
        for ((url, a) in routes) set(url, a)
    }

    fun set(url: String, answer: Any) {
        answers[url] = when (answer) {
            is List<*> -> answer.map { asFetch(it!!) }.toMutableList()
            else -> mutableListOf(asFetch(answer))
        }
    }

    private fun asFetch(a: Any): SellwildFetch = when (a) {
        is SellwildFetch -> a
        is String -> SellwildFetch.Body(a)
        is Int -> SellwildFetch.Http(a)
        else -> error("bad answer $a")
    }

    override suspend fun fetch(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch {
        calls += Call(url, timeoutMs, noCache)
        check(url !in throwFor) { "boom" }
        if (url in hangFor) kotlinx.coroutines.awaitCancellation()
        val list = answers[url] ?: return SellwildFetch.Http(404)
        return if (list.size > 1) list.removeAt(0) else list[0]
    }

    fun asked(url: String) = calls.count { it.url == url }
}

/** The feed load, end to end with a fake network (spec/FEED-PARITY.md sections 2, 3, 4 and 8). */
class SellwildFeedLoaderTest {

    private val uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    private val feedUrl = "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub"
    private val manifest = "https://cache.sellwild.com/slices/pubs/examplepub.json"
    private fun slice(id: String) = "https://cache.sellwild.com/slices/$id-avif"

    private fun feed(vararg ids: String, rv: String? = null, extra: (String) -> String = { "" }): String {
        val rs = ids.joinToString(
            ","
        ) { """{"id":"$it","title":"Item $it","photos":[{"url":"https://img.example/$it.jpg"}]${extra(it)}}""" }
        val config = rv?.let { ""","config":{"rv":"$it"}""" }.orEmpty()
        return """{"result":{"rs":[$rs]$config}}"""
    }

    private fun config(remote: JSONObject = JSONObject(), code: String = "examplepub") =
        SellwildConfig(
            partnerCode = code,
            listingsUrl = feedUrl,
            slug = "examplepub-app",
            remoteJson = remote.toString()
        )

    private class Rig(
        val fetcher: FakeFetcher,
        val store: MapStore = MapStore(),
        val sink: ListSink = ListSink(),
        val readerId: String? = null,
        val state: String? = null,
        rng: Double = 0.0,
    ) {
        val delays = mutableListOf<Long>()
        val headers = mutableListOf<Map<String, String>>()
        val steps = SellwildSliceSteps(store)
        val loader = SellwildFeedLoader(
            fetcher = fetcher,
            steps = steps,
            readerId = readerId,
            geoState = { state },
            rng = { rng },
            nowMs = { 0L },
            delayMs = { delays += it },
            onPrimaryHeaders = { headers += it },
        )
    }

    private fun ids(load: SellwildFeedLoad) = load.listings.map { it.id }

    // ── The listings feed and its retry (section 8) ──────────────────────────

    @Test
    fun `a failed feed fetch is tried once more after 1 s, asking for a fresh copy`() = runTest {
        for (first in listOf<Any>(SellwildFetch.Network(), 503, "not json", SellwildFetch.Timeout)) {
            val f = FakeFetcher(feedUrl to listOf(first, feed("1", "2", rv = "d0")))
            val rig = Rig(f)
            val load = rig.loader.load(config()).getOrThrow()
            assertEquals(listOf("1", "2"), ids(load))
            assertEquals(listOf(false, true), f.calls.map { it.noCache })
            assertEquals(listOf(1000L), rig.delays)
            assertEquals(SellwildFeedTag.base("d0"), load.tag)
        }
    }

    @Test
    fun `a 4xx feed answer is settled, not retried (spec 8_1)`() = runTest {
        for (status in listOf(400, 403, 404, 429)) {
            val f = FakeFetcher(feedUrl to listOf(status, feed("1")))
            val rig = Rig(f)
            assertTrue(rig.loader.load(config()).isFailure)
            assertEquals(1, f.asked(feedUrl))
            assertTrue(rig.delays.isEmpty())
        }
    }

    @Test
    fun `a feed that fails twice is an error`() = runTest {
        val f = FakeFetcher(feedUrl to 500)
        val result = Rig(f).loader.load(config())
        assertTrue(result.isFailure)
        assertEquals("HTTP 500 from $feedUrl", result.exceptionOrNull()?.message)
        assertEquals(2, f.asked(feedUrl))
        assertTrue(Rig(FakeFetcher(feedUrl to SellwildFetch.Network())).loader.load(config()).isFailure)
        assertTrue(Rig(FakeFetcher(feedUrl to SellwildFetch.Timeout)).loader.load(config()).isFailure)
        assertTrue(Rig(FakeFetcher(feedUrl to "nope")).loader.load(config()).isFailure)
    }

    @Test
    fun `the feed answer's headers seed the geo`() = runTest {
        val f = FakeFetcher(feedUrl to SellwildFetch.Body(feed("1"), mapOf("cloudfront-viewer-country-region" to "TX")))
        val rig = Rig(f)
        rig.loader.load(config())
        assertEquals("TX", rig.headers.single()["cloudfront-viewer-country-region"])
    }

    @Test
    fun `fetchListings keeps working for custom UIs`() = runTest {
        val f = FakeFetcher(feedUrl to feed("7"))
        val r = SellwildAPIClient.fetchPrimaryListings(f, feedUrl, onHeaders = {}, delayMs = {})
        assertEquals("7", r.getOrThrow().listings.single().id)
    }

    // ── Slices (section 2) ───────────────────────────────────────────────────

    private fun slicesOn(count: Any? = null) = JSONObject().put(
        "SLICES",
        true
    ).apply { if (count != null) put("SLICE_COUNT", count) }

    @Test
    fun `slices off reads the feed only`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1"))
        val load = Rig(f).loader.load(config(JSONObject().put("SLICES", "off"))).getOrThrow()
        assertEquals(listOf(feedUrl), f.calls.map { it.url })
        assertEquals("base", load.tag.swx)
    }

    @Test
    fun `slices joined in pick order, repeats dropped, tagged with the first`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("f1", rv = "d0"),
            manifest to """{"v":2,"rv":"r9","slices":[["s-a1",3],["s-b2",1],"s-c3","s-d4","s-e5"]}""",
            slice("s-d4") to feed("1", "2"),
            slice("s-e5") to feed("2", "3"),
        )
        val rig = Rig(f, readerId = uid)
        val load = rig.loader.load(config(slicesOn("2"))).getOrThrow()
        assertEquals(listOf("1", "2", "3"), ids(load))
        assertEquals(SellwildFeedTag("slices", "s-d4", "r9", "examplepub"), load.tag)
        assertEquals(mapOf("1" to "s-d4", "2" to "s-d4", "3" to "s-e5"), load.sliceOfListing)
        assertTrue(f.calls.filter { it.url != feedUrl }.all { it.timeoutMs == 1500L })
        // A seen card moves the reader past its slice.
        rig.steps.noteSeen(load.stepFileOf(load.listings[2])!!)
        assertEquals("1", rig.store.map["_sw_slice_step:slices:examplepub"])
        assertTrue(rig.sink.sent.isEmpty())
    }

    @Test
    fun `a slice with no manifest rv takes the slice file's`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("f1"),
            manifest to """{"slices":["s-a1"]}""",
            slice("s-a1") to feed("1", rv = "r2"),
        )
        assertEquals("r2", Rig(f).loader.load(config(slicesOn())).getOrThrow().tag.swv)
    }

    @Test
    fun `an extra slice that misses is left out, unreported`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("f1"),
            manifest to """{"slices":["s-a1","s-b2","s-c3"]}""",
            slice("s-a1") to feed("1"),
            slice("s-b2") to SellwildFetch.Timeout,
            slice("s-c3") to feed("3"),
        )
        val rig = Rig(f, rng = 0.0)
        val load = rig.loader.load(config(slicesOn(9))).getOrThrow()
        assertEquals(listOf("1", "3"), ids(load))
        assertTrue(rig.sink.sent.isEmpty())
    }

    private suspend fun fallbackFor(
        vararg routes: Pair<String, Any>,
        code: String = "examplepub",
    ): Pair<SellwildFeedLoad, ListSink.Sent> {
        val f = FakeFetcher(feedUrl to feed("f1", "f2", rv = "d0"), *routes)
        val rig = Rig(f, readerId = uid)
        val load = rig.loader.load(config(slicesOn(), code)).getOrThrow()
        assertEquals(listOf("f1", "f2"), ids(load))
        assertEquals("fallback", load.tag.swr)
        assertEquals("slices", load.tag.swx)
        assertEquals("", load.tag.swv)
        return load to rig.sink.failures("feed.slice.missing").single()
    }

    @Test
    fun `every slice miss falls back to the feed and says why`() = runTest {
        fun reason(s: ListSink.Sent) = s.attributes["ctx.reason"]
        assertEquals("manifest", reason(fallbackFor(manifest to 404).second))
        assertEquals("manifest", reason(fallbackFor(manifest to "nope").second))
        val timeout = fallbackFor(manifest to SellwildFetch.Timeout).second
        assertEquals("timeout", reason(timeout))
        assertEquals("examplepub.json", timeout.attributes["ctx.file"])
        assertEquals("0", timeout.attributes["ctx.ms"])
        assertEquals("no-slices", reason(fallbackFor(manifest to """{"slices":["BAD"]}""").second))
        assertEquals("no-slices", reason(fallbackFor(manifest to "[1]").second))
        val sliceRoutes = arrayOf(manifest to """{"slices":["s-a1"]}""")
        assertEquals("fetch", reason(fallbackFor(*sliceRoutes, slice("s-a1") to 500).second))
        assertEquals("fetch", reason(fallbackFor(*sliceRoutes, slice("s-a1") to "nope").second))
        val sliceTimeout = fallbackFor(*sliceRoutes, slice("s-a1") to SellwildFetch.Timeout).second
        assertEquals("timeout", reason(sliceTimeout))
        assertEquals("s-a1-avif", sliceTimeout.attributes["ctx.file"])
        assertEquals("empty", reason(fallbackFor(*sliceRoutes, slice("s-a1") to """{"result":{"rs":[]}}""").second))
        assertEquals("empty", reason(fallbackFor(*sliceRoutes, slice("s-a1") to """{"rs":[{"id":"1"}]}""").second))
        assertEquals("empty", reason(fallbackFor(*sliceRoutes, slice("s-a1") to "[]").second))
        val (noCode, noCodeSent) = fallbackFor(code = "bad code!")
        assertEquals("no-code", reason(noCodeSent))
        assertEquals("", noCode.tag.swc)
        val (_, sent) = fallbackFor(manifest to 404)
        assertEquals("feed", sent.label)
        assertEquals("warn", sent.attributes["severity"])
    }

    @Test
    fun `a fetcher that throws falls back to the feed`() = runTest {
        val f = FakeFetcher(feedUrl to feed("f1"))
        f.throwFor = setOf(manifest)
        val rig = Rig(f)
        val load = rig.loader.load(config(slicesOn())).getOrThrow()
        assertEquals(listOf("f1"), ids(load))
        assertEquals("fallback", load.tag.swr)
    }

    // ── Sports (section 4) ───────────────────────────────────────────────────

    private val sportsBase = "https://cache.sellwild.com/"
    private fun sportsRemote(template: String = SellwildLocalFeeds.SPORTS_TEMPLATE, extra: String = "") =
        JSONObject(
            """{"LOCALIZED_LISTINGS":{"baseUrl":"$sportsBase","urlTemplate":"$template","frequency":50$extra}}"""
        )

    private val sportsManifest = "${sportsBase}sports-slices/states/tx.json"
    private fun sportsSlice(id: String) = "${sportsBase}sports-slices/s/$id.json"

    @Test
    fun `sports slice inserted beside the feed, each once`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2", "3"),
            sportsManifest to """{"v":1,"lane":"sports","state":"TX","slices":["sports-tx-1"]}""",
            sportsSlice("sports-tx-1") to feed("a", "2"),
        )
        val rig = Rig(f, readerId = uid, state = "US-TX")
        val load = rig.loader.load(config(sportsRemote())).getOrThrow()
        assertEquals(listOf("1", "a", "2", "3"), ids(load))
        assertEquals(SellwildLocalTag(SellwildLocalKind.LOCAL, "sports-tx-1"), load.localTagOf(load.listings[1]))
        assertNull(load.localTagOf(load.listings[0]))
        assertEquals(mapOf(SellwildLocalKind.LOCAL to "ok"), load.sliceReads)
        assertTrue(f.calls.filter { it.url.contains("sports-slices") }.all { it.timeoutMs == 1000L })
        rig.steps.noteSeen(load.stepFileOf(load.listings[1])!!)
        assertEquals("1", rig.store.map["_sw_slice_step:sports:tx"])
    }

    @Test
    fun `no sports manifest reads the numbered file at the reader's place`() = runTest {
        // sliceStart(100, uid) is 83: file 84.
        val numbered = "${sportsBase}sports-img-data-sm-tx-84.json"
        val f = FakeFetcher(feedUrl to feed("1", "2"), numbered to feed("n1"))
        val rig = Rig(f, readerId = uid, state = "TX")
        val load = rig.loader.load(config(sportsRemote())).getOrThrow()
        assertEquals(listOf("1", "n1", "2"), ids(load))
        assertEquals("tx-84", load.localTagOf(load.listings[1])?.file)
        assertEquals("m404", load.sliceReads[SellwildLocalKind.LOCAL])
        assertTrue(rig.sink.sent.isEmpty())
    }

    @Test
    fun `a numbered file that fails is tried once more fresh, a 404 is not (spec 8_1)`() = runTest {
        val numbered = "${sportsBase}sports-img-data-sm-tx-84.json"
        for (first in listOf<Any>(503, SellwildFetch.Network(), SellwildFetch.Timeout, "cut off")) {
            val f = FakeFetcher(feedUrl to feed("1", "2"), numbered to listOf(first, feed("n1")))
            val rig = Rig(f, readerId = uid, state = "TX")
            assertEquals(listOf("1", "n1", "2"), ids(rig.loader.load(config(sportsRemote())).getOrThrow()))
            assertEquals(listOf(false, true), f.calls.filter { it.url == numbered }.map { it.noCache })
            assertTrue(rig.sink.sent.none { it.action?.startsWith("localized.fetch") == true })
        }
        val f = FakeFetcher(feedUrl to feed("1", "2"), numbered to listOf(404, feed("n1")))
        Rig(f, readerId = uid, state = "TX").loader.load(config(sportsRemote())).getOrThrow()
        assertEquals(1, f.asked(numbered))
    }

    @Test
    fun `a broken numbered or state file is reported, a missing or slow one is not (spec 9)`() = runTest {
        val numbered = "${sportsBase}sports-img-data-sm-tx-84.json"
        val state = "${sportsBase}sports-img-data-sm-tx.json"
        suspend fun sent(n: Any, st: Any): ListSink {
            val rig = Rig(
                FakeFetcher(feedUrl to feed("1", "2"), numbered to n, state to st),
                readerId = uid,
                state = "TX"
            )
            assertEquals(listOf("1", "2"), ids(rig.loader.load(config(sportsRemote())).getOrThrow()))
            return rig.sink
        }
        val http = sent(500, 404)
        assertEquals("500", http.failures("localized.fetch.http").single().attributes["httpStatus"])
        assertEquals(
            "sports-img-data-sm-tx-84.json",
            http.failures("localized.fetch.http").single().attributes["ctx.file"]
        )
        assertEquals(1, sent("nope", 403).failures("localized.fetch.parse").size)
        assertEquals(1, sent(SellwildFetch.Network(), 404).failures("localized.fetch.network").size)
        assertEquals(1, sent("""{"result":{}}""", 404).failures("localized.parse.invalid").size)
        assertTrue(sent(SellwildFetch.Timeout, 404).sent.none { it.action?.startsWith("localized.fetch") == true })
    }

    @Test
    fun `an empty numbered file falls back to the state file`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2"),
            sportsManifest to """{"v":1,"lane":"sports","state":"tx","slices":["sports-tx-1"]}""",
            sportsSlice("sports-tx-1") to """{"result":{"rs":[]}}""",
            "${sportsBase}sports-img-data-sm-tx-84.json" to feed(),
            "${sportsBase}sports-img-data-sm-tx.json" to feed("s1"),
        )
        val load = Rig(f, readerId = uid, state = "TX").loader.load(config(sportsRemote())).getOrThrow()
        assertEquals(listOf("1", "s1", "2"), ids(load))
        assertEquals("tx", load.localTagOf(load.listings[1])?.file)
        assertEquals("sempty", load.sliceReads[SellwildLocalKind.LOCAL])
    }

    @Test
    fun `a broken sports manifest is reported, a missing one is not`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1"), sportsManifest to 500)
        val rig = Rig(f, readerId = uid, state = "TX")
        val load = rig.loader.load(config(sportsRemote())).getOrThrow()
        assertEquals("m5xx", load.sliceReads[SellwildLocalKind.LOCAL])
        val sent = rig.sink.failures("localized.slice.http").single()
        assertEquals("500", sent.attributes["httpStatus"])
        assertEquals("manifest", sent.attributes["ctx.stage"])
        assertEquals("local", sent.attributes["ctx.kind"])
        val bad = Rig(FakeFetcher(feedUrl to feed("1"), sportsManifest to "nope"), readerId = uid, state = "TX")
        bad.loader.load(config(sportsRemote()))
        assertEquals(1, bad.sink.failures("localized.slice.parse").size)
    }

    @Test
    fun `a sports slice that throws is reported, noted x, and the state file shown`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1", "2"), "${sportsBase}sports-img-data-sm-tx.json" to feed("s1"))
        f.throwFor = setOf(sportsManifest)
        val rig = Rig(f, readerId = uid, state = "TX")
        val load = rig.loader.load(config(sportsRemote())).getOrThrow()
        assertEquals(listOf("1", "s1", "2"), ids(load))
        assertEquals("x", load.sliceReads[SellwildLocalKind.LOCAL])
        assertEquals(1, rig.sink.failures("localized.slice.exception").size)
    }

    @Test
    fun `another localized file is read as before, numbered when the config sets slices`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2"),
            "${sportsBase}other-tx.json" to feed("o1"),
            // rotationSlice(4, uid, 0) is fnv1a32("slices:" + uid) % 4 + 1.
            "${sportsBase}other-tx-3.json" to feed("o3"),
        )
        val plain = Rig(
            f,
            readerId = uid,
            state = "TX"
        ).loader.load(config(sportsRemote("other-{state}.json"))).getOrThrow()
        assertEquals(listOf("1", "o1", "2"), ids(plain))
        assertTrue(plain.sliceReads.isEmpty())
        val numbered = Rig(
            f,
            readerId = uid,
            state = "TX"
        ).loader.load(config(sportsRemote("other-{state}.json", ""","slices":4"""))).getOrThrow()
        assertEquals(SellwildLocalFeeds.rotationSlice(4, uid, 0) { 0.0 }, 3)
        assertEquals(listOf("1", "o3", "2"), ids(numbered))
        assertEquals("tx-3", numbered.localTagOf(numbered.listings[1])?.file)
    }

    @Test
    fun `no state or no frequency reads no localized file`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1"))
        Rig(f, readerId = uid, state = null).loader.load(config(sportsRemote()))
        Rig(
            f,
            readerId = uid,
            state = "TX"
        ).loader.load(
            config(
                JSONObject(
                    """{"LOCALIZED_LISTINGS":{"baseUrl":"$sportsBase","urlTemplate":"x-{state}.json","frequency":0}}"""
                )
            )
        )
        assertEquals(setOf(feedUrl), f.calls.map { it.url }.toSet())
    }

    // ── Cars (section 3) ─────────────────────────────────────────────────────

    private val lanes = JSONObject("""{"LOCAL_CAR_LANES":[{"lane":"examplecars","percent":50}]}""")
    private val carManifest = "https://cache.sellwild.com/vehicles/examplecars/states/tx.json"
    private fun carSlice(id: String) = "https://cache.sellwild.com/vehicles/examplecars/s/$id.json"
    private fun carFile(n: Int) = "https://cache.sellwild.com/vehicles/examplecars/vehicles-img-data-sm-tx-$n.json"
    private val place: (String) -> String = { ""","locationText":" Austin, TX """ + "\"" }

    @Test
    fun `cars from the slice at the reader's place, inserted every Nth, with extras for house cards`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2", "3"),
            carManifest to """{"v":1,"lane":"examplecars","state":"tx","slices":""" +
                """["examplecars-tx-a","examplecars-tx-b","examplecars-tx-c","examplecars-tx-d"]}""",
            carSlice("examplecars-tx-a") to feed("c1", "c2", extra = place),
            carSlice("examplecars-tx-b") to feed("c3"),
            carSlice("examplecars-tx-c") to 404,
            // rotationSlice(80, uid, 0) + 2 is the extra c's numbered file.
        )
        val rig = Rig(f, readerId = null, state = "TX", rng = 0.0)
        val load = rig.loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "c1", "2", "c2", "3"), ids(load))
        assertEquals("Austin, TX", load.listings[1].locationText)
        assertEquals(SellwildLocalTag(SellwildLocalKind.CARS, "examplecars-tx-a"), load.localTagOf(load.listings[1]))
        assertEquals("ok", load.sliceReads[SellwildLocalKind.CARS])
        assertTrue(load.hasCarLanes)
        // The extra files are fetched only when asked.
        assertEquals(0, f.asked(carSlice("examplecars-tx-b")))
        val extras = load.moreCars!!()
        assertEquals(listOf("c3"), extras.map { it.id })
        assertEquals("examplecars-tx-b", load.localTagOf(extras[0])?.file)
        assertEquals(1, f.asked(carManifest))
    }

    @Test
    fun `no car manifest reads this hour's numbered file`() = runTest {
        val n = SellwildLocalFeeds.rotationSlice(80, uid, 0) { 0.0 }!!
        val f = FakeFetcher(feedUrl to feed("1", "2"), carFile(n) to feed("c1"))
        val rig = Rig(f, readerId = uid, state = "tx")
        val load = rig.loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "c1", "2"), ids(load))
        assertEquals("examplecars-tx-$n", load.localTagOf(load.listings[1])?.file)
        assertEquals("m404", load.sliceReads[SellwildLocalKind.CARS])
        // The extras are the next numbered files.
        f.set(carFile(n % 80 + 1), feed("e1"))
        assertEquals(listOf("e1"), load.moreCars!!().map { it.id })
    }

    @Test
    fun `cars and sports together - sports first, then cars`() = runTest {
        val n = SellwildLocalFeeds.rotationSlice(80, uid, 0) { 0.0 }!!
        val f = FakeFetcher(
            feedUrl to feed("1", "2", "3"),
            "${sportsBase}sports-img-data-sm-tx-84.json" to feed("s1"),
            carFile(n) to feed("c1"),
        )
        val load = Rig(
            f,
            readerId = uid,
            state = "TX"
        ).loader.load(
            config(JSONObject(sportsRemote().toString()).put("LOCAL_CAR_LANES", lanes.get("LOCAL_CAR_LANES")))
        ).getOrThrow()
        // Sports at every 2nd place: 1 s1 2 3; then the cars at every 2nd place of that.
        assertEquals(listOf("1", "c1", "s1", "2", "3"), ids(load))
    }

    @Test
    fun `no state, no lane, or a dead car file leaves the feed as it is`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1", "2"))
        val noState = Rig(f, readerId = uid, state = null).loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "2"), ids(noState))
        assertFalse(noState.sliceReads.containsKey(SellwildLocalKind.CARS))
        val noLane = Rig(f, readerId = uid, state = "TX").loader.load(config()).getOrThrow()
        assertNull(noLane.moreCars)
        val dead = Rig(f, readerId = uid, state = "TX").loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "2"), ids(dead))
        assertEquals("m404", dead.sliceReads[SellwildLocalKind.CARS])
    }

    @Test
    fun `a car slice that throws is reported and falls back`() = runTest {
        val n = SellwildLocalFeeds.rotationSlice(80, uid, 0) { 0.0 }!!
        val f = FakeFetcher(feedUrl to feed("1", "2"), carFile(n) to feed("c1"))
        f.throwFor = setOf(carManifest)
        val rig = Rig(f, readerId = uid, state = "TX")
        val load = rig.loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "c1", "2"), ids(load))
        assertEquals("x", load.sliceReads[SellwildLocalKind.CARS])
        assertEquals(1, rig.sink.failures("localized.slice.exception").size)
        // The extras swallow the throw too.
        assertEquals(emptyList<SellwildListing>(), load.moreCars!!())
    }

    @Test
    fun `everyNth for a fraction of a percent`() {
        assertEquals(8, SellwildFeedLoader.everyNth(12.5))
        assertEquals(0, SellwildFeedLoader.everyNth(Double.NaN))
    }

    @Test
    fun `parser keeps a trimmed locationText and skips non-object listings`() {
        val r = ListingsParser.parse(
            """{"rs":[{"id":5,"locationText":"  "},"x",{"id":"6","locationText":"Dublin, OH"}]}"""
        )
        assertEquals(listOf("5", "6"), r.listings.map { it.id })
        assertNull(r.listings[0].locationText)
        assertEquals("Dublin, OH", r.listings[1].locationText)
        assertNull(ListingsParser.parseOrNull("[]"))
        assertEquals(0, ListingsParser.listings(JSONArray()).size)
    }

    // ── The guards past the main paths ───────────────────────────────────────

    @Test
    fun `local tags need a file, and slices and steps need an id`() {
        val tags = SellwildLocalTags()
        val l = SellwildListing(id = "", status = "1", title = "t")
        tags.tag(listOf(l), SellwildLocalKind.CARS, null)
        tags.tag(null, SellwildLocalKind.CARS, "f")
        assertNull(tags.of(l))
        val load = SellwildFeedLoad(
            listOf(l),
            feedUrl,
            SellwildFeedTag.base(""),
            tags,
            mapOf("" to "s-a1"),
            emptyMap(),
            false,
            null,
        )
        assertNull(load.sliceOf(l))
        assertNull(load.stepFileOf(l))
        assertNull(SellwildFeedLoader.idOf(l))
    }

    @Test
    fun `slice listings with no id are kept, and a manifest rv that is not text is not used`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("f1"),
            manifest to """{"rv":5,"slices":["s-a1","s-b2"]}""",
            slice("s-a1") to """{"result":{"rs":[{"title":"no id"},{"id":"1","title":"one"}],"config":{"rv":"r3"}}}""",
            slice("s-b2") to """{"result":{}}""",
        )
        val load = Rig(f, rng = 0.0).loader.load(config(slicesOn(2))).getOrThrow()
        assertEquals(listOf("", "1"), ids(load))
        assertEquals("r3", load.tag.swv)
        assertEquals(mapOf("1" to "s-a1"), load.sliceOfListing)
    }

    @Test
    fun `a sports manifest of another version, a slice that misses or has no listings, and a top-level rs`() = runTest {
        val numbered = "${sportsBase}sports-img-data-sm-tx-84.json"
        suspend fun read(vararg routes: Pair<String, Any>): Pair<SellwildFeedLoad, ListSink> {
            val rig = Rig(FakeFetcher(feedUrl to feed("1", "2"), *routes), readerId = uid, state = "TX")
            return rig.loader.load(config(sportsRemote())).getOrThrow() to rig.sink
        }
        val manifestOk = sportsManifest to """{"v":1,"lane":"sports","state":"tx","slices":["sports-tx-1"]}"""
        assertEquals("mnone", read(sportsManifest to """{"v":2}""").first.sliceReads[SellwildLocalKind.LOCAL])
        assertEquals(
            "s404",
            read(manifestOk, sportsSlice("sports-tx-1") to 404).first.sliceReads[SellwildLocalKind.LOCAL]
        )
        val (broken, sink) = read(manifestOk, sportsSlice("sports-tx-1") to 500)
        assertEquals("s5xx", broken.sliceReads[SellwildLocalKind.LOCAL])
        assertEquals("file", sink.failures("localized.slice.http").single().attributes["ctx.stage"])
        assertEquals(
            "sempty",
            read(manifestOk, sportsSlice("sports-tx-1") to "{}").first.sliceReads[SellwildLocalKind.LOCAL]
        )
        assertEquals(
            "sempty",
            read(
                manifestOk,
                sportsSlice("sports-tx-1") to """{"result":{}}"""
            ).first.sliceReads[SellwildLocalKind.LOCAL],
        )
        assertEquals(
            "sempty",
            read(manifestOk, sportsSlice("sports-tx-1") to "[1]").first.sliceReads[SellwildLocalKind.LOCAL]
        )
        val (topLevel, quiet) = read(numbered to """{"rs":[{"id":"n1","title":"n"}]}""")
        assertEquals(listOf("1", "n1", "2"), ids(topLevel))
        assertTrue(quiet.failures("localized.parse.invalid").isEmpty())
    }

    @Test
    fun `a state with no manifest URL reads the numbered file`() = runTest {
        val integration = SellwildLocalizedListings.Integration(
            null,
            sportsBase,
            SellwildLocalFeeds.SPORTS_TEMPLATE,
            50,
            null
        )
        val f = FakeFetcher(feedUrl to feed("1"), "${sportsBase}sports-img-data-sm-texas-84.json" to feed("n1"))
        val rig = Rig(f, readerId = uid, state = "TX")
        val file = rig.loader.stateSide(integration, "texas")
        assertEquals(listOf("n1"), file.list?.map { it.id })
        assertTrue(f.calls.none { it.url.contains("sports-slices") })
    }

    @Test
    fun `a fallback file that throws too is reported, and the state shows nothing`() = runTest {
        val state = "${sportsBase}sports-img-data-sm-tx.json"
        val f = FakeFetcher(feedUrl to feed("1", "2"))
        f.throwFor = setOf(sportsManifest, state)
        val rig = Rig(f, readerId = uid, state = "TX")
        val load = rig.loader.load(config(sportsRemote())).getOrThrow()
        assertEquals(listOf("1", "2"), ids(load))
        assertEquals(1, rig.sink.failures("localized.fetch.exception").size)
        // Another integration's file that throws is reported the same way.
        val other = FakeFetcher(feedUrl to feed("1"))
        other.throwFor = setOf("${sportsBase}other-tx.json")
        val otherRig = Rig(other, readerId = uid, state = "TX")
        otherRig.loader.load(config(sportsRemote("other-{state}.json"))).getOrThrow()
        assertEquals(1, otherRig.sink.failures("localized.fetch.exception").size)
    }

    @Test
    fun `a cancelled load is not reported as a slice that threw`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1"))
        f.hangFor = setOf(sportsManifest)
        val rig = Rig(f, readerId = uid, state = "TX")
        val job = launch { rig.loader.load(config(sportsRemote())) }
        testScheduler.advanceUntilIdle()
        job.cancel()
        job.join()
        assertTrue(job.isCancelled)
        assertTrue(rig.sink.failures("localized.slice.exception").isEmpty())
        assertTrue(rig.sink.failures("localized.fetch.exception").isEmpty())
    }

    @Test
    fun `cars with one file have no numbered file to fall back to`() = runTest {
        val cars = SellwildLocalCars("examplecars", "https://cache.sellwild.com/", "x-{state}.json", 50.0, 1)
        val rig = Rig(FakeFetcher(feedUrl to feed("1")), readerId = uid, state = "TX")
        val side = rig.loader.carSide(cars, "tx")
        assertNull(side.first().list)
        assertEquals(emptyList<SellwildListing>(), side.more().flatMap { it.list.orEmpty() })
    }

    @Test
    fun `the default rng picks a lane with no reader id`() = runTest {
        val loader = SellwildFeedLoader(
            fetcher = FakeFetcher(feedUrl to feed("1")),
            steps = SellwildSliceSteps(MapStore()),
            readerId = null,
            geoState = { null },
            delayMs = {},
        )
        val two = JSONObject("""{"LOCAL_CAR_LANES":[{"lane":"a","percent":50},{"lane":"b","percent":50}]}""")
        assertTrue(loader.load(config(two)).getOrThrow().hasCarLanes)
    }

    /** [ids] as a state manifest of [lane], each id starting with [prefix]. */
    private fun stateManifest(lane: String, prefix: String, ids: List<String>) =
        """{"v":1,"lane":"$lane","state":"tx","slices":${JSONArray(ids.map { prefix + it })}}"""

    @Test
    fun `feed, car and sports slices follow each load's list, its order and its length`() = runTest {
        // The reader starts at 0 of 3 and of 1, at 1 of 2. Each row: the list, slices seen, the slice shown.
        val rows = listOf(
            Triple(listOf("a1", "b2", "c3"), 0, "a1"),
            Triple(listOf("c3", "a1", "b2"), 0, "c3"),
            Triple(listOf("b2", "a1"), 0, "a1"),
            Triple(listOf("z9"), 0, "z9"),
            Triple(listOf("b2", "a1"), 1, "b2"),
            Triple(listOf("z9"), 250, "z9"),
        )
        val remote = sportsRemote().put("SLICES", true).put("LOCAL_CAR_LANES", lanes.getJSONArray("LOCAL_CAR_LANES"))
        val store = MapStore()
        for ((list, step, want) in rows) {
            for (key in listOf("slices:examplepub", "examplecars:tx", "sports:tx")) {
                store.putString("_sw_slice_step:$key", step.toString())
            }
            val f = FakeFetcher(
                feedUrl to feed("1"),
                manifest to """{"slices":${JSONArray(list.map { "s-$it" })}}""",
                carManifest to stateManifest("examplecars", "car-", list),
                sportsManifest to stateManifest("sports", "sport-", list),
                slice("s-$want") to feed("10", "11", "12", "13"),
                carSlice("car-$want") to feed("c1"),
                sportsSlice("sport-$want") to feed("p1"),
            )
            val load = Rig(f, store = store, readerId = uid, state = "TX").loader.load(config(remote)).getOrThrow()
            assertEquals("$list after $step", "s-$want", load.tag.swr)
            assertEquals(
                "$list after $step",
                mapOf(SellwildLocalKind.CARS to "ok", SellwildLocalKind.LOCAL to "ok"),
                load.sliceReads
            )
        }
    }
}
