package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Loads spec/feed-vectors.json: the web widget's own outputs (spec/FEED-PARITY.md). */
internal object FeedVectors {
    val json: JSONObject by lazy {
        val path = System.getProperty("sellwild.feedVectors") ?: "../spec/feed-vectors.json"
        JSONObject(File(path).readText())
    }

    fun cases(name: String): List<JSONObject> {
        val arr = json.getJSONArray(name)
        return (0 until arr.length()).map { arr.getJSONObject(it) }
    }

    fun strings(arr: JSONArray): List<String> = (0 until arr.length()).map { arr.getString(it) }

    /** A value as the web passes it: JSON null as Kotlin null. */
    fun valueOf(o: JSONObject, key: String): Any? = if (o.isNull(key)) null else o.get(key)
}

/**
 * Every case of spec/feed-vectors.json that applies to Kotlin must give the
 * web widget's output. A new section in the file fails [every section is
 * covered] until a test here reads it.
 */
class SellwildFeedVectorsTest {

    private val covered = setOf(
        "source", "fnv1a32", "hashKey", "sliceStart", "stepSlices", "rotationSlice", "everyNth",
        "manifestSliceIds", "manifestSlices", "sliceCountOf", "urls", "localCarLanes", "normState",
        "feedTag", "feedCode", "dealerTaggedUrl", "shopClickUrl", "withWidgetUid",
        "listingUrl", "insertEveryNth", "localCarsIntegration", "sliceStartNoId",
        "envFlag", "slicesShareOf", "onSlicesSide", "joinSlices", "fallbackTag", "bigSlices", "photoOnCdn",
        "sliceReadCode", "nextSlices", "insertShuffled", "titleKey", "carKind", "pickExtraCar",
    )

    @Test
    fun `every section is covered`() {
        val keys = FeedVectors.json.keys().asSequence().toSet()
        assertEquals("sections with no Kotlin test", emptySet<String>(), keys - covered)
    }

    @Test
    fun fnv1a32() = FeedVectors.cases("fnv1a32").forEach {
        assertEquals(it.toString(), it.getLong("out"), SellwildFeedHash.fnv1a32(it.getString("in")))
    }

    @Test
    fun hashKey() = FeedVectors.cases("hashKey").forEach {
        assertEquals(it.toString(), it.getLong("out"), SellwildFeedHash.hashKey(it.getString("in")))
    }

    @Test
    fun sliceStart() = FeedVectors.cases("sliceStart").forEach {
        val out = SellwildFeedSlices.sliceStart(
            it.getInt("count"),
            it.getString("readerId")
        ) { error("rng must not be called with an id") }
        assertEquals(it.toString(), it.getInt("out"), out)
    }

    @Test
    fun sliceStartNoId() = FeedVectors.cases("sliceStartNoId").forEach {
        val rng = it.getDouble("rng")
        assertEquals(it.toString(), it.getInt("out"), SellwildFeedSlices.sliceStart(it.getInt("count"), null) { rng })
    }

    @Test
    fun stepSlices() = FeedVectors.cases("stepSlices").forEach {
        val out = SellwildFeedSlices.stepSlices(
            FeedVectors.strings(it.getJSONArray("ids")),
            it.getInt("start"),
            it.getLong("step"),
            it.getInt("n")
        )
        assertEquals(it.toString(), FeedVectors.strings(it.getJSONArray("out")), out)
    }

    @Test
    fun rotationSlice() = FeedVectors.cases("rotationSlice").forEach {
        val out = SellwildLocalFeeds.rotationSlice(
            it.getInt("slices"),
            it.getString("readerId"),
            it.getLong("nowMs")
        ) { error("rng") }
        if (it.isNull("out")) assertNull(it.toString(), out) else assertEquals(it.toString(), it.getInt("out"), out)
    }

    @Test
    fun everyNth() = FeedVectors.cases("everyNth").forEach {
        assertEquals(it.toString(), it.getInt("out"), SellwildFeedLoader.everyNth(it.getDouble("in")))
        assertEquals(it.toString(), it.getInt("out"), SellwildLocalizedListings.everyN(it.getInt("in")))
    }

    @Test
    fun manifestSliceIds() = FeedVectors.cases("manifestSliceIds").forEach {
        assertEquals(
            it.toString(),
            FeedVectors.strings(it.getJSONArray("out")),
            SellwildFeedSlices.manifestSliceIds(FeedVectors.valueOf(it, "in"))
        )
    }

