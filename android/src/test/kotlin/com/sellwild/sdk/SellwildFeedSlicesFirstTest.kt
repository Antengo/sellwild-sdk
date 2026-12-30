package com.sellwild.sdk

import com.sellwild.sdk.FeedLoaderFixture.Rig
import com.sellwild.sdk.FeedLoaderFixture.config
import com.sellwild.sdk.FeedLoaderFixture.feed
import com.sellwild.sdk.FeedLoaderFixture.feedUrl
import com.sellwild.sdk.FeedLoaderFixture.ids
import com.sellwild.sdk.FeedLoaderFixture.lanes
import com.sellwild.sdk.FeedLoaderFixture.manifest
import com.sellwild.sdk.FeedLoaderFixture.slice
import com.sellwild.sdk.FeedLoaderFixture.slicesManifest
import com.sellwild.sdk.FeedLoaderFixture.slicesOn
import com.sellwild.sdk.FeedLoaderFixture.uid
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The slices come first, and the listings feed only backs them up (spec/FEED-PARITY.md 2.7, 2.8 and 8.3). */
@OptIn(ExperimentalCoroutinesApi::class)
class SellwildFeedSlicesFirstTest {

    @After
    fun forgetTheRoll() = SellwildFeedSlices.resetForTests()

    /** What a load drew and when, in virtual time from its start. */
    private inner class Load(private val test: TestScope, val f: FakeFetcher, remote: JSONObject = slicesOn()) {
        val drawn = mutableListOf<String>()
        val rig = Rig(f, readerId = uid, clock = test.testScheduler)
        private val draws = object : SellwildFeedDraws {
            override suspend fun adsAlone() {
                drawn += "ads@${test.testScheduler.currentTime}"
            }

            override suspend fun feed(feed: SellwildFeedLoad) {
                drawn += "${ids(feed).joinToString(",")}@${test.testScheduler.currentTime}"
            }
        }
        val job: Deferred<Result<SellwildFeedLoad>> = test.async { rig.loader.load(config(remote), draws) }

        suspend fun tag() = job.await().getOrThrow().tag
        fun missing() = rig.sink.failures("feed.slice.missing")
    }

    /** The feed `f1`, the slice `1`, and how long each of the three files takes. */
    private fun files(manifestMs: Long = 0, sliceMs: Long = 0, feedMs: Long = 0) =
        FakeFetcher(feedUrl to feed("f1"), manifest to slicesManifest, slice("s-a1") to feed("1")).apply {
            takes[manifest] = manifestMs
            takes[slice("s-a1")] = sliceMs
            takes[feedUrl] = feedMs
        }

    // ── 1500 ms: the listings feed is asked for ──────────────────────────────

    @Test
    fun `slices in before 1500 ms are shown and the listings feed is never asked for`() = runTest {
        val load = Load(this, files(manifestMs = 700, sliceMs = 799))
        assertEquals("s-a1", load.tag().swr)
        assertEquals(listOf("1@1499"), load.drawn)
        assertEquals(0, load.f.asked(feedUrl))
        assertTrue(load.rig.sink.sent.isEmpty())
    }

    @Test
    fun `at 1500 ms with no slice the ads go up and the feed is asked for, once, and is not shown yet`() = runTest {
        val load = Load(this, files(manifestMs = 700, sliceMs = 1500, feedMs = 100))
        testScheduler.advanceTimeBy(1500)
        assertEquals(0, load.f.asked(feedUrl))
        testScheduler.runCurrent()
        assertEquals(1, load.f.asked(feedUrl))
        assertEquals(listOf("ads@1500"), load.drawn)

        assertEquals("the feed was in at 1600, the slice at 2200", "s-a1", load.tag().swr)
        assertEquals(listOf("ads@1500", "1@2200"), load.drawn)
        assertEquals(1, load.f.asked(feedUrl))
        assertTrue(load.missing().isEmpty())
    }

    // ── 3000 ms: the feed is shown ───────────────────────────────────────────

