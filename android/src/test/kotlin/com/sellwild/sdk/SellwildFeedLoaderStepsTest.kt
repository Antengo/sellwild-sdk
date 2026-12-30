package com.sellwild.sdk

import com.sellwild.sdk.FeedLoaderFixture.Rig
import com.sellwild.sdk.FeedLoaderFixture.carFile
import com.sellwild.sdk.FeedLoaderFixture.carManifest
import com.sellwild.sdk.FeedLoaderFixture.carSlice
import com.sellwild.sdk.FeedLoaderFixture.config
import com.sellwild.sdk.FeedLoaderFixture.feed
import com.sellwild.sdk.FeedLoaderFixture.feedUrl
import com.sellwild.sdk.FeedLoaderFixture.ids
import com.sellwild.sdk.FeedLoaderFixture.lanes
import com.sellwild.sdk.FeedLoaderFixture.manifest
import com.sellwild.sdk.FeedLoaderFixture.slice
import com.sellwild.sdk.FeedLoaderFixture.slicesOn
import com.sellwild.sdk.FeedLoaderFixture.sportsManifest
import com.sellwild.sdk.FeedLoaderFixture.sportsRemote
import com.sellwild.sdk.FeedLoaderFixture.uid
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a feed load draws on its way to the end (spec/FEED-PARITY.md section 8.3). */
class SellwildFeedLoaderStepsTest {

    /** What a load handed the view before its end. */
    private class Drawn : SellwildFeedDraws {
        val steps = mutableListOf<String>()
        val feeds = mutableListOf<SellwildFeedLoad>()

        override suspend fun adsAlone() {
            steps += "ads"
        }

        override suspend fun feed(feed: SellwildFeedLoad) {
            steps += feed.listings.joinToString(",") { it.id }
            feeds += feed
        }
    }

    @Test
    fun `the ads go up after the first miss, before the wait for the retry`() = runTest {
        val f = FakeFetcher(feedUrl to listOf(SellwildFetch.Timeout, feed("1")))
        val drawn = Drawn()
        val waited = mutableListOf<List<String>>()
        val loader = SellwildFeedLoader(
            fetcher = f,
            steps = SellwildSliceSteps(MapStore()),
            readerId = uid,
            geoState = { null },
            delayMs = { waited += drawn.steps.toList() },
        )
        val load = loader.load(config(), drawn).getOrThrow()
        assertEquals("up before the wait", listOf(listOf("ads")), waited)
        assertEquals("the retry's listings are the whole load", listOf("ads"), drawn.steps)
        assertEquals(listOf("1"), ids(load))
        // A settled answer has no retry: its failure is the end of the load.
        val settled = Drawn()
        assertTrue(Rig(FakeFetcher(feedUrl to 404)).loader.load(config(), settled).isFailure)
        assertTrue(settled.steps.isEmpty())
    }

    @Test
    fun `the main feed is drawn without waiting for its slices, sports and cars`() = runTest {
        val remote = sportsRemote().put("SLICES", true).put("LOCAL_CAR_LANES", lanes.getJSONArray("LOCAL_CAR_LANES"))
        val f = FakeFetcher(feedUrl to feed("1", "2", "3", rv = "d0"))
        f.hangFor = setOf(manifest, sportsManifest, carManifest)
        val drawn = Drawn()
        val job = launch { Rig(f, readerId = uid, state = "TX").loader.load(config(remote), drawn) }
        testScheduler.advanceUntilIdle()

        assertEquals(listOf("1,2,3"), drawn.steps)
        assertTrue("all three asked already", f.calls.map { it.url }.containsAll(f.hangFor))
        val first = drawn.feeds.single()
        assertEquals("a slices reader sees the feed file for now", SellwildFeedTag.fallback("examplepub"), first.tag)
        assertTrue(first.sliceReads.isEmpty())
        assertTrue(first.hasCarLanes)
        job.cancel()
        job.join()
    }

    @Test
    fun `with no local file to wait for there is one draw, the whole load`() = runTest {
        val drawn = Drawn()
        Rig(FakeFetcher(feedUrl to feed("1"))).loader.load(config(), drawn).getOrThrow()
        assertTrue(drawn.steps.isEmpty())
    }