    @Test
    fun manifestSlices() = FeedVectors.cases("manifestSlices").forEach {
        val out = SellwildLocalFeeds.manifestSlices(it.get("json"), it.getString("lane"), it.getString("state"))
        if (it.isNull(
                "out"
            )
        ) {
            assertNull(
                it.toString(),
                out
            )
        } else {
            assertEquals(it.toString(), FeedVectors.strings(it.getJSONArray("out")), out)
        }
    }

    @Test
    fun sliceCountOf() = FeedVectors.cases("sliceCountOf").forEach {
        assertEquals(it.toString(), it.getInt("out"), SellwildFeedSlices.sliceCountOf(FeedVectors.valueOf(it, "in")))
    }

    @Test
    fun urls() {
        val u = FeedVectors.json.getJSONObject("urls")
        // The pub and lane the web used, read back from its own URLs.
        val pub = u.getString("manifestUrl").substringAfterLast('/').removeSuffix(".json")
        val lane = u.getString("carManifestUrl").substringAfter("/vehicles/").substringBefore('/')
        val avifFeed = "https://cache.sellwild.com/listings-img-data-sm-avif-$pub"
        val webpFeed = "https://cache.sellwild.com/listings-img-data-sm-$pub"
        assertEquals(u.getString("cacheBase"), SellwildFeedSlices.cacheBase(avifFeed))
        assertEquals(u.getString("manifestUrl"), SellwildFeedSlices.manifestUrl(avifFeed, pub))
        assertEquals(u.getString("sliceUrlAvif"), SellwildFeedSlices.sliceUrl(avifFeed, "s-a1"))
        assertEquals(u.getString("sliceUrlWebp"), SellwildFeedSlices.sliceUrl(webpFeed, "s-a1"))
        assertEquals(u.getString("carManifestUrl"), SellwildLocalFeeds.carManifestUrl(lane, "TX"))
        assertEquals(u.getString("carSliceUrl"), SellwildLocalFeeds.carSliceUrl(lane, "$lane-tx-20261215-3"))
        assertEquals(u.getString("carSliceLightUrl"), SellwildLocalFeeds.carSliceLightUrl(lane, "$lane-tx-20261215-3"))
        assertEquals("a new URL needs a check here", 9, u.length())
        assertEquals(u.getString("carsFileId"), SellwildLocalFeeds.localCarsFileId(lane, "TX", 7))
        assertEquals(u.getString("localFileId"), SellwildLocalFeeds.localFileId("TX", 7))
    }

    @Test
    fun localCarLanes() = FeedVectors.cases("localCarLanes").forEach {
        val out = it.getJSONArray("out")
        val expected = (0 until out.length()).map { i ->
            out.getJSONObject(
                i
            ).let { o -> SellwildCarLane(o.getString("lane"), o.getDouble("percent")) }
        }
        assertEquals(it.toString(), expected, SellwildLocalFeeds.carLanes(FeedVectors.valueOf(it, "in")))
    }

    @Test
    fun normState() = FeedVectors.cases("normState").forEach {
        val out = if (it.isNull("out")) null else it.getString("out")
        assertEquals(it.toString(), out, SellwildLocalizedListings.normState(it.getString("in")))
    }

    @Test
    fun feedTag() = FeedVectors.cases("feedTag").forEach {
        assertEquals(
            it.toString(),
            it.getString("out"),
            SellwildFeedHash.feedTag(it.getString("experiment"), it.getString("arm"), it.getString("rv"))
        )
    }

    @Test
    fun feedCode() = FeedVectors.cases("feedCode").forEach {
        assertEquals(it.toString(), it.getString("out"), SellwildFeedSlices.feedCode(it.getString("in")))
    }

    /** The case's `linkRules`, as the app config carries them. */
    private fun rulesOf(case: JSONObject): SellwildLinkRules = SellwildLinkRules.parse(case.getJSONObject("linkRules"))

    @Test
    fun dealerTaggedUrl() = FeedVectors.cases("dealerTaggedUrl").forEach {
        val dealer = rulesOf(it).dealer!!
        assertEquals(
            it.toString(),
            it.getString("out"),
            SellwildListingLinks.dealerTaggedUrl(it.getString("url"), it.getString("partnerCode"), dealer.tagParam)
        )
    }

