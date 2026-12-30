package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a card counts, the URL a tap opens and the events it sends (spec sections 5, 6 and 7). */
class SellwildFeedSessionTest {

    private val uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    private val feedUrl = "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub"

    private fun listing(id: String, url: String? = null, place: String? = null, source: String? = null) =
        SellwildListing(
            id = id,
            status = "1",
            title = "Item $id",
            url = url,
            locationText = place,
            dataSourceId = source
        )

    private val feed1 = listing("1")
    private val car1 = listing("c1", url = "https://www.dealer.example/v?id=1", place = "Austin, TX", source = "31")
    private val sports1 = listing("s1", url = "https://shop.example/p?utm_x=1")
    private val slice1 = listing("10")

    private inner class Rig(
        tag: SellwildFeedTag = SellwildFeedTag("slices", "s-a1", "r1", "examplepub"),
        hasCarLanes: Boolean = true,
        remote: String = ExampleLinkRules.remote(),
        reads: Map<SellwildLocalKind, String> =
            mapOf(SellwildLocalKind.CARS to "ok", SellwildLocalKind.LOCAL to "mto"),
        code: String = "examplepub",
    ) {
        val reads = SellwildSliceReads().also { for ((kind, why) in reads) it.note(kind, why) }
        val store = MapStore()
        val sink = ListSink()
        val steps = SellwildSliceSteps(store)
        val tags = SellwildLocalTags().apply {
            tag(listOf(car1), SellwildLocalKind.CARS, "examplecars-tx-a")
            tag(listOf(sports1), SellwildLocalKind.LOCAL, "sports-tx-1")
        }
        val load = SellwildFeedLoad(
            cards = listOf(feed1, slice1, car1, sports1),
            feedUrl = feedUrl,
            tag = tag,
            localTags = tags,
            sliceOfListing = mapOf("10" to "s-a1"),
            sliceReads = this.reads,
            hasCarLanes = hasCarLanes,
        )
        val config =
            SellwildConfig(
                partnerCode = code,
                listingsUrl = feedUrl,
                slug = "examplepub-app",
                remoteJson = remote
            )
        val session = SellwildFeedSession(
            load,
            config,
            steps,
            sink,
            uid,
            linkId = { it },
        )
    }

    @Test
    fun `a drawn card sends nothing - view is the surface's own event`() {
        val r = Rig()
        r.session.cardDrawn(feed1)
        r.session.cardDrawn(car1)
        assertEquals(emptyList<String>(), r.sink.sent.map { it.event })
        assertEquals("examplecars-tx-a", r.session.exposure.attributes()["pf_cf"])
    }

    @Test
    fun `a viewable card counts once per listing and moves its slice on`() {
        val r = Rig()
        r.steps.pickSlices("slices:examplepub", listOf("s-a1"), uid, 1) { 0.0 }
        r.session.cardDrawn(car1)
        r.session.cardViewable(slice1)
        r.session.cardViewable(car1)
        r.session.cardViewable(car1)
        assertEquals("1", r.store.map["_sw_slice_step:slices:examplepub"])
        val a = r.session.exposure.attributes()
        assertEquals("1", a["pf_cs"])
        assertEquals("examplecars-tx-a", a["pf_cf"])
        assertEquals("ok", a["pf_cr"])
        assertEquals("mto", a["pf_lr"])
        assertEquals("examplepub", a["pf_fc"])
    }

