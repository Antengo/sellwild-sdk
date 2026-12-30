package com.sellwild.sdk

import com.sellwild.sdk.failures.FailureEvent
import com.sellwild.sdk.failures.FailureSink
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** A [SellwildKeyValueStore] over a map, that can be made to throw. */
internal class MapStore(
    val map: MutableMap<String, String> = HashMap(),
    var failReads: Boolean = false,
    var failWrites: Boolean = false,
) : SellwildKeyValueStore {
    override fun getString(key: String): String? {
        check(!failReads) { "read" }
        return map[key]
    }

    override fun putString(key: String, value: String) {
        check(!failWrites) { "write" }
        map[key] = value
    }
}

/**
 * An [SellwildEventSink] that keeps what it gets, and the logFailure sink from its creation
 * on: it resets logFailure ([SellwildFailures.resetForTests]) and binds itself, so the
 * failures the feed code logs land in [sent] too, as `clientFailure` events.
 */
internal class ListSink : SellwildEventSink, FailureSink {
    data class Sent(val event: String, val action: String?, val label: String?, val attributes: Map<String, String>)

    val sent = mutableListOf<Sent>()

    override val uid: String = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"

    init {
        SellwildFailures.resetForTests()
        SellwildFailures.bind(this)
    }

    override fun send(event: String, action: String?, label: String?, attributes: Map<String, String>) {
        sent += Sent(event, action, label, attributes)
    }

    override fun push(event: FailureEvent, flushNow: Boolean) {
        sent += Sent(event.event, event.action, event.label, event.attributes)
    }

    fun failures(code: String) = sent.filter { it.event == "clientFailure" && it.action == code }
}

/** The step store, feed failures, exposure, events and viewable rule (spec sections 2.3, 6, 7, 9). */
class SellwildFeedStateTest {

    private val uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    private val ids = listOf("s-a1", "s-b2", "s-c3", "s-d4", "s-e5")

    private fun steps(store: MapStore = MapStore()) = SellwildSliceSteps(store)

    // ── Step store ───────────────────────────────────────────────────────────

    @Test
    fun `a step reads as a whole number above 0, else 0`() {
        val store = MapStore()
        val s = steps(store)
        for ((stored, read) in listOf(
            null to 0L,
            "3" to 3L,
            " 7 " to 7L,
            "0" to 0L,
            "-2" to 0L,
            "2.5" to 0L,
            "abc" to 0L,
            "" to 0L
        )) {
            if (stored == null) store.map.remove("_sw_slice_step:k") else store.map["_sw_slice_step:k"] = stored
            assertEquals("$stored", read, s.readStep("k"))
        }
    }

    @Test
    fun `the reader's place picks the slices, and a seen slice moves it once`() {
        val store = MapStore()
        val s = steps(store)
        // sliceStart(5, uid) is 3 (vectors).
        assertEquals(listOf("s-d4", "s-e5"), s.pickSlices("slices:examplepub", ids, uid, 2) { error("rng") })
        s.noteSeen("s-d4")
        s.noteSeen("s-d4")
        s.noteSeen("s-zz") // not picked: nothing
        assertEquals("1", store.map["_sw_slice_step:slices:examplepub"])
        s.noteSeen("s-e5")
        assertEquals("2", store.map["_sw_slice_step:slices:examplepub"])
        // The next load starts past them.
        assertEquals(listOf("s-a1"), steps(store).pickSlices("slices:examplepub", ids, uid, 1) { error("rng") })
    }

    @Test
    fun `the step wraps at a billion`() {
        val store = MapStore(mutableMapOf("_sw_slice_step:k" to "999999999"))
        val s = steps(store)
        s.pickSlices("k", ids, uid, 1) { 0.0 }
        s.noteSeen(s.pickSlices("k", ids, uid, 1) { 0.0 }[0])
        assertEquals("0", store.map["_sw_slice_step:k"])
    }

    @Test
    fun `no reader id starts at random and keeps no place`() {
        val store = MapStore(mutableMapOf("_sw_slice_step:k" to "1"))
        val s = steps(store)
        assertEquals(listOf("s-c3"), s.pickSlices("k", ids, null, 1) { 0.5 })
        s.noteSeen("s-c3")
        assertEquals("1", store.map["_sw_slice_step:k"])
    }

