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

    private val F = SellwildLocalFeeds

    private fun sports(template: String = F.SPORTS_TEMPLATE, base: String = "https://cache.sellwild.com") =
        SellwildLocalizedListings.Integration(null, base, template, 25, null)

    private fun car(id: String, title: String, photo: Boolean = true) = SellwildListing(
        id = id, status = "1", title = title,
        photos = if (photo) listOf(SellwildPhoto("https://img.example/$id.jpg", "")) else emptyList(),
    )

    @Test
    fun `lane percents`() {
        assertEquals(10.0, F.carsPercent(true), 0.0)
        assertEquals(10.0, F.carsPercent("true"), 0.0)
        assertEquals(100.0, F.carsPercent(250), 0.0)
        assertEquals(12.5, F.carsPercent(" 12.5 "), 0.0)
        assertEquals(0.0, F.carsPercent(false), 0.0)
        assertEquals(0.0, F.carsPercent("x"), 0.0)
        assertEquals(0.0, F.carsPercent(-3), 0.0)
        assertEquals(0.0, F.carsPercent(null), 0.0)
    }

    @Test
    fun `lanes add up to at most 100 and drop bad rows`() {
        val lanes = F.carLanes(JSONArray("""[{"lane":"a","percent":80},{"lane":"a","percent":50},"x",{"lane":"b"},{"lane":"c-1","percent":"5"}]"""))
        assertEquals(listOf(SellwildCarLane("a", 100.0), SellwildCarLane("c-1", 5.0)), lanes)
        assertEquals(emptyList<SellwildCarLane>(), F.carLanes("not json"))
        assertEquals(emptyList<SellwildCarLane>(), F.carLanes(JSONObject("{}")))
        assertEquals(emptyList<SellwildCarLane>(), F.carLanes(JSONArray("""[{"lane":"${"a".repeat(26)}","percent":5}]""")))
    }

    @Test
    fun `one lane needs no draw and no lane is no cars`() {
        val one = F.carsIntegration(JSONArray("""[{"lane":"examplecars","percent":150}]""")) { error("no draw") }
        assertEquals("examplecars", one?.lane)
        assertEquals(100.0, one!!.frequency, 0.0)
        assertNull(F.carsIntegration(null) { 0.0 })
    }

    @Test
    fun `manifest and slice urls need a good lane, state and id`() {
        assertNull(F.carManifestUrl("Bad", "tx"))
        assertNull(F.carManifestUrl("examplecars", "txx"))
        assertNull(F.carSliceUrl("examplecars", "Bad Id"))
        assertEquals("https://cache.sellwild.com/vehicles/examplecars/states/or.json", F.carManifestUrl("examplecars", "OR"))
        assertEquals("examplecars:or", F.stepKey("examplecars", "OR"))
    }

    @Test
    fun `sports slices only for the sports template, under the integration base`() {
        assertTrue(F.hasSportsSlices(sports()))
        assertFalse(F.hasSportsSlices(sports("other-{state}.json")))
        assertNull(F.sportsManifestUrl(sports("other-{state}.json"), "tx"))
        assertEquals("https://cache.sellwild.com/sports-slices/states/tx.json", F.sportsManifestUrl(sports(), "TX"))
        assertEquals("https://x.example/sports-slices/s/sports-tx-1.json", F.sportsSliceUrl(sports(base = "https://x.example/"), "sports-tx-1"))
        assertNull(F.sportsSliceUrl(sports(), "Bad"))
        assertNull(F.sportsManifestUrl(sports(), "t"))
    }

    @Test
    fun `manifests that cannot be read`() {
        assertNull(F.manifestSlices(JSONArray("[]"), "x", "tx"))
        assertNull(F.manifestSlices(JSONObject("""{"v":1,"lane":"x","slices":["a"]}"""), "x", "tx"))
        assertNull(F.manifestSlices(JSONObject("""{"v":1,"lane":"x","state":"tx"}"""), "x", "tx"))
        assertNull(F.manifestSlices(JSONObject("""{"v":1,"lane":"x","state":"tx","slices":["Bad"]}"""), "x", "tx"))
        assertNull(F.manifestSlices(JSONObject("""{"v":"1","lane":"x","state":"tx","slices":["a"]}"""), "x", "tx"))
        assertEquals(listOf("a"), F.manifestSlices(JSONObject("""{"v":1.0,"lane":"x","state":"TX","slices":["a"]}"""), "x", "tx"))
    }

    @Test
    fun `rotation without an id is random, and the next numbered files wrap`() {
        assertEquals(41, F.rotationSlice(80, null, 0) { 0.5 })
        assertNull(F.rotationSlice(null, "a", 0) { 0.0 })
        assertEquals(listOf(80, 1), F.nextSlices(79, 80, 2))
        assertEquals(listOf(2), F.nextSlices(1, 2, 2))
        assertEquals(emptyList<Int>(), F.nextSlices(null, 80, 2))
        assertEquals(emptyList<Int>(), F.nextSlices(81, 80, 2))
        assertEquals(emptyList<Int>(), F.nextSlices(1, 1, 2))
    }

    @Test
    fun `file ids`() {
        assertEquals("tx", F.localFileId("TX"))
        assertNull(F.localFileId("T X"))
        assertNull(F.localCarsFileId("Bad", "tx", 1))
        assertNull(F.localCarsFileId("examplecars", "-", 1))
        assertEquals("https://cache.sellwild.com/vehicles/examplecars/vehicles-img-data-sm-tx-3.json",
            F.carsFileUrl(F.carsIntegration(JSONArray("""[{"lane":"examplecars","percent":5}]""")) { 0.0 }!!, "TX", 3))
    }

    @Test
    fun `slice reads name every miss`() {
        fun why(f: SellwildFetch, stage: Char = 'm') = (F.sliceReadOf(f, stage) as SellwildLocalFeeds.SliceRead.Miss)
        assertEquals("mto", why(SellwildFetch.Timeout).why)
        assertEquals("snet", why(SellwildFetch.Network, 's').why)
        assertEquals("m404", why(SellwildFetch.Http(403)).why)
        assertEquals("m404", why(SellwildFetch.Http(404)).why)
        assertNull(why(SellwildFetch.Http(404)).broken)
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("s5xx", "http", 503), why(SellwildFetch.Http(503), 's'))
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("m4xx", "http", 410), why(SellwildFetch.Http(410)))
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("sbad", "parse"), why(SellwildFetch.Body("nope{"), 's'))
        assertEquals(SellwildLocalFeeds.SliceRead.Miss("mbad", "parse"), why(SellwildFetch.Body("\"text\"")))
        assertTrue(F.sliceReadOf(SellwildFetch.Body("{}"), 'm') is SellwildLocalFeeds.SliceRead.Ok)
    }

    @Test
    fun `insertEveryNth never repeats and never replaces`() {
        val out = F.insertEveryNth(listOf("1", "2", "3"), listOf("a", "a", "1", "b"), 2) { it }
        assertEquals(listOf("1", "a", "2", "b", "3"), out)
        val primary = listOf("1")
        assertSame(primary, F.insertEveryNth(primary, emptyList(), 2) { it })
        assertSame(primary, F.insertEveryNth(primary, listOf("a"), 0) { it })
        // Listings with no id are never inserted.
        assertEquals(listOf("1", "2"), F.insertEveryNth(listOf("1", "2"), listOf(""), 1) { it.ifEmpty { null } })
    }

    @Test
    fun `insertShuffled shuffles with the rng, then inserts each once`() {
        assertEquals(listOf("b", "c", "a"), F.shuffle(listOf("a", "b", "c")) { 0.0 })
        val out = F.insertShuffled(listOf("1", "2", "3", "4"), listOf("a", "b"), 2, { 0.0 }) { it }
        assertEquals(listOf("1", "b", "2", "a", "3", "4"), out)
    }

    @Test
    fun `car kinds and title keys`() {
        assertEquals("kia carnival", F.carKind("2027 Kia Carnival Hybrid EX"))
        assertEquals("ford f-150", F.carKind("2022 Ford F-150 XLT"))
        assertEquals("", F.carKind(null))
        assertEquals("2027kiacarnival", F.titleKey("2027 Kia, Carnival!"))
    }

    @Test
    fun `an extra car is new to the feed, unlike its neighbours`() {
        val page = SellwildLocalFeeds.PageCars(
            ids = setOf("1"),
            titles = setOf(F.titleKey("2020 Ford Focus SE")),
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
        assertEquals("4", F.pickExtraCar(cars, page)?.id)
        assertEquals("6", F.pickExtraCar(cars + car("6", "2024 Subaru Outback"), page)?.id)
        assertNull(F.pickExtraCar(listOf(cars[2]), page))
    }
}
