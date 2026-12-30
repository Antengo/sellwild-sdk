package com.sellwild.sdk

import org.json.JSONArray
import org.json.JSONObject

/**
 * The dealer and shop link rules of the remote app config's lower-case
 * `linkRules` object (spec/FEED-PARITY.md section 5). The SDK holds no hosts
 * or ids of its own: they all come from here.
 *
 * A missing, malformed or partial rule is off ([dealer] or [shop] null): links
 * open as they are and taps send `click`. A bad value is not a failure; it is
 * the same as no rule. Pure.
 */
internal data class SellwildLinkRules(val dealer: Dealer? = null, val shop: Shop? = null) {

    /** Car dealer links: tagged with the partner code; their taps send [clickEvent]. */
    data class Dealer(
        val hosts: List<String>,
        val dataSource: String,
        val tagParam: String,
        val clickEvent: String,
    ) {
        private val link = hostLink(hosts)

        /** Whether [url] is a link on one of [hosts] (or a subdomain), http(s), no port or user info. */
        fun matches(url: String): Boolean = link.containsMatchIn(url)
    }

    /** Shop links: opened through the click tracker [clickUrl]. */
    data class Shop(
        val hosts: List<String>,
        val dataSource: String,
        val clickUrl: String,
        val productQuery: String,
    ) {
        private val link = hostLink(hosts)

        /** Whether [url] is a link on one of [hosts] (or a subdomain), http(s), no port or user info. */
        fun matches(url: String): Boolean = link.containsMatchIn(url)
    }

    companion object {
        /** The app config key. Lower-case: older SDKs pass UPPER_CASE object keys to Prebid Server. */
        const val KEY = "linkRules"

        /** No rules: every link opens as it is. */
        val NONE = SellwildLinkRules()

        private val HOST = Regex("^[a-z0-9-]+(\\.[a-z0-9-]+)*$")
        private val HTTP = Regex("^https?://[^/?#\\s]+", RegexOption.IGNORE_CASE)

        /** The rules in the stored remote config ([SellwildConfig.remoteJson]); [NONE] without them. */
        fun of(remoteJson: String?): SellwildLinkRules = parse(SellwildJs.remoteValue(remoteJson, KEY))

        /**
         * The rules of one `linkRules` value. Each of `dealer` and `shop` is on only
         * when every one of its fields is there with the right type: `hosts` a
         * non-empty array of host names, `dataSource`, `tagParam`, `clickEvent`
         * non-blank text, `clickUrl` an absolute http(s) URL, `productQuery` text
         * (empty allowed).
         */
        fun parse(raw: Any?): SellwildLinkRules {
            val obj = raw as? JSONObject ?: return NONE
            return SellwildLinkRules(dealerOf(obj.opt("dealer")), shopOf(obj.opt("shop")))
        }

        @Suppress("ReturnCount") // one guard per required field
        private fun dealerOf(raw: Any?): Dealer? {
            val o = raw as? JSONObject ?: return null
            val hosts = hostsOf(o.opt("hosts")) ?: return null
            val dataSource = textOf(o, "dataSource") ?: return null
            val tagParam = textOf(o, "tagParam") ?: return null
            val clickEvent = textOf(o, "clickEvent") ?: return null
            return Dealer(hosts, dataSource, tagParam, clickEvent)
        }

        @Suppress("ReturnCount") // one guard per required field
        private fun shopOf(raw: Any?): Shop? {
            val o = raw as? JSONObject ?: return null
            val hosts = hostsOf(o.opt("hosts")) ?: return null
            val dataSource = textOf(o, "dataSource") ?: return null
            val clickUrl = textOf(o, "clickUrl")?.takeIf { HTTP.containsMatchIn(it) } ?: return null
            val productQuery = o.opt("productQuery") as? String ?: return null
            return Shop(hosts, dataSource, clickUrl, productQuery)
        }

        /** Non-blank text, trimmed; null for anything else. */
        private fun textOf(o: JSONObject, key: String): String? {
            val text = o.opt(key)
            if (text !is String) return null
            return text.trim().ifEmpty { null }
        }

        /** Every entry a host name (lower-cased); null when empty or any entry is not one. */
        private fun hostsOf(raw: Any?): List<String>? {
            val arr = raw as? JSONArray ?: return null
            val hosts = (0 until arr.length()).map { i ->
                (arr.opt(i) as? String)?.let { h -> h.trim().lowercase().takeIf { HOST.matches(it) } }
            }
            return hosts.filterNotNull().takeIf { it.isNotEmpty() && it.size == hosts.size }
        }

        /**
         * An http(s) link on one of [hosts] or a subdomain, with no port or user info
         * (the web's `hostLink`, `src/core/customizations/urls.ts`).
         */
        private fun hostLink(hosts: List<String>): Regex {
            val names = hosts.joinToString("|") { Regex.escape(it) }
            return Regex("^https?://([a-z0-9-]+\\.)*($names)(?=[/?#]|$)", RegexOption.IGNORE_CASE)
        }
    }
}
