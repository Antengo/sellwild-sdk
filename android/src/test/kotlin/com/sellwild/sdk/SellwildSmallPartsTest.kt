package com.sellwild.sdk

import com.sellwild.sdk.SellwildAdSizes.Size
import com.sellwild.sdk.core.ListingsParser
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Guards of small readers the feed relies on. */
class SellwildSmallPartsTest {

    @Test
    fun `a photo entry that is not an object is skipped, and a non-text place is none`() {
        val listing = ListingsParser.parseListing(
            JSONObject("""{"id":"1","title":"t","photos":["x",{"url":"https://img.example/1.jpg"}],"locationText":5}""")
        )
        assertEquals(listOf("https://img.example/1.jpg"), listing.photos.map { it.url })
        assertNull(listing.locationText)
    }

    @Test
    fun `a slice of 0 is the un-numbered file`() {
        assertEquals(
            "https://c.example/x-tx.json",
            SellwildLocalizedListings.buildCacheUrl("https://c.example", "x-{state}.json", "TX", 0),
        )
        assertEquals(
            "https://c.example/x-tx-2.json",
            SellwildLocalizedListings.buildCacheUrl("https://c.example", "x-{state}.json", "TX", 2),
        )
    }

    @Test
    fun `a card with no height has no visible share`() {
        assertEquals(0.0, SellwildViewability.share(100, 0, 10, 10), 0.0)
    }

    @Test
    fun `an empty tablet size list on a tablet falls back to the zone's sizes`() {
        val obj = JSONObject("""{"BANNER_SIZES_TABLET": "", "BANNER_SIZES": ["320x50"]}""")
        assertEquals(listOf(Size(320, 50)), SellwildAdSizes.remoteSizes(obj, "1", isTablet = true).value)
    }
}