    @Test
    fun `storage that throws reads as 0 and is reported, never thrown`() {
        val store = MapStore(failReads = true)
        val sink = ListSink()
        val s = steps(store)
        assertEquals(listOf("s-d4"), s.pickSlices("k", ids, uid, 1) { 0.0 })
        assertEquals(1, sink.failures("storage.read.exception").size)
        store.failReads = false
        store.failWrites = true
        s.noteSeen("s-d4")
        assertEquals(1, sink.failures("storage.write.exception").size)
        val attrs = sink.failures("storage.write.exception")[0]
        assertEquals("storage", attrs.label)
        assertEquals("slice_step", attrs.attributes["ctx.op"])
        // No store at all: 0, nothing written, nothing reported.
        val none = SellwildSliceSteps(null)
        assertEquals(0L, none.readStep("k"))
    }

    @Test
    fun `the numbered file is the reader's place over the files`() {
        val store = MapStore(mutableMapOf("_sw_slice_step:sports:tx" to "2"))
        val s = steps(store)
        // sliceStart(100, uid) is 83 (vectors): 1 + (83 + 2) % 100.
        assertEquals(86, s.pickNumberedFile("sports:tx", 100, uid, { "tx-$it" }) { error("rng") })
        s.noteSeen("tx-86")
        assertEquals("3", store.map["_sw_slice_step:sports:tx"])
        assertEquals(51, s.pickNumberedFile("sports:tx", 100, null, { "tx-$it" }) { 0.5 })
        assertEquals(1, s.pickNumberedFile("sports:tx", 0, uid, { null }) { 0.5 })
    }

    // ── Feed failures (spec section 9, through logFailure) ────────────────────

    @Test
    fun `a feed failure is a clientFailure warning with ctx attributes, nulls left out`() {
        val sink = ListSink()
        SellwildFailures.setContext { it.copy(partnerCode = "examplepub") }
        logFeedWarning(
            SellwildFailureCode.FEED_SLICE_MISSING,
            SellwildFailureComponent.FEED,
            "slice not used (timeout)",
            mapOf("reason" to "timeout", "file" to "examplepub.json", "ms" to 1501L, "none" to null),
            httpStatus = 503,
        )
        val e = sink.sent.single()
        assertEquals("clientFailure", e.event)
        assertEquals("feed.slice.missing", e.action)
        assertEquals("feed", e.label)
        assertEquals("examplepub", e.attributes["code"])
        assertEquals("android", e.attributes["client"])
        assertEquals("warn", e.attributes["severity"])
        assertEquals("slice not used (timeout)", e.attributes["msg"])
        assertEquals("503", e.attributes["httpStatus"])
        assertEquals("timeout", e.attributes["ctx.reason"])
        assertEquals("examplepub.json", e.attributes["ctx.file"])
        assertEquals("1501", e.attributes["ctx.ms"])
        assertFalse(e.attributes.containsKey("ctx.none"))
    }

    @Test
    fun `a feed failure goes through the logFailure gate`() {
        val sink = ListSink()
        repeat(5) { logFeedWarning(SellwildFailureCode.FEED_SLICE_MISSING, SellwildFailureComponent.FEED, "m") }
        // The same failure again within a minute is folded into the first (FAILURES.md 5).
        assertEquals(1, sink.failures("feed.slice.missing").size)
        SellwildFailures.resetForTests()
    }

    // ── Exposure and events ──────────────────────────────────────────────────

    @Test
    fun `nothing seen sends no feedView`() {
        val e =
            SellwildFeedExposure(
                SellwildFeedTag.base("d0"),
                "https://cache.sellwild.com/listings-img-data-sm-examplepub"
            )
        assertEquals(emptyMap<String, String>(), e.attributes())
        assertNull(SellwildFeedEvents.feedView(e, "examplepub"))
    }

    @Test
    fun `the feed fields once a card was seen`() {
        val e =
            SellwildFeedExposure(
                SellwildFeedTag.base("d0"),
                "https://cache.sellwild.com/listings-img-data-sm-examplepub"
            )
        e.noteFeedSeen()
        e.noteFeedClick(true)
        e.noteFeedClick(false)
        assertEquals(
            mapOf(
                "pf_fx" to "base",
                "pf_fr" to "control",
                "pf_fv" to "d0",
                "pf_fc" to "examplepub",
                "pf_fk" to "2",
                "pf_fo" to "1"
            ),
            e.attributes(),
        )
        val view = SellwildFeedEvents.feedView(e, "examplepub")!!
        assertEquals("feedView", view.event)
        assertEquals("examplepub", view.attributes["code"])
        assertEquals("1", view.attributes["pf_fo"])
    }

