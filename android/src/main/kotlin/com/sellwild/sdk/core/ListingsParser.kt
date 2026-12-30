package com.sellwild.sdk.core

import com.sellwild.sdk.SellwildListing
import com.sellwild.sdk.SellwildListingsResponse
import com.sellwild.sdk.SellwildPhoto
import com.sellwild.sdk.SellwildUser
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Parses a listings cache body (`result.rs`, or `rs` at the top level). The primary feed,
 * the feed slices and the per-state localized and car files share the shape. An `rs` item
 * or a photo that is not an object is skipped, as the web widget skips it.
 */
internal object ListingsParser {

    /** @throws JSONException when [json] is not a JSON object. */
    fun parse(json: String): SellwildListingsResponse = parse(jsonObject(json))

    /**
     * [text] as a JSON object. The parser's own error quotes the text, and a failure report
     * must hold no listing text (contracts/FAILURES.md section 3): this one does not.
     *
     * @throws JSONException when it is not one.
     */
    @Suppress("SwallowedException") // thrown again without the text it quotes
    fun jsonObject(text: String): JSONObject = try {
        JSONObject(text)
    } catch (e: JSONException) {
        throw JSONException("not a JSON object").apply { stackTrace = e.stackTrace }
    }

    /** The listings of a slice file's JSON (`result.rs`), or null for one with none. */
    fun sliceListings(json: Any?): List<SellwildListing>? {
        val rs = (json as? JSONObject)?.optJSONObject("result")?.optJSONArray("rs") ?: return null
        return listings(rs).ifEmpty { null }
    }

    /** [parse], or null when [json] is not a JSON object. */
    @Suppress("SwallowedException") // a predicate: the caller reports the body that is not JSON
    fun parseOrNull(json: String): SellwildListingsResponse? = try {
        parse(json)
    } catch (_: JSONException) {
        // Not JSON: the caller's answer is "no listings", and it reports that itself.
        null
    }

    fun parse(root: JSONObject): SellwildListingsResponse {
        val result = root.optJSONObject("result") ?: root
        val rs = result.optJSONArray("rs") ?: JSONArray()
        val configJson = result.optJSONObject("config")
        val config = if (configJson != null) toMap(configJson) else emptyMap()
        val versionId = result.optString("widgetCacheVersionId").ifEmpty { null }
        return SellwildListingsResponse(listings(rs), config, versionId)
    }

    /** The listings of an `rs` array; an item that is not an object is skipped. */
    fun listings(rs: JSONArray): List<SellwildListing> =
        (0 until rs.length()).mapNotNull { i -> rs.optJSONObject(i)?.let { parseListing(it) } }

    fun parseListing(json: JSONObject): SellwildListing {
        val photosArray = json.optJSONArray("photos") ?: JSONArray()
        val photos = (0 until photosArray.length()).mapNotNull { i ->
            val p = photosArray.optJSONObject(i) ?: return@mapNotNull null
            SellwildPhoto(
                url = p.optString("url"),
                thumbUrl = p.optString("thumbUrl"),
                background = p.optString("background").ifEmpty { null },
            )
        }
        val user = json.optJSONObject("user")?.let {
            SellwildUser(
                id = it.optString("id"),
                firstName = it.optString("firstName"),
                lastName = it.optString("lastName"),
                username = it.optString("username"),
                membershipType = it.optString("membershipType"),
                trustLevel = it.optString("trustLevel"),
            )
        }
        return SellwildListing(
            id = json.optString("id"),
            status = json.optString("status"),
            title = json.optString("title"),
            text = json.optString("text").ifEmpty { null },
            url = json.optString("url").ifEmpty { null },
            categoryId = json.optString("categoryId").ifEmpty { null },
            currency = json.optString("currency").ifEmpty { null },
            price = json.optString("price").ifEmpty { null },
            strikePrice = json.optString("strikePrice").ifEmpty { null },
            hasPhoto = json.optBoolean("has_photo"),
            photos = photos,
            createdDate = json.optString("createdDate").ifEmpty { null },
            shippable = json.optString("shippable").ifEmpty { null },
            dataSourceId = json.optString("dataSourceId").ifEmpty { null },
            user = user,
            remoteUrl = optTextOrNull(json, "remote_url"),
            locationText = (json.opt("locationText") as? String)?.let { t -> t.trim().ifEmpty { null } },
        )
    }

    /**
     * Text at [key], or null when it is absent, JSON null or empty. The cache sends
     * `"remote_url": null` on some items, and a device's org.json returns the text "null"
     * from optString for JSON null (the JVM org.json of plain unit tests returns ""), which
     * tapUrl would then open as a URL.
     */
    fun optTextOrNull(json: JSONObject, key: String): String? =
        if (json.isNull(key)) null else json.optString(key).ifEmpty { null }

    private fun toMap(json: JSONObject): Map<String, Any> {
        val map = mutableMapOf<String, Any>()
        json.keys().forEach { key -> map[key] = json.get(key) }
        return map
    }
}