    @Test
    fun `an empty main feed draws the ads and leaves the listings to its slices`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed(),
            manifest to """{"slices":["s-a1"]}""",
            slice("s-a1") to feed("10"),
        )
        val drawn = Drawn()
        assertEquals(listOf("10"), ids(Rig(f).loader.load(config(slicesOn()), drawn).getOrThrow()))
        assertEquals(listOf("ads"), drawn.steps)
    }

    @Test
    fun `cars go in below the listings already seen, at their usual places`() = runTest {
        val n = SellwildLocalFeeds.rotationSlice(80, uid, 0) { 0.0 }!!
        val f = FakeFetcher(feedUrl to feed("1", "2", "3", "4", "5"), carFile(n) to feed("c1", "c2", "c3"))
        val drawn = Drawn()
        val whole = Rig(f, readerId = uid, state = "TX").loader.load(config(lanes), drawn).getOrThrow()
        assertEquals(listOf("1", "c1", "2", "c2", "3", "c3", "4", "5"), ids(whole))

        val kept = whole.keeping(drawn.feeds.single().listings.take(3))
        assertEquals(listOf("1", "2", "3", "c1", "4", "c2", "5"), ids(kept))
        assertEquals("examplecars-tx-$n", kept.localTagOf(kept.listings[3])?.file)
        assertEquals("m404", kept.sliceReads[SellwildLocalKind.CARS])
        assertTrue(kept.moreCars === whole.moreCars)
        // Nothing seen yet: the whole load as it is.
        assertEquals(ids(whole), ids(whole.keeping(emptyList())))
    }

    @Test
    fun `a slice goes in below the listings already seen, which stay the feed's own`() = runTest {
        val f = FakeFetcher(
            feedUrl to """{"rs":[{"title":"no id"},{"id":"1"},{"id":"2"}]}""",
            manifest to """{"slices":["s-a1"]}""",
            slice("s-a1") to feed("10", "1", "11"),
        )
        val drawn = Drawn()
        val whole = Rig(f).loader.load(config(slicesOn()), drawn).getOrThrow()
        val kept = whole.keeping(drawn.feeds.single().listings.take(2))
        assertEquals(listOf("", "1", "10", "11"), ids(kept))
        assertNull("the card was the feed's: it moves no slice on", kept.stepFileOf(kept.listings[1]))
        assertEquals("s-a1", kept.stepFileOf(kept.listings[2]))
        assertEquals("s-a1", kept.tag.swr)
    }

    @Test
    fun `a listing a house card shows goes last and stays the feed's own`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2", "3"),
            manifest to """{"slices":["s-a1"]}""",
            slice("s-a1") to feed("3", "10", "11"),
        )
        val drawn = Drawn()
        val whole = Rig(f).loader.load(config(slicesOn()), drawn).getOrThrow()
        val (one, _, three) = drawn.feeds.single().listings

        val kept = whole.keeping(listOf(one), inHouseCards = listOf(three))

        assertEquals(listOf("1", "10", "11", "3"), ids(kept))
        assertNull("the house card was the feed's", kept.sliceOf(three))
        assertEquals("s-a1", kept.sliceOf(kept.listings[1]))
    }

    @Test
    fun `a listing with no id that was seen is not put in again`() = runTest {
        val n = SellwildLocalFeeds.rotationSlice(80, uid, 0) { 0.0 }!!
        val f = FakeFetcher(feedUrl to """{"rs":[{"title":"no id"},{"title":"nor this"}]}""", carFile(n) to feed("c1"))
        val drawn = Drawn()
        val whole = Rig(f, readerId = uid, state = "TX").loader.load(config(lanes), drawn).getOrThrow()
        val kept = whole.keeping(drawn.feeds.single().listings.take(1))
        assertEquals(listOf("no id", "Item c1", "nor this"), kept.listings.map { it.title })
    }

    @Test
    fun `a house card asked for before the cars answered waits for them and takes the next ones`() = runTest {
        val f = FakeFetcher(
            feedUrl to feed("1", "2"),
            carManifest to """{"v":1,"lane":"examplecars","state":"tx","slices":["car-a","car-b"]}""",
            carSlice("car-a") to feed("c1"),
            carSlice("car-b") to feed("c2"),
        )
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
}
