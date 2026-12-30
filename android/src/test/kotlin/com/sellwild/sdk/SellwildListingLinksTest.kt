package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The tap URL branches the vectors do not reach (spec/FEED-PARITY.md section 5). */
class SellwildListingLinksTest {

    private val links = SellwildListingLinks
    private val code = "examplepub"

    private val rules = ExampleLinkRules.rules()

    private fun url(
        input: SellwildListingLinks.Input,
        bh: String? = null,
        rules: SellwildLinkRules = this.rules,
        tag: SellwildFeedTag? = null,
    ) =
        links.listingUrl(input, tag, code, bh, rules)

    @Test
    fun `only an absolute http(s) link with a host may be opened`() {
        val allowed = listOf("https://a.test", "HTTP://a.test", " \u0001https://a.test ", "ht\ttps://a.test")
        for (link in allowed) assertTrue(link, links.isWebLink(link))
        val refused = listOf(
            "/relative/path", "relative", "//example.com/x", "?q=1", "", "https:///x", "https:example.com",
            "javascript:alert(1)", " JavaScript:alert(1)", "java\tscript:alert(1)", "data:text/html,x",
            "intent://x#Intent;end",
        )
        for (link in refused) assertFalse(link, links.isWebLink(link))
    }

    @Test
    fun `a refused link opens the product page and reports invalid`() {
        for (link in listOf("intent://x", "/item/9", "item/9", "//example.com/item/9")) {
            for (bh in listOf(null, "bh-1")) {
                val r = url(SellwildListingLinks.Input("9", url = link), bh = bh)

                assertEquals(link, "https://sellwild.com/product/9?p=examplepub&utm_source=examplepub&sw=0lfjdj", r.url)
                assertEquals(
                    listOf(links.INVALID to "listing url refused: not an absolute http(s) link"),
                    r.failures,
                )
            }
        }
    }

    @Test
    fun `a dealer listing's relative remote_url is refused too`() {
        val r = url(SellwildListingLinks.Input("9", dataSourceId = "31", remoteUrl = "/car/9"))

        assertTrue(r.url.startsWith("${links.PRODUCT_URL}/9?"))
        assertEquals(listOf(links.INVALID), r.failures.map { it.first })
    }

    @Test
    fun `spaces and line breaks around a link are not part of it`() {
        assertEquals(
            "https://example.com/x",
            url(SellwildListingLinks.Input("9", url = "\n https://exa\nmple.com/x \u0000")).url,
        )
        // Nothing but spaces is no link, so it is not a bad one either.
        val blank = url(SellwildListingLinks.Input("9", url = "  "))
        assertTrue(blank.url.startsWith("${links.PRODUCT_URL}/9?"))
        assertTrue(blank.failures.isEmpty())
    }

    @Test
    fun `the partner code of a product link is encoded`() {
        val r = links.listingUrl(SellwildListingLinks.Input("9"), null, "a&b=c d/é#", null, rules)

        assertEquals(
            "https://sellwild.com/product/9?p=a%26b%3Dc%20d%2F%C3%A9%23&utm_source=a%26b%3Dc%20d%2F%C3%A9%23&sw=0lfjdj",
            r.url,
        )
    }

    @Test
    fun `a tag setting replaces an existing tag and keeps the fragment`() {
        val r = url(SellwildListingLinks.Input("9", url = "https://EXAMPLE.com?tag=a&x=1&tag=b#top"), bh = "new tag")
        assertEquals("https://example.com/?tag=new+tag&x=1#top", r.url)
        assertTrue(r.failures.isEmpty())
    }

    @Test
    fun `a dealer remote link is tagged, any other remote link is not`() {
        val dealer = SellwildListingLinks.Input(
            "1",
            dataSourceId = "31",
            remoteUrl = "https://www.dealer.example/?ad=1"
        )
        assertEquals("https://www.dealer.example/?ad=1&tag=examplepub", url(dealer).url)
        val other = SellwildListingLinks.Input("1", dataSourceId = "31", remoteUrl = "https://example.com/car")
        assertEquals("https://example.com/car", url(other).url)
        // remote_url only counts for the dealer data source.
        val notDealer = SellwildListingLinks.Input("1", dataSourceId = "7", remoteUrl = "https://example.com/car")
        assertTrue(url(notDealer).url.startsWith(SellwildListingLinks.PRODUCT_URL + "/1?"))
        val empty = SellwildListingLinks.Input("1", dataSourceId = "31", remoteUrl = "")
        assertTrue(url(empty).url.startsWith(SellwildListingLinks.PRODUCT_URL + "/1?"))
        val none = SellwildListingLinks.Input("1", dataSourceId = "31")
        assertTrue(url(none).url.startsWith(SellwildListingLinks.PRODUCT_URL + "/1?"))
        // An empty own link is no link: the product page.
        assertTrue(
            url(SellwildListingLinks.Input("1", url = "")).url.startsWith(SellwildListingLinks.PRODUCT_URL + "/1?")
        )
        assertTrue(
            url(
                SellwildListingLinks.Input("1", url = ""),
                rules = SellwildLinkRules.NONE
            ).url.startsWith(SellwildListingLinks.PRODUCT_URL + "/1?")
        )
    }

