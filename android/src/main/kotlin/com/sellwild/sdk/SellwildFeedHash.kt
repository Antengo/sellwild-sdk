package com.sellwild.sdk

/**
 * The feed's hashes, the same as the web widget's (spec/FEED-PARITY.md
 * section 1). Pure; unit-tested against spec/feed-vectors.json.
 *
 * Two FNV-1a variants, because the web has two:
 * - [fnv1a32] hashes the string's UTF-8 bytes (a lone surrogate counts as
 *   U+FFFD). Reader places in slices ([SellwildFeedSlices.sliceStart],
 *   [SellwildLocalFeeds.rotationSlice]) use it.
 * - [hashKey] hashes the UTF-16 code units (JavaScript `charCodeAt`). The
 *   click tag ([feedTag]) uses it.
 */
@Suppress("MagicNumber") // FNV-1a, UTF-8 and base-36 constants, the web's, matched by the spec vectors
internal object SellwildFeedHash {

    private const val OFFSET = 0x811c9dc5.toInt()
    private const val PRIME = 0x01000193

    /** 36^6: a click tag is six base-36 characters. */
    private const val TAG_SPACE = 2176782336L

    private const val DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

    /** FNV-1a 32-bit over the UTF-8 bytes of [s], unsigned. */
    fun fnv1a32(s: String): Long {
        var h = OFFSET
        var i = 0
        while (i < s.length) {
            val c = s[i]
            var cp = c.code
            if (Character.isHighSurrogate(c) && i + 1 < s.length && Character.isLowSurrogate(s[i + 1])) {
                cp = Character.toCodePoint(c, s[i + 1])
                i++
            } else if (Character.isSurrogate(c)) {
                cp = 0xFFFD
            }
            for (b in utf8(cp)) {
                h = h xor b
                h *= PRIME
            }
            i++
        }
        return h.toLong() and 0xFFFFFFFFL
    }

    /** FNV-1a 32-bit over the UTF-16 code units of [s], unsigned (the web's `hashKey`). */
    fun hashKey(s: String): Long {
        var h = OFFSET
        for (c in s) {
            h = h xor c.code
            h *= PRIME
        }
        return h.toLong() and 0xFFFFFFFFL
    }

    /** The click tag: base36(hashKey("experiment|arm|rv") mod 36^6), six characters. */
    fun feedTag(experiment: String, arm: String, rv: String): String =
        baseDigits(hashKey("$experiment|$arm|$rv") % TAG_SPACE, 36, 6)

    /** [value] in [base] (2-36), lower case, left-padded with '0' to [width]. */
    fun baseDigits(value: Long, base: Int, width: Int): String {
        val b = if (base in 2..36) base else 16
        var n = if (value > 0) value else 0L
        val out = StringBuilder()
        do {
            out.insert(0, DIGITS[(n % b).toInt()])
            n /= b
        } while (n > 0)
        while (out.length < width) out.insert(0, '0')
        return out.toString()
    }

    private fun utf8(cp: Int): IntArray = when {
        cp < 0x80 -> intArrayOf(cp)
        cp < 0x800 -> intArrayOf(0xC0 or (cp shr 6), 0x80 or (cp and 0x3F))
        cp < 0x10000 -> intArrayOf(0xE0 or (cp shr 12), 0x80 or ((cp shr 6) and 0x3F), 0x80 or (cp and 0x3F))
        else -> intArrayOf(
            0xF0 or (cp shr 18),
            0x80 or ((cp shr 12) and 0x3F),
            0x80 or ((cp shr 6) and 0x3F),
            0x80 or (cp and 0x3F),
        )
    }
}

/**
 * JavaScript-style value readers for remote config and feed JSON (org.json
 * values: String, Number, Boolean, JSONObject, JSONArray, JSONObject.NULL).
 * Pure.
 */
internal object SellwildJs {

    private val NUMERIC = Regex("^[+-]?(\\d+\\.?\\d*|\\.\\d+)([eE][+-]?\\d+)?$")

    /** True for null and org.json's NULL. */
    fun isNull(v: Any?): Boolean = v == null || v == org.json.JSONObject.NULL

    /** JavaScript `Number(v)`: null 0, booleans 1/0, numeric text its value, blank text 0, anything else NaN. */
    fun number(v: Any?): Double = when {
        isNull(v) -> 0.0
        v is Boolean -> if (v) 1.0 else 0.0
        v is Number -> v.toDouble()
        v is String -> {
            val t = v.trim()
            when {
                t.isEmpty() -> 0.0
                NUMERIC.matches(t) -> t.toDoubleOrNull() ?: Double.NaN
                else -> Double.NaN
            }
        }
        else -> Double.NaN
    }

    /** A finite number, or numeric text that reads as one; null for anything else (the web's `numeric`). */
    fun numeric(v: Any?): Double? = when (v) {
        is Number -> v.toDouble().takeIf { it.isFinite() }
        is String -> number(v).takeIf { it.isFinite() }
        else -> null
    }

    /** On/off settings: booleans, numbers, or text such as `on` / `off`. Anything else is [default]. */
    @Suppress("ReturnCount") // one return per JSON type, as the web reads
    fun flag(raw: Any?, default: Boolean): Boolean {
        if (isNull(raw) || raw == "") return default
        if (raw is Boolean) return raw
        if (raw is Number) return raw.toDouble() != 0.0
        return when (raw.toString().trim().lowercase()) {
            "0", "false", "no", "off" -> false
            "1", "true", "yes", "on" -> true
            else -> default
        }
    }

    /** A JSON value from text, or null when it is not JSON. */
    fun parse(text: String): Any? = runCatching { org.json.JSONTokener(text).nextValue() }.getOrNull()

    /** The remote config object of [remoteJson], or null. */
    fun remote(remoteJson: String?): org.json.JSONObject? =
        remoteJson?.let { runCatching { org.json.JSONObject(it) }.getOrNull() }

    /** One remote config value, or null when absent. */
    fun remoteValue(remoteJson: String?, key: String): Any? {
        val obj = remote(remoteJson) ?: return null
        return if (obj.has(key) && !obj.isNull(key)) obj.opt(key) else null
    }
}