    @Test
    fun `taps open the web's link, count the click and send it`() {
        val r = Rig()
        r.session.cardDrawn(car1)
        r.session.cardDrawn(sports1)
        assertEquals(
            "https://sellwild.com/product/1?p=examplepub&utm_source=examplepub&sw=${SellwildFeedHash.feedTag(
                "slices",
                "s-a1",
                "r1"
            )}&sw_wuid=$uid",
            r.session.tap(feed1),
        )
        assertEquals("https://www.dealer.example/v?id=1&tag=examplepub", r.session.tap(car1))
        assertEquals("${ExampleLinkRules.CLICK_URL}https%3A%2F%2Fshop.example%2Fp", r.session.tap(sports1))
        assertEquals("one event per tap", listOf("click", "clickDealer", "click"), r.sink.sent.map { it.event })
        assertEquals(listOf("1", "c1", "s1"), r.sink.sent.map { it.label })
        assertTrue(r.sink.sent.all { it.attributes["target"] == "listing" })
        assertEquals("31", r.sink.sent[1].attributes["dataSourceId"])
        assertEquals("s-a1", r.sink.sent[0].attributes["swr"])
        r.session.cardViewable(feed1)
        val a = r.session.exposure.attributes()
        assertEquals("1", a["pf_fk"])
        assertEquals("0", a["pf_fo"])
        assertEquals("1", a["pf_ck"])
        assertEquals("1", a["pf_co"])
        assertEquals("1", a["pf_lk"])
        assertEquals("1", a["pf_lo"])
    }

    @Test
    fun `with no link rules taps open links as they are and send click`() {
        val r = Rig(remote = "{}")
        assertEquals(SellwildLinkRules.NONE, r.session.linkRules)
        assertEquals("https://www.dealer.example/v?id=1", r.session.tap(car1))
        assertEquals("https://shop.example/p?utm_x=1", r.session.tap(sports1))
        assertEquals(listOf("click", "click"), r.sink.sent.map { it.event })
    }

    @Test
    fun `a refused link is reported and opens the product page`() {
        val r = Rig()
        val url = r.session.tap(listing("9", url = "javascript:alert(1)"))!!
        assertTrue(url.startsWith("https://sellwild.com/product/9?"))
        assertTrue(url.endsWith("&sw_wuid=$uid"))
        assertEquals(1, r.sink.failures(SellwildListingLinks.INVALID).size)
        assertEquals(url, r.session.urlFor(listing("9", url = "javascript:alert(1)")))
    }

    @Test
    fun `feedView goes once, with the feed fields only after a card was seen`() {
        val r = Rig()
        r.session.finish()
        // The read codes go even when no card was seen; the feed fields do not.
        val unseen = r.sink.sent.single { it.event == "feedView" }.attributes
        assertEquals("mto", unseen["pf_lr"])
        assertFalse(unseen.containsKey("pf_fx"))
        val seen = Rig()
        seen.session.cardViewable(feed1)
        seen.session.finish()
        seen.session.finish()
        val views = seen.sink.sent.filter { it.event == "feedView" }
        assertEquals(1, views.size)
        assertEquals("slices", views[0].attributes["pf_fx"])
        assertEquals("r1", views[0].attributes["pf_fv"])
    }

    @Test
    fun `a finish with nothing to say sends nothing and leaves the feedView for later`() {
        val r = Rig(reads = emptyMap())
        // The reader opens the feed, leaves within a second and comes back.
        r.session.finish()
        assertEquals(emptyList<String>(), r.sink.sent.map { it.event })

        r.session.cardViewable(feed1)
        r.session.tap(feed1)
        r.session.finish()
        r.session.finish()
        val sent = r.sink.sent.single { it.event == "feedView" }.attributes
        assertEquals("slices", sent["pf_fx"])
        assertEquals("1", sent["pf_fk"])
    }

    @Test
    fun `local files that answer later join the same load's counts`() {
        val r = Rig(reads = emptyMap())
        r.session.cardViewable(feed1)
        r.session.tap(feed1)
        val slices = r.session.exposure.attributes()
        assertNull(slices["pf_cr"])

        // The loader notes why, tags the cars and mixes them in while the first cards are up.
        r.reads.note(SellwildLocalKind.CARS, "ok")
        r.session.mixIn(r.load.showing(listOf(feed1, car1, slice1)))
        r.session.cardViewable(car1)
        r.session.finish()

        val sent = r.sink.sent.single { it.event == "feedView" }.attributes
        assertEquals("the load has one tag", "s-a1", sent["pf_fr"])
        assertEquals("the tap before it still counts", "1", sent["pf_fk"])
        assertEquals("ok", sent["pf_cr"])
        assertEquals("examplecars-tx-a", sent["pf_cf"])
        assertEquals("1", sent["pf_cs"])
    }

    @Test
    fun `a reader who leaves before the mix still says why, as far as it is known`() {
        val r = Rig(reads = emptyMap())
        r.session.cardViewable(feed1)
        r.reads.note(SellwildLocalKind.CARS, "mto")
        r.session.leave()
        assertEquals("mto", r.sink.sent.single().attributes["pf_cr"])
    }

    @Test
    fun `pf_ids names the listings seen, in order, once each, without the house cards`() {
        val r = Rig()
        r.session.cardViewable(slice1)
        r.session.cardViewable(listing("77"), inHouseCard = true)
        r.session.cardViewable(feed1)
        r.session.cardViewable(slice1)
        r.session.cardViewable(car1)
        assertEquals("a car's id here is not a number", "10,1", r.session.exposure.attributes()["pf_ids"])
    }

    @Test
    fun `a listing with nothing to open counts its tap and opens nothing`() {
        val r = Rig()
        val bare = listing("")
        assertNull(r.session.tap(bare))
        r.session.cardViewable(feed1)
        assertEquals("1", r.session.exposure.attributes()["pf_fk"])
        assertTrue("no id, no click event", r.sink.sent.isEmpty())
    }

    @Test
    fun `a tapped or viewable car counts for its file with no draw before it`() {
        val r = Rig()
        r.session.tap(car1)
        r.session.cardViewable(sports1)
        val a = r.session.exposure.attributes()
        assertEquals("1", a["pf_ck"])
        assertEquals("1", a["pf_ls"])
    }

    @Test
    fun `clicks and links carry the partner code in lower case`() {
        val r = Rig(code = " ExamplePub ")
        assertTrue(
            r.session.urlFor(feed1).startsWith("https://sellwild.com/product/1?p=examplepub&utm_source=examplepub&")
        )
        r.session.tap(feed1)
        assertEquals("examplepub", r.sink.sent.single().attributes["code"])
    }

    @Test
    fun `leaving sends the feedView only once something was seen or tapped`() {
        val r = Rig()
        r.session.cardDrawn(car1)
        r.session.leave()
        assertEquals("a pf_cr alone waits", emptyList<String>(), r.sink.sent.map { it.event })
        r.session.cardViewable(car1)
        r.session.leave()
        r.session.leave()
        val sent = r.sink.sent.single().attributes
        assertEquals("ok", sent["pf_cr"])
        assertEquals("1", sent["pf_cs"])

        val tapped = Rig()
        tapped.session.cardDrawn(car1)
        tapped.session.tap(car1)
        tapped.session.leave()
        assertEquals("1", tapped.sink.sent.single { it.event == "feedView" }.attributes["pf_ck"])
    }

    @Test
    fun `car cards and slice cards beside them take the car look`() {
        val r = Rig()
        assertEquals(SellwildCardLook(true, "Austin, TX"), r.session.look(car1))
        assertEquals(SellwildCardLook(true, null), r.session.look(slice1))
        assertEquals(SellwildCardLook(false, null), r.session.look(feed1))
        assertEquals(SellwildCardLook(false, null), r.session.look(sports1))
        val noLanes = Rig(hasCarLanes = false)
        assertFalse(noLanes.session.look(slice1).carLook)
        assertNull(noLanes.session.look(listing("x", place = "Austin, TX")).place)
    }
}