    @Test
    fun shopClickUrl() = FeedVectors.cases("shopClickUrl").forEach {
        val shop = rulesOf(it).shop!!
        assertTrue(it.toString(), shop.matches(it.getString("url")))
        assertEquals(
            it.toString(),
            it.getString("out"),
            SellwildListingLinks.shopClickUrl(it.getString("url"), shop.clickUrl)
        )
    }

    @Test
    fun withWidgetUid() = FeedVectors.cases("withWidgetUid").forEach {
        assertEquals(
            it.toString(),
            it.getString("out"),
            SellwildListingLinks.withWidgetUid(it.getString("url"), it.getString("uid"))
        )
    }

    @Test
    fun listingUrl() = FeedVectors.cases("listingUrl").forEach {
        val l = it.getJSONObject("listing")
        val c = it.getJSONObject("config")
        val theme = it.getJSONObject("theme")
        val input = SellwildListingLinks.Input(
            id = l.getString("id"),
            url = l.optString("url").ifEmpty { null },
            dataSourceId = l.optString("dataSourceId").ifEmpty { null },
            remoteUrl = l.optString("remote_url").ifEmpty { null },
        )
        val tag = if (c.has(
                "swx"
            )
        ) {
            SellwildFeedTag(c.getString("swx"), c.getString("swr"), c.optString("swv"))
        } else {
            null
        }
        val out = SellwildListingLinks.listingUrl(
            input,
            tag,
            theme.getString("partnerCode"),
            theme.optString("bhTag"),
            rulesOf(it),
        )
        assertEquals(it.toString(), it.getString("out"), out.url)
    }

    @Test
    fun insertEveryNth() = FeedVectors.cases("insertEveryNth").forEach {
        val out = SellwildLocalFeeds.insertEveryNth(
            FeedVectors.strings(it.getJSONArray("primary")),
            FeedVectors.strings(it.getJSONArray("secondary")),
            it.getInt("everyN"),
        ) { s -> s }
        assertEquals(it.toString(), FeedVectors.strings(it.getJSONArray("out")), out)
    }

    @Test
    fun localCarsIntegration() = FeedVectors.cases("localCarsIntegration").forEach {
        val rng = it.getDouble("rng")
        val out = SellwildLocalFeeds.carsIntegration(it.get("setting")) { rng }
        val e = it.getJSONObject("out")
        assertEquals(
            it.toString(),
            SellwildLocalCars(
                e.getString("lane"),
                e.getString("baseUrl"),
                e.getString("urlTemplate"),
                e.getDouble("frequency"),
                e.getInt("slices")
            ),
            out,
        )
    }

    @Test
    fun envFlag() = FeedVectors.cases("envFlag").forEach {
        assertEquals(it.toString(), it.getBoolean("out"), SellwildJs.envFlag(FeedVectors.valueOf(it, "in")))
    }

    @Test
    fun slicesShareOf() = FeedVectors.cases("slicesShareOf").forEach {
        assertEquals(it.toString(), it.getInt("out"), SellwildFeedSlices.slicesShareOf(FeedVectors.valueOf(it, "in")))
    }

    @Test
    fun onSlicesSide() = FeedVectors.cases("onSlicesSide").forEach {
        val uid = FeedVectors.valueOf(it, "uid") as String?
        val out = SellwildFeedSlices.onSlicesSide(FeedVectors.valueOf(it, "share"), uid, it.getDouble("random"))
        assertEquals(it.toString(), it.getBoolean("out"), out)
    }

    private fun tagOf(o: JSONObject) =
        SellwildFeedTag(o.getString("swx"), o.getString("swr"), o.optString("swv"), o.optString("swc"))

    @Test
    fun joinSlices() = FeedVectors.cases("joinSlices").forEach {
        val slices = it.getJSONArray("slices")
        val files = (0 until slices.length()).map { i ->
            val s = slices.getJSONObject(i)
            val listings = FeedVectors.strings(s.getJSONArray("listings"))
                .map { id -> SellwildListing(id = id, status = "1", title = "") }
            SellwildSliceFile(s.getString("id"), listings, FeedVectors.valueOf(s, "rv") as String?)
        }
        val out = SellwildFeedSlices.joinSlices(files, it, "examplepub")
        val want = it.getJSONObject("out")
        assertEquals(it.toString(), FeedVectors.strings(want.getJSONArray("ids")), out.listings.map { l -> l.id })
        assertEquals(
            it.toString(),
            FeedVectors.strings(want.getJSONArray("slices")),
            out.listings.map { l -> out.sliceOf[l.id] },
        )
        assertEquals(it.toString(), tagOf(want.getJSONObject("tag")), out.tag)
    }

