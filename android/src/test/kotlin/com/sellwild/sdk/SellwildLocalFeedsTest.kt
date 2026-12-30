package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** Local cars, sports slices, slice reads and the mixes (spec/FEED-PARITY.md sections 3 and 4). */
class SellwildLocalFeedsTest {

    private val feeds = SellwildLocalFeeds

    private fun sports(template: String = feeds.SPORTS_TEMPLATE, base: String = "https://cache.sellwild.com") =
        SellwildLocalizedListings.Integration(null, base, template, 25, null)

    private fun car(id: String, title: String, photo: Boolean = true) = SellwildListing(
        id = id,
        status = "1",
        title = title,
        photos = if (photo) listOf(SellwildPhoto("https://img.example/$id.jpg", "")) else emptyList(),
    )

    @Test
    fun `lane percents`() {
        assertEquals(10.0, feeds.carsPercent(true), 0.0)
        assertEquals(10.0, feeds.carsPercent("true"), 0.0)
        assertEquals(100.0, feeds.carsPercent(250), 0.0)
        assertEquals(12.5, feeds.carsPercent(" 12.5 "), 0.0)
        assertEquals(0.0, feeds.carsPercent(false), 0.0)
        assertEquals(0.0, feeds.carsPercent("x"), 0.0)
        assertEquals(0.0, feeds.carsPercent(-3), 0.0)
        assertEquals(0.0, feeds.carsPercent(null), 0.0)
    }

    @Test
    fun `lanes add up to at most 100 and drop bad rows`() {
        val lanes = feeds.carLanes(
            JSONArray(
                """[{"lane":"a","percent":80},{"lane":"a","percent":50},"x",""" +
                    """{"lane":"b"},{"lane":"c-1","percent":"5"}]"""
            )
        )
        assertEquals(listOf(SellwildCarLane("a", 100.0), SellwildCarLane("c-1", 5.0)), lanes)
        assertEquals(emptyList<SellwildCarLane>(), feeds.carLanes("not json"))
        assertEquals(emptyList<SellwildCarLane>(), feeds.carLanes(JSONObject("{}")))
        assertEquals(
            emptyList<SellwildCarLane>(),
            feeds.carLanes(JSONArray("""[{"lane":"${"a".repeat(26)}","percent":5}]"""))
        )
    }

    @Test
    fun `one lane needs no draw and no lane is no cars`() {
        val one = feeds.carsIntegration(JSONArray("""[{"lane":"examplecars","percent":150}]""")) { error("no draw") }
        assertEquals("examplecars", one?.lane)
        assertEquals(100.0, one!!.frequency, 0.0)
        assertNull(feeds.carsIntegration(null) { 0.0 })
    }

    @Test
    fun `manifest and slice urls need a good lane, state and id`() {
        assertNull(feeds.carManifestUrl("Bad", "tx"))
        assertNull(feeds.carManifestUrl("examplecars", "txx"))
        assertNull(feeds.carSliceUrl("examplecars", "Bad Id"))
        assertEquals(
            "https://cache.sellwild.com/vehicles/examplecars/states/or.json",
            feeds.carManifestUrl("examplecars", "OR")
        )
        assertEquals("examplecars:or", feeds.stepKey("examplecars", "OR"))
    }

    @Test
    fun `sports slices only for the sports template, under the integration base`() {
        assertTrue(feeds.hasSportsSlices(sports()))
        assertFalse(feeds.hasSportsSlices(sports("other-{state}.json")))
        assertNull(feeds.sportsManifestUrl(sports("other-{state}.json"), "tx"))
        assertEquals("https://cache.sellwild.com/sports-slices/states/tx.json", feeds.sportsManifestUrl(sports(), "TX"))
        assertEquals(
            "https://x.example/sports-slices/s/sports-tx-1.json",
            feeds.sportsSliceUrl(sports(base = "https://x.example/"), "sports-tx-1")
        )
        assertNull(feeds.sportsSliceUrl(sports(), "Bad"))
        assertNull(feeds.sportsManifestUrl(sports(), "t"))
    }