    @Test
    fun `a slice reader's feed code is the pub, a fallback has no rv`() {
        val slice =
            SellwildFeedExposure(
                SellwildFeedTag("slices", "s-a1", "r1", "examplepub"),
                "https://cache.sellwild.com/listings-img-data-sm-avif-other"
            )
        slice.noteFeedSeen()
        assertEquals("examplepub", slice.attributes()["pf_fc"])
        val fallback =
            SellwildFeedExposure(
                SellwildFeedTag("slices", "fallback"),
                "https://cache.sellwild.com/listings-img-data-sm"
            )
        fallback.noteFeedSeen()
        assertFalse(fallback.attributes().containsKey("pf_fv"))
        assertEquals("_main", fallback.attributes()["pf_fc"])
        val untagged = SellwildFeedExposure(null, "https://cache.sellwild.com/listings-img-data-sm")
        untagged.noteFeedSeen()
        assertEquals("base", untagged.attributes()["pf_fx"])
    }

    @Test
    fun `local files count per kind, extras as file seen clicks offsite`() {
        val reads = SellwildSliceReads()
        val e = SellwildFeedExposure(null, "u", reads)
        reads.note(SellwildLocalKind.CARS, "mto")
        reads.note(SellwildLocalKind.CARS, "ok")
        reads.note(SellwildLocalKind.LOCAL, "s404")
        e.noteLocalDrawn(SellwildLocalKind.CARS, "examplecars-tx-1")
        e.noteLocalDrawn(SellwildLocalKind.CARS, "examplecars-tx-1")
        e.noteLocalSeen(SellwildLocalKind.CARS, "examplecars-tx-1", "c1")
        e.noteLocalSeen(SellwildLocalKind.CARS, "examplecars-tx-1", "c1")
        e.noteLocalSeen(SellwildLocalKind.CARS, "examplecars-tx-1", "c2")
        e.noteLocalClick(SellwildLocalKind.CARS, "examplecars-tx-1", true)
        for (n in 2..7) e.noteLocalDrawn(SellwildLocalKind.CARS, "examplecars-tx-$n")
        e.noteLocalSeen(SellwildLocalKind.CARS, "examplecars-tx-2", "c3")
        e.noteLocalClick(SellwildLocalKind.CARS, "examplecars-tx-3", false)
        e.noteLocalSeen(SellwildLocalKind.CARS, "examplecars-tx-6", "c9") // past the 4 extras: not counted
        e.noteLocalClick(SellwildLocalKind.LOCAL, "tx", true) // not drawn: not counted
        assertEquals(
            mapOf(
                "pf_cr" to "ok",
                "pf_cf" to "examplecars-tx-1",
                "pf_cs" to "2",
                "pf_ck" to "1",
                "pf_co" to "1",
                "pf_cx" to "examplecars-tx-2:1:0:0,examplecars-tx-3:0:1:0",
                "pf_lr" to "s404",
            ),
            e.attributes(),
        )
    }

    @Test
    fun `pf_ids has ids of 1 to 20 digits, each once, at most 40, right after the clicks`() {
        val e = SellwildFeedExposure(null, "u")
        e.noteFeedSeen()
        listOf("7", "x1", "", "123456789012345678901", "12345678901234567890", "7", "-4", "1.5", " 8")
            .forEach(e::noteListingSeen)
        assertEquals("7,12345678901234567890", e.attributes()["pf_ids"])
        assertEquals(listOf("pf_fx", "pf_fr", "pf_fc", "pf_fk", "pf_fo", "pf_ids"), e.attributes().keys.toList())
        for (n in 100..200) e.noteListingSeen("$n")
        val ids = e.attributes().getValue("pf_ids").split(",")
        assertEquals(40, ids.size)
        assertEquals("the first ones seen", "137", ids.last())
    }

    @Test
    fun `counts stop at 9999`() {
        val e = SellwildFeedExposure(null, "u")
        e.noteFeedSeen()
        repeat(10_050) { e.noteFeedClick(false) }
        assertEquals("9999", e.attributes()["pf_fk"])
    }