    @Test
    fun fallbackTag() = FeedVectors.cases("fallbackTag").forEach {
        val out = SellwildFeedTag.fallback(it.getString("code"), it.getString("reason"))
        assertEquals(it.toString(), tagOf(it.getJSONObject("out")), out)
    }

    @Test
    fun bigSlices() = FeedVectors.cases("bigSlices").forEach {
        assertEquals(it.toString(), it.getBoolean("out"), SellwildLocalFeeds.bigSlices(FeedVectors.valueOf(it, "in")))
    }

    @Test
    fun photoOnCdn() = FeedVectors.cases("photoOnCdn").forEach {
        assertEquals(it.toString(), it.getString("out"), SellwildLocalFeeds.photoOnCdn(it.getString("in")))
    }

    @Test
    fun sliceReadCode() = FeedVectors.cases("sliceReadCode").forEach {
        val fetched = when (val answer = it.get("answer")) {
            "network" -> SellwildFetch.Network()
            200 -> SellwildFetch.Body(if (it.getBoolean("json")) "{}" else "nope{")
            else -> SellwildFetch.Http(answer as Int)
        }
        val out = when (val read = SellwildLocalFeeds.sliceReadOf(fetched, it.getString("stage").single())) {
            is SellwildLocalFeeds.SliceRead.Ok -> "ok"
            is SellwildLocalFeeds.SliceRead.Miss -> read.why
        }
        assertEquals(it.toString(), it.getString("out"), out)
    }

    private fun nextSlicesOf(case: JSONObject): List<Int> = SellwildLocalFeeds.nextSlices(
        FeedVectors.valueOf(case, "slice") as Int?,
        case.getInt("slices"),
        case.getInt("count"),
    )

    @Test
    fun nextSlices() = FeedVectors.cases("nextSlices").forEach {
        val out = it.getJSONArray("out")
        assertEquals(
            it.toString(),
            (0 until out.length()).map(out::getInt),
            nextSlicesOf(it),
        )
    }

    @Test
    fun insertShuffled() = FeedVectors.cases("insertShuffled").forEach {
        val rng = it.getDouble("rng")
        val out = SellwildLocalFeeds.insertShuffled(
            FeedVectors.strings(it.getJSONArray("primary")),
            FeedVectors.strings(it.getJSONArray("secondary")),
            it.getInt("everyN"),
            { rng },
        ) { s -> s }
        assertEquals(it.toString(), FeedVectors.strings(it.getJSONArray("out")), out)
    }

    @Test
    fun titleKey() = FeedVectors.cases("titleKey").forEach {
        val title = FeedVectors.valueOf(it, "in") as? String
        assertEquals(it.toString(), it.getString("out"), SellwildLocalFeeds.titleKey(title))
    }

    @Test
    fun carKind() = FeedVectors.cases("carKind").forEach {
        val title = FeedVectors.valueOf(it, "in") as? String
        assertEquals(it.toString(), it.getString("out"), SellwildLocalFeeds.carKind(title))
    }

    @Test
    fun pickExtraCar() = FeedVectors.cases("pickExtraCar").forEach {
        val cars = it.getJSONArray("cars").let { a -> (0 until a.length()).map(a::getJSONObject) }.map { c ->
            val photo = SellwildPhoto("https://img.example/p.jpg", "").takeIf { _ -> c.getBoolean("photo") }
            SellwildListing(c.getString("id"), "1", c.getString("title"), photos = listOfNotNull(photo))
        }
        val page = it.getJSONObject("page")
        fun set(name: String) = FeedVectors.strings(page.getJSONArray(name)).toSet()
        val out = SellwildLocalFeeds.pickExtraCar(
            cars,
            SellwildLocalFeeds.PageCars(set("ids"), set("titles"), set("kinds"), set("neighborKinds")),
        )
        assertEquals(it.toString(), FeedVectors.valueOf(it, "out"), out?.id)
    }

    @Test
    fun `the vectors file was read`() {
        assertTrue(FeedVectors.cases("fnv1a32").isNotEmpty())
    }
}
