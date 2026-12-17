package com.sellwild.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The tap URL branches the vectors do not reach (spec/FEED-PARITY.md section 5). */
class SellwildListingLinksTest {

    private val links = SellwildListingLinks
    private val code = "examplepub"

    private fun url(
        input: SellwildListingLinks.Input,
        bh: String? = null,
        tracker: Any? = null,
        tag: SellwildFeedTag? = null,
    ) =
        links.listingUrl(input, tag, code, bh, tracker)

    @Test
    fun `web links and refused schemes`() {
        assertTrue(links.isWebLink("https://example.com"))
        assertTrue(links.isWebLink("HTTP://example.com"))
        assertTrue(links.isWebLink("/relative/path"))
        assertFalse(links.isWebLink("javascript:alert(1)"))
        assertFalse(links.isWebLink(" JavaScript:alert(1)"))
        assertFalse(links.isWebLink("java\tscript:alert(1)"))
        assertFalse(links.isWebLink("data:text/html,x"))
        assertFalse(links.isWebLink("intent://x#Intent;end"))
    }

    @Test
    fun `a refused link opens the product page and reports invalid`() {
        val r = url(SellwildListingLinks.Input("9", url = "intent://x"))
        assertTrue(r.url.startsWith("https://sellwild.com/product/9?p=examplepub&utm_source=examplepub&sw="))
        assertEquals(listOf(links.INVALID), r.failures.map { it.first })
    }

    @Test
    fun `a relative link with a tag setting stays untagged and reports invalid`() {
        val r = url(SellwildListingLinks.Input("9", url = "/item/9"), bh = "bh-1")
        assertEquals("/item/9", r.url)
        assertEquals(listOf(links.INVALID), r.failures.map { it.first })
    }

    @Test
    fun `a tag setting replaces an existing tag and keeps the fragment`() {
        val r = url(SellwildListingLinks.Input("9", url = "https://EXAMPLE.com?tag=a&x=1&tag=b#top"), bh = "new tag")
        assertEquals("https://example.com/?tag=new+tag&x=1#top", r.url)
        assertTrue(r.failures.isEmpty())
    }

    @Test
    fun `a car dealer remote link is tagged, any other remote link is not`() {
        val dealer = SellwildListingLinks.Input("1", dataSourceId = "31", remoteUrl = "https://www.lotlinx.com/?ad=1")
        assertEquals("https://www.lotlinx.com/?ad=1&tag=examplepub", url(dealer).url)
        val other = SellwildListingLinks.Input("1", dataSourceId = "31", remoteUrl = "https://example.com/car")
        assertEquals("https://example.com/car", url(other).url)
        // remote_url only counts for data source 31.
        val notDealer = SellwildListingLinks.Input("1", dataSourceId = "7", remoteUrl = "https://example.com/car")
        assertTrue(url(notDealer).url.startsWith(SellwildListingLinks.PRODUCT_URL + "/1?"))
    }

    @Test
    fun `a dealer host look-alike is not a dealer link`() {
        assertFalse(links.isCarDealerUrl("https://lotlinx.com.evil.example/x"))
        assertFalse(links.isCarDealerUrl("https://notlotlinx.com/x"))
        assertTrue(links.isCarDealerUrl("https://a.b.lotlinx.com"))
        assertTrue(links.isCarDealerUrl("https://lotlinx.com?x=1"))
    }

    @Test
    fun `the click tracker site comes from the setting when valid`() {
        assertEquals(links.DEFAULT_TRACKER_SITE, links.trackerSite(null))
        assertEquals("123", links.trackerSite(JSONObject("""{"siteId":"123"}""")))
        assertEquals("456", links.trackerSite("""{"siteId":456}"""))
        assertEquals(links.DEFAULT_TRACKER_SITE, links.trackerSite(JSONObject("""{"siteId":"123","disabled":true}""")))
        assertEquals(links.DEFAULT_TRACKER_SITE, links.trackerSite(JSONObject("""{"siteId":"12a"}""")))
        assertEquals(links.DEFAULT_TRACKER_SITE, links.trackerSite("not json"))
    }

    @Test
    fun `a sports shop link goes through the tracker with the widget site`() {
        val r =
            url(
                SellwildListingLinks.Input("1", url = "https://sportserver.com/p?utm_a=1&UTM_b=2"),
                tracker = JSONObject("""{"siteId":"77"}""")
            )
        assertEquals("https://clk.tradedoubler.com/click?p=405617&a=77&url=https%3A%2F%2Fsportserver.com%2Fp", r.url)
    }

