package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject

/**
 * The app config's `linkRules` (spec/FEED-PARITY.md section 5) with example hosts
 * and ids, the shape spec/feed-vectors.json uses. No real vendor in test data.
 */
internal object ExampleLinkRules {
    const val DEALER_HOST = "dealer.example"
    const val SHOP_HOST = "shop.example"
    const val DEALER_SOURCE = "31"
    const val SHOP_SOURCE = "35"
    const val CLICK_EVENT = "clickDealer"
    const val CLICK_URL = "https://clicks.example/click?p=100001&a=2000002&url="

    fun dealer(hosts: List<String> = listOf(DEALER_HOST)): JSONObject = JSONObject()
        .put("hosts", JSONArray(hosts))
        .put("dataSource", DEALER_SOURCE)
        .put("tagParam", "tag")
        .put("clickEvent", CLICK_EVENT)

    fun shop(hosts: List<String> = listOf(SHOP_HOST), productQuery: String = ""): JSONObject = JSONObject()
        .put("hosts", JSONArray(hosts))
        .put("dataSource", SHOP_SOURCE)
        .put("clickUrl", CLICK_URL)
        .put("productQuery", productQuery)

    /** The `linkRules` object. */
    fun json(
        dealerHosts: List<String> = listOf(DEALER_HOST),
        shopHosts: List<String> = listOf(SHOP_HOST),
        productQuery: String = "",
    ): JSONObject = JSONObject().put("dealer", dealer(dealerHosts)).put("shop", shop(shopHosts, productQuery))

    fun rules(
        dealerHosts: List<String> = listOf(DEALER_HOST),
        shopHosts: List<String> = listOf(SHOP_HOST),
        productQuery: String = "",
    ): SellwildLinkRules = SellwildLinkRules.parse(json(dealerHosts, shopHosts, productQuery))

    /** A remote config (SellwildConfig.remoteJson) carrying the rules. */
    fun remote(
        dealerHosts: List<String> = listOf(DEALER_HOST),
        shopHosts: List<String> = listOf(SHOP_HOST),
        productQuery: String = "",
    ): String = JSONObject().put(SellwildLinkRules.KEY, json(dealerHosts, shopHosts, productQuery)).toString()

    /** The host of [url]: rules for a contract fixture's link, without naming its host here. */
    fun hostOf(url: String): String = java.net.URI(url).host
}