    @Test
    fun `manifests that cannot be read`() {
        assertNull(feeds.manifestSlices(JSONArray("[]"), "x", "tx"))
        assertNull(feeds.manifestSlices(JSONObject("""{"v":1,"lane":"x","slices":["a"]}"""), "x", "tx"))
        assertNull(feeds.manifestSlices(JSONObject("""{"v":1,"lane":"x","state":"tx"}"""), "x", "tx"))
        assertNull(feeds.manifestSlices(JSONObject("""{"v":1,"lane":"x","state":"tx","slices":["Bad"]}"""), "x", "tx"))
        assertNull(feeds.manifestSlices(JSONObject("""{"v":"1","lane":"x","state":"tx","slices":["a"]}"""), "x", "tx"))
        assertEquals(
            listOf("a"),
            feeds.manifestSlices(JSONObject("""{"v":1.0,"lane":"x","state":"TX","slices":["a"]}"""), "x", "tx")
        )
    }

    @Test
    fun `rotation without an id is random, and the next numbered files wrap`() {
        assertEquals(41, feeds.rotationSlice(80, null, 0) { 0.5 })
        assertNull(feeds.rotationSlice(null, "a", 0) { 0.0 })
        assertEquals(listOf(80, 1), feeds.nextSlices(79, 80, 2))
        assertEquals(listOf(2), feeds.nextSlices(1, 2, 2))
        assertEquals(emptyList<Int>(), feeds.nextSlices(null, 80, 2))
        assertEquals(emptyList<Int>(), feeds.nextSlices(81, 80, 2))
        assertEquals(emptyList<Int>(), feeds.nextSlices(1, 1, 2))
    }

    @Test
    fun `file ids`() {
        assertEquals("tx", feeds.localFileId("TX"))
        assertNull(feeds.localFileId("T X"))
        assertNull(feeds.localCarsFileId("Bad", "tx", 1))
        assertNull(feeds.localCarsFileId("examplecars", "-", 1))
        val cars = feeds.carsIntegration(JSONArray("""[{"lane":"examplecars","percent":5}]""")) { 0.0 }!!
        assertEquals(
            "https://cache.sellwild.com/vehicles/examplecars/vehicles-img-data-sm-tx-3.json",
            feeds.carsFileUrl(cars, "TX", 3),
        )
    }

