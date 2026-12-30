package com.sellwild.sdk

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** `MOBILE_CREATIVE_TIMEOUT_MS[_ANDROID]` → Prebid's creative factory timeout. */
class SellwildCreativeTimeoutTest {

    private fun resolve(vararg pairs: Pair<String, Any?>): Int? {
        val obj = JSONObject()
        pairs.forEach { (k, v) -> obj.put(k, v ?: JSONObject.NULL) }
        return SellwildPrebidMobile.resolveCreativeTimeoutMs(obj)
    }

    @Test
    fun `absent or no config leaves Prebid's default`() {
        assertNull(SellwildPrebidMobile.resolveCreativeTimeoutMs(null))
        assertNull(resolve())
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to null))
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to ""))
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to "soon"))
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 0))
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to -5))
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to "NaN"))
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS" to true))
    }

    @Test
    fun `reads numbers and numeric strings`() {
        assertEquals(12000, resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 12000))
        assertEquals(12000, resolve("MOBILE_CREATIVE_TIMEOUT_MS" to "12000"))
        assertEquals(12500, resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 12500.7))
    }

    @Test
    fun `android key wins over the shared key`() {
        val both = resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 8000, "MOBILE_CREATIVE_TIMEOUT_MS_ANDROID" to 15000)
        assertEquals(15000, both)
        // A blank platform key falls through to the shared one.
        assertEquals(8000, resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 8000, "MOBILE_CREATIVE_TIMEOUT_MS_ANDROID" to ""))
        // The iOS key is ignored on Android.
        assertNull(resolve("MOBILE_CREATIVE_TIMEOUT_MS_IOS" to 15000))
    }

    @Test
    fun `clamps to the allowed range`() {
        assertEquals(SellwildPrebidMobile.MIN_CREATIVE_TIMEOUT_MS, resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 10))
        assertEquals(SellwildPrebidMobile.MAX_CREATIVE_TIMEOUT_MS, resolve("MOBILE_CREATIVE_TIMEOUT_MS" to 600000))
    }

    @Test
    fun `per-config fields carry it and keep it when a later config omits it`() {
        val root = JSONObject().put("MOBILE_CREATIVE_TIMEOUT_MS", 12000)
        val fields = SellwildPrebidMobile.perConfigFields(SellwildConfig(partnerCode = "a"), root)
        assertEquals(12000, fields.creativeTimeoutMs)

        val bare = SellwildPrebidMobile.perConfigFields(SellwildConfig(partnerCode = "a"), remoteRoot = null)
        assertEquals(12000, bare.overlaying(fields).creativeTimeoutMs)
    }
}
