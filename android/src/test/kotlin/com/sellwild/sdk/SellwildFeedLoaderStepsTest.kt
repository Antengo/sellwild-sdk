package com.sellwild.sdk

import com.sellwild.sdk.FeedLoaderFixture.Rig
import com.sellwild.sdk.FeedLoaderFixture.carFile
import com.sellwild.sdk.FeedLoaderFixture.carLight
import com.sellwild.sdk.FeedLoaderFixture.carManifest
import com.sellwild.sdk.FeedLoaderFixture.carSlice
import com.sellwild.sdk.FeedLoaderFixture.config
import com.sellwild.sdk.FeedLoaderFixture.feed
import com.sellwild.sdk.FeedLoaderFixture.feedUrl
import com.sellwild.sdk.FeedLoaderFixture.ids
import com.sellwild.sdk.FeedLoaderFixture.lanes
import com.sellwild.sdk.FeedLoaderFixture.manifest
import com.sellwild.sdk.FeedLoaderFixture.slice
import com.sellwild.sdk.FeedLoaderFixture.slicesManifest
import com.sellwild.sdk.FeedLoaderFixture.sportsManifest
import com.sellwild.sdk.FeedLoaderFixture.sportsRemote
import com.sellwild.sdk.FeedLoaderFixture.sportsSlice
import com.sellwild.sdk.FeedLoaderFixture.uid
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The feed drawn in steps (spec/FEED-PARITY.md 8.3): what the loader hands over, and when. */
@OptIn(ExperimentalCoroutinesApi::class)
class SellwildFeedLoaderStepsTest {

    /** The draws of a load, in order, each with its time. */
    private class Drawn(private val test: TestScope) : SellwildFeedDraws {
        val steps = mutableListOf<String>()
        val feeds = mutableListOf<SellwildFeedLoad>()

        override suspend fun adsAlone() {
            steps += "ads@${test.testScheduler.currentTime}"
        }

        override suspend fun feed(feed: SellwildFeedLoad) {
            steps += "${ids(feed).joinToString(",")}@${test.testScheduler.currentTime}"
            feeds += feed
        }
    }

    private val hour = SellwildLocalFeeds.rotationSlice(80, uid, 0) { 0.0 }!!
    private fun carsAt(percent: Int) = JSONObject("""{"LOCAL_CAR_LANES":[{"lane":"examplecars","percent":$percent}]}""")
    private val sportsAndCars get() = sportsRemote().put("LOCAL_CAR_LANES", lanes.getJSONArray("LOCAL_CAR_LANES"))

    // ── The ads alone ────────────────────────────────────────────────────────

    @Test
    fun `the ads go up after the first miss, before the wait for the retry`() = runTest {
        val f = FakeFetcher(feedUrl to listOf(503, feed("1")))
        f.takes[feedUrl] = 200
        val drawn = Drawn(this)
        val load = Rig(f, readerId = uid).loader.load(config(), drawn).getOrThrow()
        assertEquals(listOf("ads@200", "1@1400"), drawn.steps)
        assertEquals(listOf("1"), ids(load))
        // A settled answer has no retry: its failure is the end of the load.
        val settled = Drawn(this)
        assertTrue(Rig(FakeFetcher(feedUrl to 404)).loader.load(config(), settled).isFailure)
        assertTrue(settled.steps.isEmpty())
    }

    @Test
    fun `the ads go up at 1500 ms when the feed is still out, and not a moment before`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1")).apply { takes[feedUrl] = 1499 }
        val inTime = Drawn(this)
        Rig(f).loader.load(config(), inTime).getOrThrow()
        assertEquals(listOf("1@1499"), inTime.steps)

        val start = testScheduler.currentTime
        f.takes[feedUrl] = 1501
        val late = Drawn(this)
        Rig(f).loader.load(config(), late).getOrThrow()
        assertEquals(listOf("ads@${start + 1500}", "1@${start + 1501}"), late.steps)

