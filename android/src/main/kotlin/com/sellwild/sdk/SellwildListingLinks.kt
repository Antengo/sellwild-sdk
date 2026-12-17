package com.sellwild.sdk

import org.json.JSONObject

/**
 * The URL a listing tap opens, the same as the web widget's `listingUrl` +
 * `withWidgetUid` (`src/core/customizations/urls.ts`; spec/FEED-PARITY.md
 * section 5). Pure: no android.net.Uri, so it runs in JVM tests.
 */
// The byte values of percent-encoding and the URL parts are WHATWG URL's, matched
// by the spec vectors; one small helper per link rule.
@Suppress("MagicNumber", "TooManyFunctions")
internal object SellwildListingLinks {

    const val PRODUCT_URL = "https://sellwild.com/product"
    const val CAR_DEALER_DATA_SOURCE = "31"
    const val SPORTS_SHOP_DATA_SOURCE = "35"
    const val CLICK_TRACKER_URL = "https://clk.tradedoubler.com/click"
    const val CLICK_TRACKER_PROGRAM = "405617"
    const val DEFAULT_TRACKER_SITE = "3505126"

    /** Codes of the failures a link reports (spec section 9). */
    const val INVALID = com.sellwild.sdk.failures.SellwildFailureCode.LISTINGS_ITEM_URL_INVALID

    private val CAR_DEALER_LINK =
        Regex("^https?://([a-z0-9-]+\\.)*lotlinx\\.com(?=[/?#]|$)", RegexOption.IGNORE_CASE)
    private val SPORTS_SHOP_LINK =
        Regex("^https?://([a-z0-9-]+\\.)*sportserver\\.com(?=[/?#]|$)", RegexOption.IGNORE_CASE)
    private val SELLWILD_LINK = Regex("^https://(www\\.)?sellwild\\.com(?=[/?#]|$)", RegexOption.IGNORE_CASE)
    private val SELLWILD_HOST = Regex("(^|\\.)sellwild\\.com$", RegexOption.IGNORE_CASE)
    private val DEALER_TAG = Regex("^[a-z0-9_-]{1,40}$", RegexOption.IGNORE_CASE)
    private val SCHEME = Regex("^([a-zA-Z][a-zA-Z0-9+.-]*):")
    private val HTTP_URL = Regex("^(https?)://([^/?#]*)([^?#]*)(\\?[^#]*)?(#.*)?$", RegexOption.IGNORE_CASE)
    private val SITE_ID = Regex("^\\d{1,12}$")

    /** What a listing link needs. */
    data class Input(
        val id: String,
        val url: String? = null,
        val dataSourceId: String? = null,
        val remoteUrl: String? = null,
    )

    /** A resolved link, and the failure codes it raised (each with its message). */
    data class Resolved(val url: String, val failures: List<Pair<String, String>> = emptyList())

    fun inputOf(listing: SellwildListing) = Input(listing.id, listing.url, listing.dataSourceId, listing.remoteUrl)

    /**
     * Whether a link may be opened: http(s), or a relative path. The scheme is
     * read the way a URL parser reads it (leading spaces and controls dropped,
     * tabs and newlines removed), so ` javascript:` is caught too.
     */
    fun isWebLink(url: String): Boolean {
        val cleaned = url.replace(Regex("^[\\u0000-\\u0020]+"), "").replace(Regex("[\\t\\n\\r]"), "")
        val scheme = SCHEME.find(cleaned) ?: return true
        val name = scheme.groupValues[1].lowercase()
        return name == "http" || name == "https"
    }

    fun isCarDealerUrl(url: String): Boolean = CAR_DEALER_LINK.containsMatchIn(url)

    fun isSportsShopUrl(url: String): Boolean = SPORTS_SHOP_LINK.containsMatchIn(url)

    /** Whether a tapped link leaves sellwild.com (pf_fo / pf_co / pf_lo). */
    fun isOffsite(url: String): Boolean {
        val m = HTTP_URL.find(url.trim()) ?: return false
        val host = m.groupValues[2].substringAfterLast('@').substringBefore(':')
        return !SELLWILD_HOST.containsMatchIn(host)
    }

    /**
     * A car dealer link with the partner code as `tag` (replacing any tag). A
     * code that is not plain text leaves the link as it is.
     */
    fun dealerTaggedUrl(url: String, partnerCode: String?): String {
        val code = partnerCode.orEmpty().trim().lowercase()
        if (!DEALER_TAG.matches(code)) return url
        return setSearchParam(url, "tag", code) ?: url
    }

    /** The click tracker's site for the sports shop: the widget's own (remote `TRADEDOUBLER`), else Sellwild's. */
    fun trackerSite(setting: Any?): String = ownTrackerSite(setting) ?: DEFAULT_TRACKER_SITE

    @Suppress("ReturnCount") // guard clauses: no setting, turned off
    private fun ownTrackerSite(setting: Any?): String? {
        val obj = (if (setting is String) SellwildJs.parse(setting) else setting) as? JSONObject ?: return null
        if (SellwildJs.flag(obj.opt("disabled"), false)) return null
        val site = obj.opt("siteId")?.takeUnless { SellwildJs.isNull(it) }?.let {
            if (it is Number && it.toDouble() == Math.floor(it.toDouble())) it.toLong().toString() else it.toString()
        }?.trim().orEmpty()
        return site.takeIf { SITE_ID.matches(it) }
    }

