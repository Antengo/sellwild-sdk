package com.sellwild.sdk

import com.sellwild.sdk.SellwildFirstAdViewedGuard.Surface
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Unit tests for the events in SellwildSurfaceEvents.kt. */
class SellwildSurfaceEventsTest {

    @Test
    fun `view goes once per surface`() {
        val guard = SellwildFirstAdViewedGuard(Surface.FEED)
        assertNull("an ad row can't send the feed's view", guard.viewEvent(Surface.AD))
        assertEquals(
            SellwildEventFields("view", attributes = mapOf("surface" to "feed", "view_id" to guard.viewId)),
            guard.viewEvent(Surface.FEED),
        )
        assertNull("a reload is not a new view", guard.viewEvent(Surface.FEED))
    }

    @Test
    fun `firstAdViewed goes once and matches its view`() {
        val guard = SellwildFirstAdViewedGuard(Surface.FEED)
        val view = guard.viewEvent(Surface.FEED)
        val events = guard.auctionStartEvents()
        assertEquals(listOf("firstAdViewed"), events.map { it.event })
        assertEquals(view?.attributes, events.first().attributes)
        assertTrue("later rows and refreshes send nothing", guard.auctionStartEvents().isEmpty())
    }

    @Test
    fun `an auction before load sends the missing view first`() {
        val guard = SellwildFirstAdViewedGuard(Surface.FEED)
        val events = guard.auctionStartEvents()
        assertEquals(listOf("view", "firstAdViewed"), events.map { it.event })
        assertEquals(listOf("feed", "feed"), events.map { it.attributes?.get("surface") })
        assertNull("load() doesn't send it again", guard.viewEvent(Surface.FEED))
    }

    @Test
    fun `viewSeen and listingsError go once`() {
        val guard = SellwildFirstAdViewedGuard()
        assertEquals("viewSeen", guard.seenEvent()?.event)
        assertNull(guard.seenEvent())
        assertEquals("offline", guard.listingsErrorEvent("offline")?.action)
        assertNull(guard.listingsErrorEvent("offline"))
    }

    @Test
    fun `each surface has its own id`() {
        assertNotEquals(SellwildFirstAdViewedGuard().viewId, SellwildFirstAdViewedGuard().viewId)
    }

    @Test
    fun `houseAdImpression goes once per row and listing`() {
        val guard = SellwildFirstAdViewedGuard(Surface.FEED)
        fun house(row: Int, listing: String?) = guard.houseAdImpression(row, "zone", 300, 250, listing)
        assertEquals(
            SellwildEventFields(
                "houseAdImpression",
                "listing",
                "zone",
                mapOf(
                    "surface" to "feed",
                    "view_id" to guard.viewId,
                    "size" to "300x250",
                    "row" to "3",
                    "listingId" to "42",
                ),
            ),
            house(3, "42"),
        )
        assertEquals("image", house(3, null)?.action)
        assertEquals("image", house(6, null)?.action)
        // The holder scrolls back to rows it already showed.
        assertNull(house(3, null))
        assertNull(house(6, null))
        assertNull(house(3, "42"))
    }

    @Test
    fun `detail is off unless set`() {
        fun percent(json: String) = SellwildEventDetail.percent("{\"MOBILE_EVENTS_DETAIL\": $json}")
        assertEquals(0.0, SellwildEventDetail.percent(null), 0.0)
        assertEquals(0.0, SellwildEventDetail.percent("{}"), 0.0)
        val offs = listOf("null", "false", "0", "\"0\"", "\"off\"", "\"\"", "-5")
        for (off in offs) assertEquals(off, 0.0, percent(off), 0.0)
        val alls = listOf("true", "\"true\"", "100", "\"100\"", "250")
        for (all in alls) assertEquals(all, 100.0, percent(all), 0.0)
        assertEquals("1 is one percent, not on", 1.0, percent("1"), 0.0)
        assertEquals(2.5, percent("\"2.5\""), 0.0)
    }

    @Test
    fun `detail samples whole installs`() {
        // The same numbers as iOS, so a percent means the same installs.
        assertEquals(29.78, SellwildEventDetail.bucket("install-a"), 0.0)
        assertEquals(53.59, SellwildEventDetail.bucket("INSTALL-B"), 0.0)
        // Off reads no id: an id is a read of storage.
        assertFalse(SellwildEventDetail.isOn(null) { error("not asked for") })
        assertTrue(SellwildEventDetail.isOn("{\"MOBILE_EVENTS_DETAIL\": 100}") { "install-a" })
        assertEquals(500.0, (0 until 5000).count { SellwildEventDetail.bucket("install-$it") < 10 }.toDouble(), 100.0)
    }

    @Test
    fun `seen means half of the view or half of the screen`() {
        fun seen(w: Int, h: Int, viewW: Int, viewH: Int) = SellwildSeenWatch.isSeen(w, h, viewW, viewH, 400, 800)
        assertTrue(seen(300, 125, 300, 250))
        assertFalse(seen(300, 124, 300, 250))
        assertTrue(seen(400, 400, 400, 5000))
        assertFalse(seen(400, 399, 400, 5000))
        assertFalse("not laid out yet", seen(0, 0, 0, 0))
    }

    @Test
    fun `clicks say what was clicked`() {
        // A house ad's listing: the feed card's one event, with no feed tag.
        val listing = SellwildListing(id = "42", status = "1", title = "Bike", dataSourceId = "31")
        fun click(of: SellwildListing) =
            SellwildFeedEvents.click(of, "acme-acme", "acme", tag = null, rules = SellwildLinkRules.NONE)
        val sent = click(listing)
        assertEquals("click" to "42", sent?.event to sent?.label)
        assertEquals("listing", sent?.attributes?.get("target"))
        assertEquals("31", sent?.attributes?.get("dataSourceId"))
        assertNull(click(listing.copy(id = "")))
        assertEquals(
            SellwildEventFields("click", "bidder", "zone", mapOf("target" to "ad")),
            SellwildSurfaceEvents.adClick("zone", "bidder"),
        )
    }

    @Test
    fun `an install outside the percent sends no detail`() {
        // install-a is in bucket 29.78.
        assertFalse(SellwildEventDetail.isOn("{\"MOBILE_EVENTS_DETAIL\": 29}") { "install-a" })
        assertTrue(SellwildEventDetail.isOn("{\"MOBILE_EVENTS_DETAIL\": 30}") { "install-a" })
    }

    @Test
    fun `an ad with no zone clicks with an empty label`() {
        assertEquals("", SellwildSurfaceEvents.adClick(null).label)
    }
}
