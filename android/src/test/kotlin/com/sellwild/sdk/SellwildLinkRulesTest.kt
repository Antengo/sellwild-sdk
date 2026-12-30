package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/** The app config's `linkRules` (spec/FEED-PARITY.md section 5): a bad value is the same as none. */
class SellwildLinkRulesTest {

    private fun dealerWith(key: String, value: Any?) =
        SellwildLinkRules.parse(
            JSONObject().put("dealer", ExampleLinkRules.dealer().put(key, value ?: JSONObject.NULL))
        )

    private fun shopWith(key: String, value: Any?) =
        SellwildLinkRules.parse(JSONObject().put("shop", ExampleLinkRules.shop().put(key, value ?: JSONObject.NULL)))

    @Test
    fun `full rules parse into both rules`() {
        val rules = SellwildLinkRules.of(ExampleLinkRules.remote(productQuery = "&tda=7"))
        assertEquals(
            SellwildLinkRules.Dealer(listOf("dealer.example"), "31", "tag", "clickDealer"),
            rules.dealer,
        )
        assertEquals(
            SellwildLinkRules.Shop(listOf("shop.example"), "35", ExampleLinkRules.CLICK_URL, "&tda=7"),
            rules.shop,
        )
    }

    @Test
    fun `no config, no key or a value that is not an object is no rules`() {
        assertSame(SellwildLinkRules.NONE, SellwildLinkRules.of(null))
        assertSame(SellwildLinkRules.NONE, SellwildLinkRules.of("not json"))
        assertSame(SellwildLinkRules.NONE, SellwildLinkRules.of("""{"other":1}"""))
        assertSame(SellwildLinkRules.NONE, SellwildLinkRules.of("""{"linkRules":"x"}"""))
        // UPPER_CASE is a different key: older SDKs pass those to Prebid Server.
        assertSame(SellwildLinkRules.NONE, SellwildLinkRules.of("""{"LINKRULES":{}}"""))
        assertEquals(SellwildLinkRules.NONE, SellwildLinkRules.parse(JSONObject()))
        assertEquals(SellwildLinkRules.NONE, SellwildLinkRules.parse(JSONObject().put("dealer", "x").put("shop", 1)))
    }

    @Test
    fun `a missing dealer or shop turns only that rule off`() {
        val dealerOnly = SellwildLinkRules.parse(JSONObject().put("dealer", ExampleLinkRules.dealer()))
        assertTrue(dealerOnly.dealer != null)
        assertNull(dealerOnly.shop)
        val shopOnly = SellwildLinkRules.parse(JSONObject().put("shop", ExampleLinkRules.shop()))
        assertNull(shopOnly.dealer)
        assertTrue(shopOnly.shop != null)
    }

    @Test
    fun `a partial or malformed dealer rule is off`() {
        for (key in listOf("hosts", "dataSource", "tagParam", "clickEvent")) {
            assertNull(key, dealerWith(key, null).dealer)
            assertNull(key, dealerWith(key, 31).dealer)
        }
        assertNull(dealerWith("tagParam", "  ").dealer)
        assertNull(dealerWith("hosts", JSONArray()).dealer)
        assertNull(dealerWith("hosts", JSONArray().put("dealer.example").put(7)).dealer)
        assertNull(dealerWith("hosts", JSONArray().put("dealer.example:8080")).dealer)
        assertNull(dealerWith("hosts", JSONArray().put("")).dealer)
        assertNull(dealerWith("hosts", "dealer.example").dealer)
    }

    @Test
    fun `a partial or malformed shop rule is off`() {
        for (key in listOf("hosts", "dataSource", "clickUrl", "productQuery")) {
            assertNull(key, shopWith(key, null).shop)
            assertNull(key, shopWith(key, 35).shop)
        }
        assertNull(shopWith("clickUrl", "javascript:alert(1)").shop)
        assertNull(shopWith("clickUrl", "/click?url=").shop)
        assertNull(shopWith("clickUrl", "https://").shop)
    }

    @Test
    fun `values are trimmed and hosts lower-cased`() {
        val rules = SellwildLinkRules.parse(
            JSONObject().put(
                "dealer",
                ExampleLinkRules.dealer(listOf(" Dealer.Example ", "b.example")).put("dataSource", " 31 ")
            )
        )
        assertEquals(listOf("dealer.example", "b.example"), rules.dealer?.hosts)
        assertEquals("31", rules.dealer?.dataSource)
    }

    @Test
    fun `a rule matches its hosts and their subdomains, http(s), no port or user info`() {
        val dealer = ExampleLinkRules.rules(dealerHosts = listOf("dealer.example", "cars.example")).dealer!!
        assertTrue(dealer.matches("https://dealer.example"))
        assertTrue(dealer.matches("http://a.b.dealer.example/x"))
        assertTrue(dealer.matches("HTTPS://WWW.DEALER.EXAMPLE?x=1"))
        assertTrue(dealer.matches("https://cars.example#top"))
        assertFalse(dealer.matches("https://dealer.example.evil.example/x"))
        assertFalse(dealer.matches("https://notdealer.example/x"))
        assertFalse(dealer.matches("https://dealer-other.example/car/1"))
        assertFalse(dealer.matches("https://dealer.example:8080/x"))
        assertFalse(dealer.matches("https://user@dealer.example/x"))
        assertFalse(dealer.matches("ftp://dealer.example/x"))
        assertFalse(dealer.matches("/relative"))
        // The dot in a host is a dot, not any character.
        assertFalse(dealer.matches("https://dealerxexample/x"))
        val shop = ExampleLinkRules.rules().shop!!
        assertTrue(shop.matches("https://shop.shop.example/i"))
        assertFalse(shop.matches("https://dealer.example/i"))
    }
}