    @Test
    fun `the dealer rule's tag param names the tag`() {
        val rules = SellwildLinkRules.parse(
            org.json.JSONObject().put("dealer", ExampleLinkRules.dealer().put("tagParam", "src"))
        )
        val own = SellwildListingLinks.Input("1", url = "https://dealer.example/x?src=old")
        assertEquals("https://dealer.example/x?src=examplepub", url(own, bh = "bh-1", rules = rules).url)
    }

    @Test
    fun `with no rules links open as they are, the dealer feed's remote_url too`() {
        val none = SellwildLinkRules.NONE
        assertEquals(
            "https://www.dealer.example/?ad=1",
            url(SellwildListingLinks.Input("1", url = "https://www.dealer.example/?ad=1"), rules = none).url
        )
        assertEquals(
            "https://shop.example/p?utm_a=1",
            url(SellwildListingLinks.Input("1", url = "https://shop.example/p?utm_a=1"), rules = none).url
        )
        // A dealer link with no dealer rule is any other link: it takes the tag setting.
        assertEquals(
            "https://dealer.example/?tag=bh",
            url(SellwildListingLinks.Input("1", url = "https://dealer.example"), bh = "bh", rules = none).url
        )
        val remote = SellwildListingLinks.Input(
            "1",
            dataSourceId = "31",
            remoteUrl = "https://www.dealer.example/?ad=1"
        )
        assertEquals("https://www.dealer.example/?ad=1", url(remote, rules = none).url)
        assertTrue(url(remote.copy(dataSourceId = "7"), rules = none).url.startsWith("${links.PRODUCT_URL}/1?"))
        assertTrue(url(remote.copy(dataSourceId = null), rules = none).url.startsWith("${links.PRODUCT_URL}/1?"))
        assertTrue(url(remote.copy(remoteUrl = "javascript:x"), rules = none).url.startsWith("${links.PRODUCT_URL}/1?"))
        assertTrue(
            links.canOpen(SellwildListingLinks.Input("", dataSourceId = "31", remoteUrl = "https://x.example"), none)
        )
        // Only a dealer rule names another data source: a shop rule alone changes nothing here.
        val shopOnly = SellwildLinkRules(shop = rules.shop)
        assertEquals("https://www.dealer.example/?ad=1", url(remote, rules = shopOnly).url)
        val noId = SellwildListingLinks.Input("", dataSourceId = "31", remoteUrl = "https://x.example")
        assertTrue(links.canOpen(noId, shopOnly))
        assertTrue(url(remote.copy(dataSourceId = null), rules = shopOnly).url.startsWith("${links.PRODUCT_URL}/1?"))
        assertTrue(
            links.canOpen(SellwildListingLinks.Input("", dataSourceId = "31", remoteUrl = "https://x.example"), rules)
        )
        assertFalse(
            links.canOpen(SellwildListingLinks.Input("", dataSourceId = "7", remoteUrl = "https://x.example"), rules)
        )
        assertTrue(links.canOpen(SellwildListingLinks.Input("", url = "https://x.example"), none))
        // A shop data source product page has no product query without a shop rule.
        assertFalse(url(SellwildListingLinks.Input("5", dataSourceId = "35"), rules = none).url.contains("tda="))
    }

    @Test
    fun `a shop link goes through the click tracker, its utm params dropped`() {
        val r = url(SellwildListingLinks.Input("1", url = "https://shop.example/p?utm_a=1&UTM_b=2"))
        assertEquals("${ExampleLinkRules.CLICK_URL}https%3A%2F%2Fshop.example%2Fp", r.url)
    }

    @Test
    fun `a click tracker link with no utm params keeps its query as written`() {
        assertEquals(
            "https://clicks.example/c?url=https%3A%2F%2Fshop.example%2Fp%3Fa%3D%25zz",
            links.shopClickUrl("https://shop.example/p?a=%zz", "https://clicks.example/c?url="),
        )
        // A link the URL parser cannot read is encoded as it is.
        assertEquals("c=%2Fp%3Futm_a%3D1", links.shopClickUrl("/p?utm_a=1", "c="))
    }