    @Test
    fun `slice reads name every miss`() {
        fun why(f: SellwildFetch, stage: Char = 'm') =
            feeds.sliceReadOf(f, stage) as SellwildLocalFeeds.SliceRead.Miss
        assertEquals("mto", why(SellwildFetch.Timeout).why)
        assertEquals("snet", why(SellwildFetch.Network(), 's').why)
        assertEquals("m404", why(SellwildFetch.Http(403)).why)
        assertEquals("m404", why(SellwildFetch.Http(404)).why)
        assertNull(why(SellwildFetch.Http(404)).broken)
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("s5xx", "http", 503), why(SellwildFetch.Http(503), 's'))
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("m4xx", "http", 410), why(SellwildFetch.Http(410)))
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("sbad", "parse"), why(SellwildFetch.Body("nope{"), 's'))
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("mbad", "parse"), why(SellwildFetch.Body("\"text\"")))
        assertTrue(feeds.sliceReadOf(SellwildFetch.Body("{}"), 'm') is SellwildLocalFeeds.SliceRead.Ok)
    }

    @Test
    fun `insertEveryNth never repeats and never replaces`() {
        val out = feeds.insertEveryNth(listOf("1", "2", "3"), listOf("a", "a", "1", "b"), 2) { it }
        assertEquals(listOf("1", "a", "2", "b", "3"), out)
        val primary = listOf("1")
        assertSame(primary, feeds.insertEveryNth(primary, emptyList(), 2) { it })
        assertSame(primary, feeds.insertEveryNth(primary, listOf("a"), 0) { it })
        // Listings with no id are never inserted.
        assertEquals(listOf("1", "2"), feeds.insertEveryNth(listOf("1", "2"), listOf(""), 1) { it.ifEmpty { null } })
    }

    @Test
    fun `shuffle follows the rng`() {
        assertEquals(listOf("b", "c", "a"), feeds.shuffle(listOf("a", "b", "c")) { 0.0 })
    }

    @Test
    fun `insertShuffled shuffles, then inserts`() {
        val out = feeds.insertShuffled(listOf("1", "2", "3"), listOf("a", "b", "c"), 2, { 0.0 }) { it }
        assertEquals(listOf("1", "b", "2", "c", "3"), out)
    }

    @Test
    fun `a light slice URL has the same guards as the slice's`() {
        assertEquals(
            "https://cache.sellwild.com/vehicles/examplecars/s/s-1-webp.json",
            feeds.carSliceLightUrl("examplecars", "s-1"),
        )
        assertNull(feeds.carSliceLightUrl("Bad", "s-1"))
        assertNull(feeds.carSliceLightUrl("examplecars", "../x"))
    }

    @Test
    fun `car kinds and title keys`() {
        assertEquals("kia carnival", feeds.carKind("2027 Kia Carnival Hybrid EX"))
        assertEquals("ford f-150", feeds.carKind("2022 Ford F-150 XLT"))
        assertEquals("", feeds.carKind(null))
        assertEquals("2027kiacarnival", feeds.titleKey("2027 Kia, Carnival!"))
    }

    @Test
    fun `an extra car is new to the feed, unlike its neighbours`() {
        val page = SellwildLocalFeeds.PageCars(
            ids = setOf("1"),
            titles = setOf(feeds.titleKey("2020 Ford Focus SE")),
            kinds = setOf("ford focus", "kia rio", "honda fit"),
            neighborKinds = setOf("kia rio"),
        )
        val cars = listOf(
            car("1", "2020 Toyota Camry"), // id shown
            car("2", "2020 Ford Focus SE"), // title shown
            car("3", "2021 Kia Rio LX"), // kind beside the slot
            car("4", "2019 Honda Fit"), // kind shown, not beside: the fallback
            car("5", "2024 Mazda CX-5", photo = false), // no photo
        )
        assertEquals("4", feeds.pickExtraCar(cars, page)?.id)
        assertEquals("6", feeds.pickExtraCar(cars + car("6", "2024 Subaru Outback"), page)?.id)
        assertNull(feeds.pickExtraCar(listOf(cars[2]), page))
    }

    @Test
    fun `every lane, url, manifest and file id guard`() {
        assertEquals(emptyList<SellwildCarLane>(), feeds.carLanes(JSONArray("""[{"lane":5,"percent":5}]""")))
        // A draw past every lane's share keeps the last lane.
        val two = JSONArray("""[{"lane":"a","percent":50},{"lane":"b","percent":50}]""")
        assertEquals("b", feeds.carsIntegration(two) { 1.0 }?.lane)
        assertEquals("a", feeds.carsIntegration(two) { 0.0 }?.lane)
        assertNull(feeds.carSliceUrl("Bad", "s-1"))
        assertEquals(
            "https://cache.sellwild.com/vehicles/examplecars/s/s-1.json",
            feeds.carSliceUrl("examplecars", "s-1")
        )
        assertNull(feeds.sportsSliceUrl(sports("other-{state}.json"), "s-1"))
        assertNull(feeds.manifestSlices(JSONObject("""{"v":1,"lane":"x","state":"ca","slices":["a"]}"""), "x", "tx"))
        assertEquals(
            listOf("a"),
            feeds.manifestSlices(JSONObject("""{"v":1,"lane":"x","state":"tx","slices":[5,"a","a"]}"""), "x", "tx")
        )
        assertEquals("tx", feeds.localFileId("tx", 0))
        assertEquals("tx-3", feeds.localFileId("TX", 3))
        assertEquals("examplecars-tx", feeds.localCarsFileId("examplecars", "tx"))
        assertNull(feeds.localCarsFileId("a".repeat(25), "t".repeat(40)))
        assertEquals(emptyList<String>(), feeds.insertEveryNth(emptyList(), listOf("a"), 2) { it })
        assertEquals("", feeds.titleKey(null))
    }

    @Test
    fun `the first beside-ok car wins over a later one`() {
        val page = SellwildLocalFeeds.PageCars(
            ids = emptySet(),
            titles = emptySet(),
            kinds = setOf("honda fit", "ford focus"),
            neighborKinds = emptySet(),
        )
        val cars = listOf(car("4", "2019 Honda Fit"), car("7", "2018 Ford Focus ST"))
        assertEquals("4", feeds.pickExtraCar(cars, page)?.id)
    }
}