    @Test
    fun `a tracker link with no utm params keeps its query as written`() {
        assertEquals(
            "https://clk.tradedoubler.com/click?p=405617&a=1&url=https%3A%2F%2Fsportserver.com%2Fp%3Fa%3D%25zz",
            links.trackerClickUrl("https://sportserver.com/p?a=%zz", "1"),
        )
    }

    @Test
    fun `a sports shop product page carries tda only with the widget's own site`() {
        val sports = SellwildListingLinks.Input("5", dataSourceId = "35")
        assertTrue(url(sports, tracker = JSONObject("""{"siteId":"88"}""")).url.endsWith("&tda=88"))
        assertFalse(url(sports).url.contains("tda="))
    }

    @Test
    fun `the product page carries the feed tag`() {
        val tag = SellwildFeedTag("slices", "s-a1", "r12", code)
        assertEquals(
            "https://sellwild.com/product/15?p=examplepub&utm_source=examplepub&sw=xa99kt",
            url(SellwildListingLinks.Input("15"), tag = tag).url,
        )
        // An empty experiment or arm reads as base / control.
        assertEquals("&sw=0lfjdj", links.armQuery(SellwildFeedTag("", "", "")))
    }

    @Test
    fun `offsite means an http link off sellwild_com`() {
        assertTrue(links.isOffsite("https://www.lotlinx.com/x"))
        assertTrue(links.isOffsite("http://user@example.com:8080/x"))
        assertFalse(links.isOffsite("https://sellwild.com/product/1"))
        assertFalse(links.isOffsite("https://www.sellwild.com/product/1"))
        assertFalse(links.isOffsite("/relative"))
        assertFalse(links.isOffsite("javascript:x"))
    }

    @Test
    fun `setSearchParam edge cases`() {
        assertNull(links.setSearchParam("no-scheme", "a", "b"))
        assertEquals("mailto:x?a=b", links.setSearchParam("mailto:x", "a", "b"))
        assertEquals("mailto:x?y=1&a=b#f", links.setSearchParam("mailto:x?y=1#f", "a", "b"))
        assertEquals(
            "https://example.com/p?a=%C3%A9+%26&b=c",
            links.setSearchParam("https://example.com/p?a=x&b=c", "a", "é &")
        )
        assertEquals("https://example.com/p?flag=&a=1", links.setSearchParam("https://example.com/p?flag", "a", "1"))
        assertEquals("https://u:P@example.com/?a=1", links.setSearchParam("https://u:P@EXAMPLE.com", "a", "1"))
        assertNull(links.removeSearchParams("not a url") { true })
        assertEquals(
            "https://example.com/",
            links.removeSearchParams("https://example.com?utm_x=1") { it.startsWith("utm_") }
        )
        assertEquals("https://example.com/p?a=1", links.removeSearchParams("https://example.com/p?a=1") { false })
    }

    @Test
    fun `encodeURIComponent keeps the unreserved set`() {
        assertEquals("aZ09-_.!~*'()%20%2F%3F%26%3D%C3%A9", links.encodeURIComponent("aZ09-_.!~*'() /?&=é"))
    }

    @Test
    fun `withWidgetUid adds the id once and only on sellwild_com`() {
        assertEquals(
            "https://sellwild.com/p?a=1&sw_wuid=u",
            links.withWidgetUid("https://sellwild.com/p?a=1&sw_wuid&sw_wuid=x", "u")
        )
        assertEquals("https://sub.sellwild.com/p", links.withWidgetUid("https://sub.sellwild.com/p", "u"))
        assertEquals("http://sellwild.com/p", links.withWidgetUid("http://sellwild.com/p", "u"))
        assertEquals("https://sellwild.com/p", links.withWidgetUid("https://sellwild.com/p", null))
    }

    @Test
    fun `tapUrl keeps its old shape and gains parity`() {
        val l = SellwildListing(id = "3", status = "1", title = "t")
        assertEquals("https://sellwild.com/product/3?p=sellwild&utm_source=sellwild&sw=0lfjdj", l.tapUrl(null))
        assertEquals("https://example.com/x?tag=bh", l.copy(url = "https://example.com/x").tapUrl(code, "bh"))
        assertEquals(
            "https://www.lotlinx.com/?ad=1&tag=examplepub",
            l.copy(url = "https://www.lotlinx.com/?ad=1").tapUrl(code)
        )
        assertNull(SellwildListing(id = "", status = "1", title = "t").tapUrl(code))
    }
}