    @Test
    fun `click events`() {
        val tag = SellwildFeedTag("slices", "s-a1", "", "examplepub")
        val click = SellwildFeedEvents.click(
            SellwildListing(id = "9", status = "1", title = "t"),
            "examplepub-app",
            "examplepub",
            tag,
            ExampleLinkRules.rules(),
        )!!
        assertEquals("click", click.event)
        assertEquals("9", click.label)
        assertEquals(
            mapOf(
                "target" to "listing",
                "widgetType" to "app",
                "widgetName" to "examplepub-app",
                "code" to "examplepub",
                "version" to SellwildSDK.SDK_VERSION,
                "release" to SellwildSDK.SDK_VERSION,
                "swx" to "slices",
                "swr" to "s-a1",
            ),
            click.attributes,
        )
        val dealerListing = SellwildListing(id = "9", status = "1", title = "t", dataSourceId = "31")
        val dealer = SellwildFeedEvents.click(dealerListing, "", "examplepub", null, ExampleLinkRules.rules())!!
        assertEquals("clickDealer", dealer.event)
        assertEquals("31", dealer.attributes["dataSourceId"])
        // No dealer rule: a dealer data source tap is a plain click.
        assertEquals(
            "click",
            SellwildFeedEvents.click(dealerListing, "", "examplepub", null, SellwildLinkRules.NONE)!!.event,
        )
        assertFalse(dealer.attributes.containsKey("widgetName"))
        val noId = SellwildListing(id = "", status = "1", title = "t")
        assertNull(SellwildFeedEvents.click(noId, "", "p", null, SellwildLinkRules.NONE))
    }

    // ── Viewable rule ────────────────────────────────────────────────────────

    @Test
    fun `half on screen for a second, once per card`() {
        val v = SellwildViewability()
        assertEquals(emptyList<String>(), v.update(0, mapOf("a" to 0.5, "b" to 0.49), true))
        assertTrue(v.pending())
        assertEquals(emptyList<String>(), v.update(999, mapOf("a" to 0.6, "b" to 1.0), true))
        assertEquals(listOf("a"), v.update(1000, mapOf("a" to 0.6, "b" to 1.0), true))
        assertEquals(listOf("b"), v.update(1999, mapOf("a" to 1.0, "b" to 1.0), true))
        assertEquals(emptyList<String>(), v.update(5000, mapOf("a" to 1.0, "b" to 1.0), true))
        assertFalse(v.pending())
        v.reset()
        v.update(6000, mapOf("a" to 1.0), true)
        assertEquals(listOf("a"), v.update(7000, mapOf("a" to 1.0), true))
    }

    @Test
    fun `the second must be continuous and in the foreground`() {
        val v = SellwildViewability()
        v.update(0, mapOf("a" to 1.0), true)
        v.update(500, mapOf("a" to 0.2), true) // dropped below half
        assertEquals(emptyList<String>(), v.update(1200, mapOf("a" to 1.0), true))
        v.update(1500, emptyMap(), true) // scrolled away
        v.update(1600, mapOf("a" to 1.0), true)
        v.update(2000, mapOf("a" to 1.0), false) // app in the background
        assertEquals(emptyList<String>(), v.update(2700, mapOf("a" to 1.0), true))
        assertEquals(listOf("a"), v.update(3700, mapOf("a" to 1.0), true))
    }

    @Test
    fun `visible share`() {
        assertEquals(0.5, SellwildViewability.share(100, 200, 100, 100), 1e-9)
        assertEquals(1.0, SellwildViewability.share(100, 200, 150, 300), 1e-9)
        assertEquals(0.0, SellwildViewability.share(0, 200, 10, 10), 1e-9)
    }

    // ── Reader id ────────────────────────────────────────────────────────────

    @Test
    fun `a stored reader id is kept lower-case`() {
        assertEquals(
            "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10",
            SellwildEventQueue.normalizeUid(" 2F1C6A0E-8F4B-4C3E-9D2A-1B7E5C9A3F10 ")
        )
        assertNull(SellwildEventQueue.normalizeUid(null))
        assertNull(SellwildEventQueue.normalizeUid("  "))
    }

    // ── JS value readers ─────────────────────────────────────────────────────

    @Test
    fun `js values`() {
        assertEquals(0.0, SellwildJs.number(org.json.JSONObject.NULL), 0.0)
        assertEquals(1.0, SellwildJs.number(true), 0.0)
        assertTrue(SellwildJs.number("1.5f").isNaN())
        assertTrue(SellwildJs.number(listOf(1)).isNaN())
        assertNull(SellwildJs.numeric(Double.NaN))
        assertNull(SellwildJs.numeric(true))
        assertNull(SellwildJs.remoteValue("not json", "A"))
        assertNull(SellwildJs.remoteValue("""{"A":null}""", "A"))
        assertEquals(true, SellwildJs.remoteValue("""{"A":true}""", "A"))
    }
}
