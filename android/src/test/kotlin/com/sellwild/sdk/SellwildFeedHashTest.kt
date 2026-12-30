package com.sellwild.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The hashes and JS value readers past what the vectors reach (spec sections 2 and 4). */
class SellwildFeedHashTest {

    /** FNV-1a 32 over the UTF-8 bytes, a lone surrogate read as U+FFFD (the web's TextEncoder). */
    private fun reference(s: String): Long {
        val text = buildString {
            var i = 0
            while (i < s.length) {
                val c = s[i]
                when {
                    Character.isHighSurrogate(c) && i + 1 < s.length && Character.isLowSurrogate(s[i + 1]) -> {
                        append(c).append(s[i + 1])
                        i++
                    }
                    Character.isSurrogate(c) -> append('�')
                    else -> append(c)
                }
                i++
            }
        }
        var h = 0x811C9DC5L
        for (b in text.toByteArray(Charsets.UTF_8)) {
            h = h xor (b.toLong() and 0xFF)
            h = (h * 0x01000193L) and 0xFFFFFFFFL
        }
        return h
    }

    @Test
    fun `fnv1a32 hashes every UTF-8 width and reads a lone surrogate as U+FFFD`() {
        for (s in listOf("a", "é", "€", "😀", "x\uD83D", "\uD83Dx", "\uDE00", "a€😀é")) {
            assertEquals(s, reference(s), SellwildFeedHash.fnv1a32(s))
        }
    }

    @Test
    fun `baseDigits reads a bad base as 16 and a value below 1 as 0`() {
        assertEquals("00ff", SellwildFeedHash.baseDigits(255, 1, 4))
        assertEquals("ff", SellwildFeedHash.baseDigits(255, 37, 2))
        assertEquals("000", SellwildFeedHash.baseDigits(-5, 10, 3))
        assertEquals("11", SellwildFeedHash.baseDigits(3, 2, 1))
        assertEquals("z", SellwildFeedHash.baseDigits(35, 36, 1))
    }

    @Test
    fun `number reads booleans and numeric text the way JavaScript does`() {
        assertEquals(0.0, SellwildJs.number(false), 0.0)
        assertEquals(0.0, SellwildJs.number(null), 0.0)
        assertEquals(0.0, SellwildJs.number("  "), 0.0)
        assertEquals(12.5, SellwildJs.number(" 12.5 "), 0.0)
        assertEquals(3.0, SellwildJs.number(3), 0.0)
        assertEquals(2.0, SellwildJs.numeric("2")!!, 0.0)
        assertEquals(2.0, SellwildJs.numeric(2)!!, 0.0)
        assertNull(SellwildJs.numeric("x"))
    }

    @Test
    fun `flag reads every on and off word, numbers and booleans`() {
        for (on in listOf("1", "true", "yes", "on", " ON ")) assertTrue(on, SellwildJs.flag(on, false))
        for (off in listOf("0", "false", "no", "off", "Off")) assertFalse(off, SellwildJs.flag(off, true))
        assertTrue(SellwildJs.flag(true, false))
        assertFalse(SellwildJs.flag(false, true))
        assertTrue(SellwildJs.flag(2, false))
        assertTrue(SellwildJs.flag(null, true))
        assertFalse(SellwildJs.flag(JSONObject.NULL, false))
        assertFalse(SellwildJs.flag("nah", false))
    }

    @Test
    fun `parse gives a JSON value or null`() {
        assertEquals(1, SellwildJs.parse("1"))
        assertNull(SellwildJs.parse("{bad"))
        assertNull(SellwildJs.remote(null))
        assertNull(SellwildJs.remote("[1]"))
        assertNull(SellwildJs.remoteValue("""{"A":1}""", "B"))
        assertTrue(SellwildJs.isNull(null))
        assertFalse(SellwildJs.isNull(0))
    }

    @Test
    fun `number, numeric, flag and remoteValue past the common values`() {
        assertEquals(1.0, SellwildJs.number(true), 0.0)
        assertTrue(SellwildJs.number(listOf(1)).isNaN())
        assertTrue(SellwildJs.number("x").isNaN())
        assertNull(SellwildJs.numeric(Double.NaN))
        assertNull(SellwildJs.numeric(Double.POSITIVE_INFINITY))
        assertNull(SellwildJs.numeric("1e999"))
        assertNull(SellwildJs.numeric(true))
        assertTrue(SellwildJs.flag("", true))
        assertNull(SellwildJs.remoteValue("""{"A":null}""", "A"))
        assertEquals(1, SellwildJs.remoteValue("""{"A":1}""", "A"))
    }
}
