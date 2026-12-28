package com.sellwild.sdk

import com.sellwild.sdk.SellwildFirstAdViewedGuard.Surface
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Unit tests for the events in SellwildSurfaceEvents.kt. */
class SellwildSurfaceEventsTest {

    @Test
    fun `view goes once per surface`() {
        val guard = SellwildFirstAdViewedGuard()
        val view = guard.viewEvent(Surface.FEED)
        assertEquals("view", view?.event)
        assertEquals("feed", view?.attributes?.get("surface"))
        assertNull("a reload is not a new view", guard.viewEvent(Surface.FEED))
        assertNull("an ad row in a feed sends no view of its own", guard.viewEvent(Surface.AD))
    }

    @Test
    fun `firstAdViewed goes once and matches its view`() {
        val guard = SellwildFirstAdViewedGuard()
        val view = guard.viewEvent(Surface.FEED)
        val first = guard.auctionStartEvent()
        assertEquals("firstAdViewed", first?.event)
        assertEquals(view?.attributes, first?.attributes)
        assertNull("later rows and refreshes send nothing", guard.auctionStartEvent())
    }

    @Test
    fun `each surface has its own id`() {
        assertNotEquals(SellwildFirstAdViewedGuard().viewId, SellwildFirstAdViewedGuard().viewId)
    }

    @Test
    fun `houseAdImpression names the listing or the image`() {
        assertEquals(
            SellwildEventFields(
                "houseAdImpression", "listing", "zone", mapOf("size" to "300x250", "listingId" to "42"),
            ),
            SellwildSurfaceEvents.houseAdImpression("zone", 300, 250, "42"),
        )
        assertEquals(
            SellwildEventFields("houseAdImpression", "image", "zone", mapOf("size" to "300x250")),
            SellwildSurfaceEvents.houseAdImpression("zone", 300, 250, null),
        )
    }

    @Test
    fun `clicks say what was clicked`() {
        val listing = SellwildListing(id = "42", status = "1", title = "Bike", dataSourceId = "31")
        assertEquals(
            SellwildEventFields(
                "click", label = "42", attributes = mapOf("target" to "listing", "dataSourceId" to "31"),
            ),
            SellwildSurfaceEvents.listingClick(listing),
        )
        assertNull(SellwildSurfaceEvents.listingClick(listing.copy(id = "")))
        assertEquals(
            SellwildEventFields("click", "bidder", "zone", mapOf("target" to "ad")),
            SellwildSurfaceEvents.adClick("zone", "bidder"),
        )
    }
}