    @Test
    fun `slices at 2999 ms still win, and at 3001 ms the feed was shown and they are dropped`() = runTest {
        val wins = Load(this, files(sliceMs = 2999, feedMs = 100))
        assertEquals("s-a1", wins.tag().swr)
        assertEquals("1@2999", wins.drawn.last())

        val start = testScheduler.currentTime
        val late = Load(this, files(sliceMs = 3001, feedMs = 100))
        val tag = late.tag()
        assertEquals("f1@${start + 3000}", late.drawn.last())
        assertEquals(SellwildFeedTag("slices", "fallback", "timeout", "examplepub"), tag)
        assertEquals("a slow slice is only counted", emptyList<ListSink.Sent>(), late.missing())
        assertEquals("the slice is no longer waited for", listOf(slice("s-a1")), late.f.dropped)
    }

    @Test
    fun `after 3000 ms whichever comes first is shown and the other dropped`() = runTest {
        val feedFirst = Load(this, files(sliceMs = 9000, feedMs = 2500))
        assertEquals("timeout", feedFirst.tag().swv)
        assertEquals("f1@4000", feedFirst.drawn.last())
        assertEquals(listOf(slice("s-a1")), feedFirst.f.dropped)

        val start = testScheduler.currentTime
        val sliceFirst = Load(this, files(sliceMs = 3500, feedMs = 9000))
        assertEquals("s-a1", sliceFirst.tag().swr)
        assertEquals("1@${start + 3500}", sliceFirst.drawn.last())
        assertEquals(listOf(feedUrl), sliceFirst.f.dropped)
        assertTrue("a feed that was dropped says nothing", sliceFirst.rig.sink.sent.isEmpty())
    }

    @Test
    fun `a listings feed that failed is no reason to stop waiting for the slices`() = runTest {
        val f = files(sliceMs = 9000).apply { set(feedUrl, 404) }
        val load = Load(this, f)
        assertEquals("s-a1", load.tag().swr)
        assertEquals(listOf("ads@1500", "1@9000"), load.drawn)
        assertEquals(1, load.rig.sink.failures("listings.fetch.http").size)
    }

    // ── A miss ───────────────────────────────────────────────────────────────

    @Test
    fun `a miss asks for the feed and puts the ads up at once, and the feed is shown when it is in`() = runTest {
        val f = files(manifestMs = 200, feedMs = 300).apply { set(manifest, 500) }
        val load = Load(this, f)
        assertEquals(SellwildFeedTag("slices", "fallback", "manifest", "examplepub"), load.tag())
        assertEquals(listOf("ads@200", "f1@500"), load.drawn)
        val sent = load.missing().single().attributes
        assertEquals("manifest", sent["ctx.reason"])
        assertEquals("200", sent["ctx.ms"])
        assertEquals("500", sent["httpStatus"])
    }

    @Test
    fun `a listings feed that backs the slices up is tried again too`() = runTest {
        val f = files().apply {
            set(manifest, 500)
            set(feedUrl, listOf(503, feed("f1")))
        }
        val load = Load(this, f)
        assertEquals(SellwildFeedTag("slices", "fallback", "manifest", "examplepub"), load.tag())
        assertEquals("the ads went up once, with the miss", listOf("ads@0", "f1@1000"), load.drawn)
        assertEquals(2, f.asked(feedUrl))
    }

    @Test
    fun `a miss after 1500 ms shows the feed that was asked for meanwhile`() = runTest {
        val f = files(sliceMs = 2000, feedMs = 100).apply { set(slice("s-a1"), 500) }
        val load = Load(this, f)
        assertEquals("fetch", load.tag().swv)
        assertEquals(listOf("ads@1500", "f1@2000"), load.drawn)
        assertEquals(1, f.asked(feedUrl))
        assertEquals("2000", load.missing().single().attributes["ctx.ms"])
    }

    @Test
    fun `slices that miss and a feed that fails are an error, each reported once`() = runTest {
        val load = Load(this, FakeFetcher(manifest to 404, feedUrl to 404))
        assertTrue(load.job.await().isFailure)
        assertEquals(listOf("ads@0"), load.drawn)
        assertEquals(1, load.missing().size)
        assertEquals(1, load.rig.sink.failures("listings.fetch.http").size)
    }

    // ── The one retry (2.8) ──────────────────────────────────────────────────

