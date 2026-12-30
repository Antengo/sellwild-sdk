package com.sellwild.sdk

import com.sellwild.sdk.core.AdDecisions
import com.sellwild.sdk.core.ConfigFields
import com.sellwild.sdk.core.Format
import com.sellwild.sdk.core.RemoteValues
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.support.NetworkBlockRule
import com.sellwild.sdk.timing.TimingCore
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

/**
 * Numbers from the remote config or a server that no Int or Long holds. Each reader must give
 * a number at its own limit, or none: never one that wrapped round to 0 or below.
 */
class RemoteNumberLimitsTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    /** Too big for an Int; the first fits a Long, and its low 32 bits are 0. */
    private val huge =
        listOf<Any>(4_294_967_296L, 1e19, 1e30, "1e30", "99999999999999999999", Int.MAX_VALUE.toLong() + 1)
    private val notNumbers = listOf<Any>(Double.NaN, "NaN", "Infinity", "-Infinity", "1e999")

    /** org.json refuses to store NaN, but a device's parser reads one from the text of a config. */
    private fun json(key: String, value: Any): JSONObject =
        JSONObject().put(key, if (value is Double && value.isNaN()) "NaN" else value)

    private fun configOf(key: String, value: Any) =
        SellwildSDK.apply(json(key, value), SellwildConfig(partnerCode = "acme"))

    private fun refreshMs(value: Any) =
        AdDecisions.refreshIntervalMs(configOf("AD_REFRESH_INTERVAL", value).adRefreshIntervalMs)

    @Test
    fun `a config count too big for an Int is the biggest Int, and one that is no number is 0 and reported`() {
        for (value in huge) assertEquals("$value", Int.MAX_VALUE, configOf("AD_REFRESH_MAX", value).adRefreshMax)
        assertEquals(Int.MIN_VALUE, configOf("AD_REFRESH_MAX", -1e30).adRefreshMax)
        for (value in notNumbers) {
            assertEquals("$value", 0, configOf("AD_REFRESH_MAX", value).adRefreshMax)
            assertEquals("$value", listOf("AD_REFRESH_MAX"), ConfigFields.invalidKeys(json("AD_REFRESH_MAX", value)))
        }
        assertEquals("text and fractions read as before", 5, configOf("AD_REFRESH_MAX", " 5.9 ").adRefreshMax)
        assertEquals(0, configOf("AD_REFRESH_MAX", "five").adRefreshMax)
    }

    @Test
    fun `a huge refresh interval is a day, not at once`() {
        val day = 24 * 60 * 60 * 1000L
        for (value in huge) {
            assertEquals("$value", day, refreshMs(value))
        }
        for (ms in listOf(day - 1, day, day + 1, Long.MAX_VALUE)) {
            assertEquals(minOf(ms, day), AdDecisions.refreshIntervalMs(ms))
            assertEquals((minOf(ms, day) / 1000).toInt(), AdDecisions.autoRefreshDelaySeconds(ms))
        }
        for (value in notNumbers + -1e30) {
            assertEquals("$value", 10_000L, refreshMs(value))
        }
    }

    @Test
    fun `a flag written as a huge number is on, and NaN is off`() {
        for (value in listOf<Any>(4_294_967_296L, 1e19, 1e30, -1e30)) {
            assertTrue("$value", RemoteValues.isOn(value))
            assertTrue("$value", RemoteValues.isNotOff(value))
            assertTrue("$value", SellwildAdRules.truthy(value))
            assertTrue("$value", SellwildBoltive.isEnabled(json("MOBILE_BOLTIVE_ENABLED", value).toString(), "43"))
        }
        assertFalse(RemoteValues.isOn(Double.NaN))
        assertFalse(RemoteValues.isNotOff(Double.NaN))
        assertFalse(SellwildAdRules.truthy(Double.NaN))
    }

    @Test
    fun `text that is no finite number is no number`() {
        for (value in notNumbers) assertNull("$value", RemoteValues.number(value))
        assertEquals(1e30, RemoteValues.number("1e30")!!, 0.0)
    }

    @Test
    fun `a native height or server timeout stays in its range`() {
        for (value in huge) {
            val remote = json("NATIVE_MAX_HEIGHT", value).toString()
            assertEquals("$value", 10_000, SellwildNative.maxHeight(remote, "43", fallback = 250))
        }
        for (value in notNumbers + -1e30) {
            val remote = json("NATIVE_MAX_HEIGHT", value).toString()
            assertEquals("$value", 250, SellwildNative.maxHeight(remote, "43", fallback = 250))
        }
        assertEquals(Int.MAX_VALUE, SellwildS2SConfig.parse(s2s(4_294_967_296L))?.timeout)
        assertEquals(Int.MAX_VALUE, SellwildS2SConfig.parse(s2s(1e30))?.timeout)
        assertNull(SellwildS2SConfig.parse(s2s(-1e30))?.timeout)
    }

    private fun s2s(timeout: Any) = JSONArray().put(JSONObject().put("accountId", "acme").put("timeout", timeout))

    @Test
    fun `an ad size no screen has is dropped`() {
        val sizes = JSONArray().put("1e19x250").put("300x99999999999999999999").put("NaNx250").put("10000x10001")
            .put(JSONArray().put(1e30).put(250)).put(JSONArray().put(300).put(4_294_967_296L))
            .put("-1e30x250").put("728x90")
        failures.expectRepeats()

        val resolved = SellwildAdSizes.remoteSizes(JSONObject().put("BANNER_SIZES", sizes), "43")

        assertEquals(listOf(SellwildAdSizes.Size(728, 90)), resolved.value)
    }

    @Test
    fun `the Boltive caps stay counts`() {
        val policy = SellwildBoltive.policy(
            JSONObject().put("MOBILE_BOLTIVE_ENABLED", true).put("MOBILE_BOLTIVE_CLIENT_ID", "c")
                .put("MOBILE_BOLTIVE_SAMPLE_RATE", "NaN").put("MOBILE_BOLTIVE_MAX_PER_SESSION", 1e30)
                .put("MOBILE_BOLTIVE_MAX_PER_SLOT", "-1e30").toString(),
            "43",
        )!!

        assertEquals("not a number reads as unset", 1.0, policy.sampleRate, 0.0)
        assertEquals(Int.MAX_VALUE, policy.maxPerSession)
        assertEquals(0, policy.maxPerSlot)
    }

    @Test
    fun `a price reads as written, however big, and one that is no number shows nothing`() {
        assertEquals("$3000000000", Format.price(null, "3000000000"))
        assertEquals("$99999999999999991611392", Format.price(null, "99999999999999999999999"))
        assertEquals("$0", Format.price(null, "-0.0"))
        val listing = SellwildListing(id = "1", status = "1", title = "t")
        for (text in listOf("NaN", "Infinity", "-Infinity", "1e999")) {
            assertEquals(text, "", Format.price(null, text))
            assertNull(text, listing.copy(price = text).displayPrice)
        }
    }

    @Test
    fun `a time budget is ten minutes at most`() {
        for (value in listOf<Any>(600_000, 600_001, 1e19, 1e30, "99999999999999999999", Long.MAX_VALUE)) {
            assertEquals("$value", 600_000L, TimingCore.parseBudgetMs(value))
        }
        for (value in listOf<Any>(Double.NaN, "NaN", -1e30, 0)) assertNull("$value", TimingCore.parseBudgetMs(value))
        assertEquals(599_999L, TimingCore.parseBudgetMs(599_999))
    }

    @Test
    fun `a state's file count is ten thousand at most`() {
        fun slices(value: Any) = SellwildLocalizedListings.resolveFrom(
            null,
            JSONObject().put(
                "LOCALIZED_LISTINGS",
                json("slices", value).put("frequency", 1e30)
                    .put("baseUrl", "https://c.example/").put("urlTemplate", "x-{state}.json"),
            ),
        ).value!!

        for (value in huge + 10_000 + 10_001) assertEquals("$value", 10_000, slices(value).slices)
        assertEquals(9_999, slices(9_999).slices)
        for (value in notNumbers + -1e30 + 1) assertNull("$value", slices(value).slices)
        assertEquals("every slot", 1, SellwildLocalizedListings.everyN(slices(3).frequency))
    }

    @Test
    fun `a percent too small to matter is not every slot`() {
        assertEquals(1, SellwildFeedLoader.everyNth(100.0))
        assertEquals(1, SellwildFeedLoader.everyNth(1e30))
        assertEquals(5, SellwildFeedLoader.everyNth(20.0))
        assertEquals(Int.MAX_VALUE, SellwildFeedLoader.everyNth(1e-30))
        assertEquals(0, SellwildFeedLoader.everyNth(0.0))
        assertEquals(0, SellwildFeedLoader.everyNth(Double.NaN))
    }

    @Test
    fun `a stored place too big for a Long still picks a file`() {
        for (stored in listOf("1e30", "99999999999999999999", "9223372036854775807")) {
            val store = MapStore(mutableMapOf("_sw_slice_step:k" to stored))
            val steps = SellwildSliceSteps(store)

            val n = steps.pickNumberedFile("k", 5, "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10", { "f$it" }) { 0.0 }
            assertTrue("$stored gave $n", n in 1..5)
            steps.noteSeen("f$n")
            assertTrue(store.map["_sw_slice_step:k"]!!.toLong() in 0 until 1_000_000_000)
        }
    }

    @Test
    fun `the count of refused config answers never goes below 0`() {
        val dir = java.nio.file.Files.createTempDirectory("sellwild-limits").toFile()
        try {
            SellwildConfigCache.recordDenied(dir, "acme", "main")
            dir.listFiles()!!.single { it.name.endsWith(".denied") }.writeText(Int.MAX_VALUE.toString())

            assertEquals(Int.MAX_VALUE, SellwildConfigCache.recordDenied(dir, "acme", "main"))
        } finally {
            dir.deleteRecursively()
        }
    }
}