    @Test
    fun `a shop product page carries the shop rule's product query`() {
        val shop = SellwildListingLinks.Input("5", dataSourceId = "35")
        assertTrue(url(shop, rules = ExampleLinkRules.rules(productQuery = "&tda=88")).url.endsWith("&tda=88"))
        assertFalse(url(shop).url.contains("tda="))
        assertFalse(
            url(
                SellwildListingLinks.Input("5", dataSourceId = "7"),
                rules = ExampleLinkRules.rules(productQuery = "&tda=88")
            ).url.contains("tda=")
        )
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
        assertTrue(links.isOffsite("https://www.dealer.example/x"))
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
    fun `tapUrl keeps its old shape and follows the remote config's link rules`() {
        val l = SellwildListing(id = "3", status = "1", title = "t")
        assertEquals("https://sellwild.com/product/3?p=sellwild&utm_source=sellwild&sw=0lfjdj", l.tapUrl(null))
        assertEquals("https://example.com/x?tag=bh", l.copy(url = "https://example.com/x").tapUrl(code, "bh"))
        val dealer = l.copy(url = "https://www.dealer.example/?ad=1")
        assertEquals("https://www.dealer.example/?ad=1", dealer.tapUrl(code))
        assertEquals(
            "https://www.dealer.example/?ad=1&tag=examplepub",
            dealer.tapUrl(code, remoteJson = ExampleLinkRules.remote())
        )
        assertNull(SellwildListing(id = "", status = "1", title = "t").tapUrl(code))
        val remoteOnly =
            SellwildListing(id = "", status = "1", title = "t", dataSourceId = "31", remoteUrl = "https://x.example/c")
        assertEquals("https://x.example/c", remoteOnly.tapUrl(code))
        assertEquals("https://x.example/c", remoteOnly.tapUrl(code, remoteJson = ExampleLinkRules.remote()))
        val anotherSource = ExampleLinkRules.json().apply { getJSONObject("dealer").put("dataSource", "77") }
        val rules = org.json.JSONObject().put(SellwildLinkRules.KEY, anotherSource).toString()
        assertNull("rules that name another source decide", remoteOnly.tapUrl(code, remoteJson = rules))
    }
}

/** The URL helpers' edge cases: the WHATWG parsing and form encoding the web relies on. */
class SellwildListingLinksUrlTest {

    private val links = SellwildListingLinks

    @Test
    fun `a dealer tag needs a code and an absolute link`() {
        assertEquals("https://d.example/", links.dealerTaggedUrl("https://d.example/", null, "tag"))
        assertEquals("/x", links.dealerTaggedUrl("/x", "code", "tag"))
    }

    @Test
    fun `withWidgetUid adds a query to a link with none and drops empty params`() {
        assertEquals("https://sellwild.com/p?sw_wuid=u#f", links.withWidgetUid("https://sellwild.com/p#f", "u"))
        assertEquals(
            "https://sellwild.com/p?a=1&b&sw_wuid=u",
            links.withWidgetUid("https://sellwild.com/p?a=1&&b", "u")
        )
        assertEquals("https://sellwild.com/p", links.withWidgetUid("https://sellwild.com/p", ""))
        assertEquals("https://example.com/p", links.withWidgetUid("https://example.com/p", "u"))
    }

    @Test
    fun `a link with no host is not parsed as http`() {
        assertEquals("https:///x?a=1", links.setSearchParam("https:///x", "a", "1"))
        assertNull(links.removeSearchParams("https:///x") { true })
    }

    @Test
    fun `removeSearchParams keeps a link with no query or a fragment as parsed`() {
        assertEquals("https://example.com/p", links.removeSearchParams("https://example.com/p") { true })
        assertEquals("https://example.com/p?a=1#f", links.removeSearchParams("https://example.com/p?a=1#f") { false })
        assertEquals("https://example.com/p#f", links.removeSearchParams("https://example.com/p?utm_a=1#f") { true })
    }

    @Test
    fun `form encoding keeps the unreserved set and decodes the web's way`() {
        assertEquals("https://e.example/?a=*-._%7E+", links.setSearchParam("https://e.example", "a", "*-._~ "))
        // + is a space, %XX a byte (either case), a bad or short escape stays as text.
        assertEquals(
            "https://e.example/?a=x+y&b=A%25zz%254&c=%C3%A9&d=%25G1%25%2F1&e=1",
            links.setSearchParam("https://e.example/?a=x+y&b=%41%zz%4&c=%c3%a9&d=%G1%%2F1", "e", "1"),
        )
        // Hex digits in every range, and characters either side of each range.
        assertEquals(
            "https://e.example/?a=%3A%3A%2F0%0A%C3%A9%40A%60A%25gA%25Gg%25%3A1&e=1",
            links.setSearchParam("https://e.example/?a=%3a%3A%2F0%0a%C3%a9%40A%60A%gA%Gg%:1", "e", "1"),
        )
        // A first hex digit with a second that is not one stays as text too.
        assertEquals("https://e.example/?a=%25Ag1&e=1", links.setSearchParam("https://e.example/?a=%Ag1", "e", "1"))
        // A surrogate pair is one character; a lone high surrogate at the end is its own.
        assertEquals(
            "https://e.example/?a=%F0%9F%98%80%3F&e=1",
            links.setSearchParam("https://e.example/?a=😀\uD83D", "e", "1"),
        )
    }

    @Test
    fun `armQuery reads no tag as base and control`() {
        assertEquals("&sw=0lfjdj", links.armQuery(null))
        assertEquals(
            "&sw=" + SellwildFeedHash.feedTag("slices", "s-a1", "r1"),
            links.armQuery(SellwildFeedTag("slices", "s-a1", "r1")),
        )
    }
}