    @Test
    fun `no answer or a cut-off body is asked once more at once, past any cache`() = runTest {
        val cut = SellwildFetch.Network(java.io.EOFException("cut off"))
        val f = files().apply {
            set(manifest, listOf(cut, slicesManifest))
            set(slice("s-a1"), listOf(cut, feed("1")))
        }
        val load = Load(this, f)
        assertEquals("s-a1", load.tag().swr)
        assertEquals("no wait before it", listOf("1@0"), load.drawn)
        for (url in listOf(manifest, slice("s-a1"))) {
            assertEquals(url, listOf(false, true), f.calls.filter { it.url == url }.map { it.noCache })
        }
        assertTrue(load.missing().isEmpty())

        val dead = files().apply { set(manifest, cut) }
        assertEquals("manifest", Load(this, dead).tag().swv)
        assertEquals("one retry", 2, dead.asked(manifest))
    }

    @Test
    fun `an HTTP error, bad JSON and a timeout are settled`() = runTest {
        for (answer in listOf<Any>(500, 404, "cut {", SellwildFetch.Timeout)) {
            val f = files().apply { set(manifest, listOf(answer, slicesManifest)) }
            assertEquals("$answer", "manifest", Load(this, f).tag().swv)
            assertEquals("$answer", 1, f.asked(manifest))
        }
    }

    @Test
    fun `a failure report holds none of the listing text`() = runTest {
        val f = files().apply { set(slice("s-a1"), """{"result":{"rs":[{"title":"A secret title" oops""") }
        val load = Load(this, f)
        assertEquals("fetch", load.tag().swv)
        assertFalse(load.missing().single().attributes.toString().contains("secret"))
        val broken = Load(
            this,
            FakeFetcher(feedUrl to """{"result":{"rs":[{"title":"A secret title" oops"""),
            JSONObject()
        )
        assertTrue(broken.job.await().isFailure)
        assertFalse(broken.rig.sink.sent.toString().contains("secret"))
    }

    // ── The extra slices ─────────────────────────────────────────────────────

    private fun three(secondMs: Long, thirdMs: Long, firstMs: Long = 0) = FakeFetcher(
        feedUrl to feed("f1"),
        manifest to """{"slices":["s-c3"]}""",
    ).apply {
        // The reader starts at the first of one, and at the third of three.
        set(manifest, """{"slices":["s-b2","s-c3","s-a1"]}""")
        for ((id, ms) in listOf("s-a1" to firstMs, "s-b2" to secondMs, "s-c3" to thirdMs)) {
            set(slice(id), feed("$id-1", "$id-2"))
            takes[slice(id)] = ms
        }
    }

    /** The slices in the order the reader reads them. */
    private fun order() = SellwildFeedSlices.stepSlices(
        listOf("s-b2", "s-c3", "s-a1"),
        SellwildFeedSlices.sliceStart(3, uid) { 0.0 },
        0,
        3,
    )

    @Test
    fun `an extra slice has what is left of 3000 ms, and is then left out`() = runTest {
        val (first, second, third) = order()
        val f = three(0, 0).apply {
            takes[slice(first)] = 1000
            takes[slice(second)] = 2999
            takes[slice(third)] = 3001
        }
        val load = Load(this, f, slicesOn(3))
        assertEquals(first, load.tag().swr)
        assertEquals("one of each in turn", listOf("$first-1,$second-1,$first-2,$second-2@3000"), load.drawn)
        assertEquals(listOf(slice(third)), f.dropped)
        assertEquals("the first slice was in before 1500 ms", 0, f.asked(feedUrl))
        assertTrue(load.rig.sink.sent.isEmpty())
    }

    @Test
    fun `slices that are all in are shown at once, an extra one that failed left out`() = runTest {
        val (first, second, third) = order()
        val f = three(0, 0).apply {
            takes[slice(first)] = 100
            takes[slice(second)] = 400
            set(slice(third), 500)
        }
        val load = Load(this, f, slicesOn(3))
        load.job.await()
        assertEquals(listOf("$first-1,$second-1,$first-2,$second-2@400"), load.drawn)
        assertTrue("an extra slice that fails is not reported", load.rig.sink.sent.isEmpty())
    }