        // A miss after that puts nothing up again.
        val again = FakeFetcher(feedUrl to listOf(503, feed("1"))).apply { takes[feedUrl] = 1600 }
        val missed = Drawn(this)
        Rig(again).loader.load(config(), missed).getOrThrow()
        assertEquals(1, missed.steps.count { it.startsWith("ads@") })
    }

    // ── The base cards ───────────────────────────────────────────────────────

    @Test
    fun `the cards are drawn without waiting for sports and cars, both asked for already`() = runTest {
        val f = FakeFetcher(feedUrl to feed("1", "2", "3", rv = "d0"))
        f.hangFor = setOf(sportsManifest, carManifest)
        val drawn = Drawn(this)
        val load = async { Rig(f, readerId = uid, state = "TX").loader.load(config(sportsAndCars), drawn) }
        testScheduler.runCurrent()

        assertEquals(listOf("1,2,3@0"), drawn.steps)
        assertTrue(f.calls.map { it.url }.containsAll(f.hangFor))
        val first = drawn.feeds.single()
        assertEquals(SellwildFeedTag.base("d0"), first.tag)
        assertNull(first.sliceReads.of(SellwildLocalKind.CARS))
        assertTrue(first.hasCarLanes)

        val whole = load.await().getOrThrow()
        assertEquals("nothing came: the same cards", listOf("1", "2", "3"), ids(whole))
        assertEquals("the one wait", 2000L, testScheduler.currentTime)
        assertEquals("what was not waited for is dropped", f.hangFor, f.dropped.toSet())
    }

    @Test
    fun `an empty feed is drawn as it is`() = runTest {
        val drawn = Drawn(this)
        val load = Rig(FakeFetcher(feedUrl to feed()), state = "TX").loader.load(config(lanes), drawn).getOrThrow()
        assertEquals(listOf("@0"), drawn.steps)
        assertTrue(load.listings.isEmpty())
    }

    // ── One clock and one mix ────────────────────────────────────────────────

    @Test
    fun `a local file in at 1999 ms is mixed in, and one at 2001 ms is left out`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2", "3"),
            sportsManifest to """{"v":1,"lane":"sports","state":"tx","slices":["sports-a"]}""",
            sportsSlice("sports-a") to feed("s1"),
            carFile(hour) to feed("c1"),
        )
        f.takes[feedUrl] = 700
        f.takes[sportsManifest] = 999
        f.takes[sportsSlice("sports-a")] = 1000
        f.takes[carManifest] = 1000
        f.takes[carFile(hour)] = 1001
        val rig = Rig(f, readerId = uid, state = "TX")
        val load = rig.loader.load(config(sportsAndCars)).getOrThrow()
        assertEquals("the clock starts when the cards are in", 2700L, testScheduler.currentTime)
        assertEquals(listOf("1", "s1", "2", "3"), ids(load))
        assertEquals("ok", load.sliceReads.of(SellwildLocalKind.LOCAL))
        assertEquals("why there is no car is known all the same", "m404", load.sliceReads.of(SellwildLocalKind.CARS))
        assertEquals(listOf(carFile(hour)), f.dropped)
        assertTrue(rig.sink.sent.isEmpty())
    }

    @Test
    fun `the mix is made when the last file is in, sports first, then cars`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2", "3"),
            sportsManifest to """{"v":1,"lane":"sports","state":"tx","slices":["sports-a"]}""",
            sportsSlice("sports-a") to feed("s1"),
            carFile(hour) to feed("c1"),
        )
        f.takes[sportsSlice("sports-a")] = 900
        f.takes[carFile(hour)] = 300
        val load = Rig(f, readerId = uid, state = "TX").loader.load(config(sportsAndCars)).getOrThrow()
        assertEquals(900L, testScheduler.currentTime)
        assertEquals(
            "cars at every 2nd place of the feed with the sports in",
            listOf("1", "c1", "s1", "2", "3"),
            ids(load)
        )
    }

    // ── What the reader has seen stays (8.3.5) ───────────────────────────────

    private suspend fun mixed(percent: Int, count: Int, vararg cars: String): SellwildFeedLoad {
        val base = Array(count) { "${it + 1}" }
        val f = FakeFetcher(feedUrl to feed(*base), carFile(hour) to feed(*cars))
        return Rig(f, readerId = uid, state = "TX").loader.load(config(carsAt(percent))).getOrThrow()
    }

    @Test
    fun `with 3 cards seen, cars at every 5th place stay at every 5th place`() = runTest {
        val whole = mixed(percent = 20, count = 10, "c1", "c2", "c3")
        val want = listOf("1", "2", "3", "4", "c1", "5", "6", "7", "8", "c2", "9", "10")
        assertEquals(want, ids(whole))
        assertEquals(want, ids(whole.keeping(3)))
        assertEquals(
            "a car whose place was seen goes first below",
            listOf("1", "2", "3", "4", "5", "6", "c1", "7", "8", "c2", "9", "10"),
            ids(whole.keeping(6))
        )
    }

    @Test
    fun `the kept cards come out of the mixed list, and the rest follows in its order`() = runTest {
        val whole = mixed(percent = 50, count = 5, "c1", "c2", "c3")
        assertEquals(listOf("1", "c1", "2", "c2", "3", "c3", "4", "5"), ids(whole))
        val kept = whole.keeping(3)
        assertEquals(listOf("1", "2", "3", "c1", "c2", "c3", "4", "5"), ids(kept))
        assertEquals("examplecars-tx-$hour", kept.localTagOf(kept.listings[3])?.file)
        assertTrue(kept.moreCars === whole.moreCars)
        assertTrue("one load, one set of read codes", kept.sliceReads === whole.sliceReads)
        assertEquals("nothing seen: the whole load as it is", ids(whole), ids(whole.keeping(0)))
        assertEquals(listOf("1", "2", "3", "4", "5", "c1", "c2", "c3"), ids(whole.keeping(9)))
    }

    @Test
    fun `an id comes once, and a listing with no id that was seen is not put in again`() = runTest {
        val f = FakeFetcher(
            feedUrl to """{"rs":[{"title":"no id"},{"id":"1","title":"one"},{"title":"nor this"},{"id":"1"}]}""",
            carFile(hour) to feed("c1"),
        )
        val whole = Rig(f, readerId = uid, state = "TX").loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("no id", "one", "Item c1", "nor this"), whole.keeping(2).listings.map { it.title })
        assertEquals(listOf("no id", "Item c1", "one", "nor this"), whole.keeping(1).listings.map { it.title })
    }

    @Test
    fun `slice cards that were seen stay, with their slice`() = runTest {
        val f = FakeFetcher(
            manifest to slicesManifest,
            slice("s-a1") to feed("10", "11", "12"),
            carFile(hour) to feed("c1")
        )
        val whole = Rig(
            f,
            readerId = uid,
            state = "TX"
        ).loader.load(config(carsAt(50).put("SLICES", true))).getOrThrow()
        val kept = whole.keeping(2)
        assertEquals(listOf("10", "11", "c1", "12"), ids(kept))
        assertEquals(listOf("s-a1", "s-a1", "examplecars-tx-$hour", "s-a1"), kept.listings.map { kept.stepFileOf(it) })
    }

    // ── The house cards' extra cars ──────────────────────────────────────────

    private fun slicesOf(vararg ids: String, more: String = "") =
        """{"v":1,"lane":"examplecars","state":"tx"$more,"slices":[${ids.joinToString(",") { "\"$it\"" }}]}"""

    @Test
    fun `a house card asked for before the cars answered waits for them and takes the next ones`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2"),
            carManifest to slicesOf("car-a", "car-b"),
            carSlice("car-a") to feed("c1"),
            carSlice("car-b") to feed("c2"),
        )
        f.takes[carManifest] = 500
        var extras: List<String>? = null
        val asks = object : SellwildFeedDraws {
            override suspend fun adsAlone() = Unit
            override suspend fun feed(feed: SellwildFeedLoad) {
                backgroundScope.launch { extras = feed.moreCars!!().map { it.id } }
            }
        }
        Rig(f, state = "TX", rng = 0.0).loader.load(config(lanes), asks).getOrThrow()
        testScheduler.runCurrent()
        assertEquals(listOf("c2"), extras)
        assertEquals("one manifest read picks for both", 1, f.asked(carManifest))
    }

    @Test
    fun `the extra cars ask for the manifest again when the mix gave up on it`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2"),
            carManifest to slicesOf("car-a", "car-b"),
            carSlice("car-b") to feed("c2")
        )
        f.hangFor = setOf(carManifest)
        val load = Rig(f, state = "TX", rng = 0.0).loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf(carManifest), f.dropped)
        f.hangFor = emptySet()
        assertEquals(listOf("c2"), load.moreCars!!().map { it.id })
    }

    // ── Light car files (3.4) ────────────────────────────────────────────────

    private fun light(vararg ids: String) =
        """{"result":{"rs":[${ids.joinToString(",") {
            """{"id":"$it","title":"Item $it","photos":[{"url":"$BUCKET/p/$it.webp"}]}"""
        }}]}}"""

    @Test
    fun `big car slices are read from their light files, first and extras, with the photos on the CDN`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2"),
            carManifest to slicesOf("car-a", "car-b", "car-c", more = ""","perSlice":8"""),
            carLight("car-a") to light("c1"),
            carLight("car-b") to light("c2"),
        )
        val load = Rig(f, state = "TX", rng = 0.0).loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "c1", "2"), ids(load))
        assertEquals("https://cache.sellwild.com/p/c1.webp", load.listings[1].photos.single().url)
        assertEquals("car-a", load.localTagOf(load.listings[1])?.file)
        val extras = load.moreCars!!()
        assertEquals(listOf("https://cache.sellwild.com/p/c2.webp"), extras.map { it.photos.single().url })
        assertTrue(
            "no whole file is asked for",
            f.calls.none { it.url in listOf("car-a", "car-b", "car-c").map(::carSlice) }
        )
    }

    @Test
    fun `slices of 3 cars or fewer are read whole, and a light file that misses is a slice that missed`() = runTest {
        val whole = FakeFetcher(
            feedUrl to feed("1", "2"),
            carManifest to slicesOf("car-a", more = ""","perSlice":3"""),
            carSlice("car-a") to feed("c1"),
        )
        assertEquals(
            listOf("1", "c1", "2"),
            ids(Rig(whole, readerId = uid, state = "TX").loader.load(config(lanes)).getOrThrow())
        )

        val missed = FakeFetcher(
            feedUrl to feed("1", "2"),
            carManifest to slicesOf("car-a", more = ""","perSlice":4"""),
            carSlice("car-a") to feed("never"),
            carFile(hour) to feed("n1"),
        )
        val load = Rig(missed, readerId = uid, state = "TX").loader.load(config(lanes)).getOrThrow()
        assertEquals(listOf("1", "n1", "2"), ids(load))
        assertEquals("s404", load.sliceReads.of(SellwildLocalKind.CARS))
        assertEquals("examplecars-tx-$hour", load.localTagOf(load.listings[1])?.file)
    }

    private companion object {
        const val BUCKET = "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com"
    }
}