    /** The click tracker deep-linking to a sports shop product, its `utm_*` parameters dropped. */
    fun trackerClickUrl(url: String, site: String): String {
        val product = removeSearchParams(url) { it.lowercase().startsWith("utm_") } ?: url
        return "$CLICK_TRACKER_URL?p=$CLICK_TRACKER_PROGRAM&a=$site&url=${encodeURIComponent(product)}"
    }

    /** The `sw=<feedTag>` part of a sellwild.com product link; no tag reads as base, control, ''. */
    fun armQuery(tag: SellwildFeedTag?): String =
        "&sw=${SellwildFeedHash.feedTag(
            tag?.swx?.ifEmpty { null } ?: SellwildFeedTag.BASE,
            tag?.swr?.ifEmpty { null } ?: SellwildFeedTag.CONTROL,
            tag?.swv.orEmpty()
        )}"

    /**
     * A listing's tap URL:
     * 1. its own url: a car dealer link tagged with the partner code, a
     *    sports shop link through the click tracker, any other with the
     *    `tag` setting (`BH_TAG`) when set;
     * 2. a car dealer listing's (data source 31) `remote_url`, tagged;
     * 3. else the sellwild.com product page with the partner and `sw=`.
     * A link that is not http(s) is refused: the product page instead, and a
     * `listings.item_url.invalid` failure.
     */
    fun listingUrl(
        listing: Input,
        tag: SellwildFeedTag?,
        partnerCode: String,
        bhTag: String?,
        tracker: Any?
    ): Resolved {
        val resolved = resolve(listing, tag, partnerCode, bhTag, tracker)
        if (isWebLink(resolved.url)) return resolved
        val product = resolve(listing.copy(url = null, remoteUrl = null), tag, partnerCode, bhTag, tracker)
        return Resolved(product.url, listOf(INVALID to "listing url refused: not an http(s) link"))
    }

    @Suppress("ReturnCount") // spec 5: one return per link rule, in the web's order
    private fun resolve(
        listing: Input,
        tag: SellwildFeedTag?,
        partnerCode: String,
        bhTag: String?,
        tracker: Any?,
    ): Resolved {
        val url = listing.url?.takeIf { it.isNotEmpty() }
        if (url != null && isCarDealerUrl(url)) return Resolved(dealerTaggedUrl(url, partnerCode))
        if (url != null && isSportsShopUrl(url)) return Resolved(trackerClickUrl(url, trackerSite(tracker)))
        if (url != null) {
            if (bhTag.isNullOrEmpty()) return Resolved(url)
            val tagged = setSearchParam(url, "tag", bhTag)
                ?: return Resolved(url, listOf(INVALID to "listing url cannot be tagged: not an absolute url"))
            return Resolved(tagged)
        }
        val remote = listing.remoteUrl?.takeIf { it.isNotEmpty() }
        if (listing.dataSourceId == CAR_DEALER_DATA_SOURCE && remote != null) {
            return Resolved(if (isCarDealerUrl(remote)) dealerTaggedUrl(remote, partnerCode) else remote)
        }
        val tda = if (listing.dataSourceId == SPORTS_SHOP_DATA_SOURCE) {
            ownTrackerSite(tracker)?.let { "&tda=$it" }.orEmpty()
        } else {
            ""
        }
        return Resolved("$PRODUCT_URL/${listing.id}?p=$partnerCode&utm_source=$partnerCode${armQuery(tag)}$tda")
    }

    /**
     * A sellwild.com link with the reader id as `sw_wuid` (replacing one
     * already there). Any other link, or no id, gives the url as it is.
     */
    fun withWidgetUid(url: String, uid: String?): String {
        if (uid.isNullOrEmpty() || !SELLWILD_LINK.containsMatchIn(url)) return url
        val hash = url.indexOf('#')
        val head = if (hash < 0) url else url.substring(0, hash)
        val q = head.indexOf('?')
        val params = if (q < 0) {
            mutableListOf()
        } else {
            head.substring(q + 1).split('&')
                .filter { it.isNotEmpty() && !Regex("^sw_wuid(=|$)").containsMatchIn(it) }.toMutableList()
        }
        params.add("sw_wuid=${encodeURIComponent(uid)}")
        val base = if (q < 0) head else head.substring(0, q)
        val fragment = if (hash < 0) "" else url.substring(hash)
        return "$base?${params.joinToString("&")}$fragment"
    }

    // ── URL helpers (the WHATWG URL / URLSearchParams behaviour the web relies on) ──

    private data class HttpUrl(val origin: String, val path: String, val query: String?, val fragment: String?)

    @Suppress("ReturnCount") // guard clauses: not http(s), no host
    private fun parseHttp(url: String): HttpUrl? {
        val m = HTTP_URL.find(url) ?: return null
        val scheme = m.groupValues[1].lowercase()
        val authority = m.groupValues[2]
        if (authority.isEmpty()) return null
        val at = authority.lastIndexOf('@')
        val host = if (at < 0) {
            authority.lowercase()
        } else {
            authority.substring(0, at + 1) + authority.substring(at + 1).lowercase()
        }
        val path = m.groupValues[3].ifEmpty { "/" }
        val query = m.groups[4]?.value?.substring(1)
        val fragment = m.groups[5]?.value
        return HttpUrl("$scheme://$host", path, query, fragment)
    }

    private fun parsePairs(query: String?): MutableList<Pair<String, String>> =
        query.orEmpty().split('&').filter { it.isNotEmpty() }.map { part ->
            val eq = part.indexOf('=')
            if (eq < 0) {
                formDecode(part) to ""
            } else {
                formDecode(part.substring(0, eq)) to formDecode(part.substring(eq + 1))
            }
        }.toMutableList()

    private fun serialize(u: HttpUrl, pairs: List<Pair<String, String>>): String {
        val q = pairs.joinToString("&") { (k, v) -> "${formEncode(k)}=${formEncode(v)}" }
        return u.origin + u.path + (if (q.isEmpty()) "" else "?$q") + u.fragment.orEmpty()
    }

    /**
     * `new URL(url)` + `searchParams.set(key, value)`: the first [key] gets
     * [value], later ones go, or it is added at the end. Null for a URL that
     * cannot be parsed as absolute (a relative link). A non-http(s) absolute
     * link is returned with the pair appended (it is refused later anyway).
     */
    @Suppress("ReturnCount") // relative, non-http(s), then the WHATWG set
    fun setSearchParam(url: String, key: String, value: String): String? {
        val u = parseHttp(url)
        if (u == null) {
            if (!SCHEME.containsMatchIn(url)) return null
            val hash = url.indexOf('#')
            val head = if (hash < 0) url else url.substring(0, hash)
            val sep = if (head.contains('?')) "&" else "?"
            val fragment = if (hash < 0) "" else url.substring(hash)
            return head + sep + "${formEncode(key)}=${formEncode(value)}" + fragment
        }
        val pairs = parsePairs(u.query)
        val first = pairs.indexOfFirst { it.first == key }
        if (first < 0) {
            pairs.add(key to value)
        } else {
            pairs[first] = key to value
            for (i in pairs.size - 1 downTo first + 1) if (pairs[i].first == key) pairs.removeAt(i)
        }
        return serialize(u, pairs)
    }

    /**
     * `new URL(url)` with every search param whose name matches [drop] deleted; the URL
     * as parsed when none does.
     */
    fun removeSearchParams(url: String, drop: (String) -> Boolean): String? {
        val u = parseHttp(url) ?: return null
        val pairs = parsePairs(u.query)
        return if (pairs.none { drop(it.first) }) {
            u.origin + u.path + u.query?.let { "?$it" }.orEmpty() + u.fragment.orEmpty()
        } else {
            serialize(u, pairs.filterNot { drop(it.first) })
        }
    }

    /** application/x-www-form-urlencoded, as URLSearchParams writes it. */
    private fun formEncode(s: String): String {
        val out = StringBuilder()
        for (b in s.toByteArray(Charsets.UTF_8)) {
            val c = b.toInt() and 0xFF
            when {
                c in 'a'.code..'z'.code || c in 'A'.code..'Z'.code || c in '0'.code..'9'.code ||
                    c == '*'.code || c == '-'.code || c == '.'.code || c == '_'.code -> out.append(c.toChar())
                c == ' '.code -> out.append('+')
                else -> out.append('%').append(HEX[c shr 4]).append(HEX[c and 0xF])
            }
        }
        return out.toString()
    }

    private fun formDecode(s: String): String {
        val bytes = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            when {
                c == '+' -> bytes.write(' '.code)
                c == '%' && i + 2 < s.length && isHex(s[i + 1]) && isHex(s[i + 2]) -> {
                    bytes.write(s.substring(i + 1, i + 3).toInt(16))
                    i += 2
                }
                else -> {
                    val end = if (Character.isHighSurrogate(c) && i + 1 < s.length) i + 2 else i + 1
                    val enc = s.substring(i, end).toByteArray(Charsets.UTF_8)
                    bytes.write(enc, 0, enc.size)
                    i = end - 1
                }
            }
            i++
        }
        return String(bytes.toByteArray(), Charsets.UTF_8)
    }

    private fun isHex(c: Char) = c in '0'..'9' || c in 'a'..'f' || c in 'A'..'F'

    /** JavaScript `encodeURIComponent`. */
    fun encodeURIComponent(s: String): String {
        val out = StringBuilder()
        for (b in s.toByteArray(Charsets.UTF_8)) {
            val c = b.toInt() and 0xFF
            val ch = c.toChar()
            if (c < 0x80 && (ch.isLetterOrDigit() || ch in "-_.!~*'()")) {
                out.append(ch)
            } else {
                out.append('%').append(HEX[c shr 4]).append(HEX[c and 0xF])
            }
        }
        return out.toString()
    }

    private const val HEX = "0123456789ABCDEF"
}