    @Test
    fun `a first slice after 3000 ms does not wait for the extra ones`() = runTest {
        val (first, second, third) = order()
        val f = three(0, 0).apply {
            set(feedUrl, 404)
            takes[slice(first)] = 4000
            takes[slice(second)] = 5000
            takes[slice(third)] = 3500
        }
        val load = Load(this, f, slicesOn(3))
        load.job.await()
        assertEquals("$first-1,$third-1,$first-2,$third-2@4000", load.drawn.last())
    }

    // ── A load that is over ──────────────────────────────────────────────────

    @Test
    fun `a load that is replaced drops its requests and reports nothing`() = runTest {
        for (at in listOf(500L, 1600L)) {
            val f = files(sliceMs = 9000, feedMs = 9000).apply { set(slice("s-a1"), 500) }
            val load = Load(this, f)
            testScheduler.advanceTimeBy(at)
            load.job.cancel()
            testScheduler.advanceUntilIdle()
            assertEquals(if (at > 1500) setOf(slice("s-a1"), feedUrl) else setOf(slice("s-a1")), f.dropped.toSet())
            assertTrue(load.rig.sink.sent.isEmpty())
            assertTrue("nothing is drawn after it", load.drawn.all { it.startsWith("ads@") })
        }
    }

    // ── Where the reader is (2.3 and 3.3) ────────────────────────────────────

    @Test
    fun `the manifest's reply says where the reader is, for the feed may not be asked for`() = runTest {
        val f = files().apply {
            set(manifest, SellwildFetch.Body(slicesManifest, mapOf("cloudfront-viewer-country-region" to "TX")))
        }
        val remote = slicesOn().put("LOCAL_CAR_LANES", lanes.getJSONArray("LOCAL_CAR_LANES"))
        val load = Load(this, f, remote)
        load.job.await()
        assertEquals("TX", load.rig.headers.single()["cloudfront-viewer-country-region"])
        assertEquals(1, f.asked(FeedLoaderFixture.carManifest))
        assertEquals(0, f.asked(feedUrl))
    }

    // ── Who reads slices (2.1) ───────────────────────────────────────────────

    @Test
    fun `SLICES is on for any value that is not an off word`() = runTest {
        for (on in listOf<Any>("enabled", "on", "1", 1, true, "yes")) {
            assertEquals("$on", "slices", Load(this, files(), JSONObject().put("SLICES", on)).tag().swx)
        }
        for (off in listOf<Any>(" off ", "No", "", 0, false, "0", "FALSE", JSONObject.NULL)) {
            assertEquals("$off", "base", Load(this, files(), JSONObject().put("SLICES", off)).tag().swx)
        }
    }

    @Test
    fun `a reader outside SLICES_SHARE gets the normal feed, as with slices off`() = runTest {
        val load = Load(this, files(), slicesOn().put("SLICES_SHARE", 0))
        assertEquals(SellwildFeedTag.base(null), load.tag())
        assertEquals(listOf(feedUrl), load.f.calls.map { it.url })
        assertTrue(load.rig.sink.sent.isEmpty())
        assertEquals("slices", Load(this, files(), slicesOn().put("SLICES_SHARE", "100")).tag().swx)
    }

    @Test
    fun `a reader with no id stays on one side of SLICES_SHARE for the app's run`() = runTest {
        val remote = config(slicesOn().put("SLICES_SHARE", 50))
        suspend fun side(rng: Double) = Rig(files(), rng = rng).loader.load(remote).getOrThrow().tag.swx
        assertEquals("slices", side(0.49))
        assertEquals("the first load's number is kept", "slices", side(0.51))
        SellwildFeedSlices.resetForTests()
        assertEquals("base", side(0.51))
        assertEquals("base", side(0.49))
    }

    @Test
    fun `the partner code is read lower-case`() = runTest {
        val f = files()
        val load = Rig(f, readerId = uid).loader.load(config(slicesOn(), code = " ExamplePub ")).getOrThrow()
        assertEquals("examplepub", load.tag.swc)
        assertEquals(1, f.asked(manifest))
    }
}
