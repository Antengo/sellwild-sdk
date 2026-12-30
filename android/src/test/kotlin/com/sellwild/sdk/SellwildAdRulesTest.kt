package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SellwildAdRulesTest {

    private val keys = listOf(
        SellwildAdRules.KEY_RETRY_NOFILL_ON_REATTACH,
        SellwildAdRules.KEY_RENDER_RETRY,
        SellwildAdRules.KEY_LAZY_FIRST_LOAD,
        SellwildAdRules.KEY_BANNER_POS,
        SellwildAdRules.KEY_FEED_ADS_BEFORE_LISTINGS,
    )

    @Test
    fun `every switch is off unless set`() {
        keys.forEach { key ->
            assertFalse(key, SellwildAdRules.flag(null, key))
            assertFalse(key, SellwildAdRules.flag("{}", key))
            assertFalse(key, SellwildAdRules.flag("not json", key))
            assertFalse(key, SellwildAdRules.flag("""{"$key":null}""", key))
            assertFalse(key, SellwildAdRules.flag("""{"$key":false}""", key))
            assertFalse(key, SellwildAdRules.flag("""{"$key":0}""", key))
            assertFalse(key, SellwildAdRules.flag("""{"$key":"false"}""", key))
            assertFalse(key, SellwildAdRules.flag("""{"$key":"example"}""", key))
            assertFalse(key, SellwildAdRules.flag("""{"$key":[true]}""", key))
        }
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs(null))
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs("{}"))
    }

    @Test
    fun `a switch reads true, 1 and text`() {
        keys.forEach { key ->
            listOf("true", "1", "\"true\"", "\"TRUE\"", "\"1\"", "\"yes\"", "\"on\"", "\" true \"").forEach { v ->
                assertTrue("$key=$v", SellwildAdRules.flag("""{"$key":$v}""", key))
            }
        }
    }

    @Test
    fun `the ad view's switches read in one pass`() {
        assertEquals(SellwildAdRules.Switches(), SellwildAdRules.switches(null))
        assertEquals(SellwildAdRules.Switches(), SellwildAdRules.switches("{}"))
        assertEquals(SellwildAdRules.Switches(), SellwildAdRules.switches("not json"))
        assertEquals(
            SellwildAdRules.Switches(
                refreshBudgetResetMs = 1_800_000,
                retryNoFillOnReattach = true,
                renderRetry = true,
                lazyFirstLoad = true,
            ),
            SellwildAdRules.switches(
                """{"MOBILE_REFRESH_BUDGET_RESET_MINUTES":"30","MOBILE_RETRY_NOFILL_ON_REATTACH":"true",""" +
                    """"MOBILE_RENDER_RETRY":1,"MOBILE_LAZY_FIRST_LOAD":true}""",
            ),
        )
        assertEquals(
            SellwildAdRules.Switches(renderRetry = true),
            SellwildAdRules.switches("""{"MOBILE_RENDER_RETRY":true,"MOBILE_LAZY_FIRST_LOAD":"off"}"""),
        )
    }

    @Test
    fun `reset minutes read as a number or text`() {
        val key = SellwildAdRules.KEY_REFRESH_BUDGET_RESET_MINUTES
        assertEquals(1_800_000L, SellwildAdRules.refreshBudgetResetMs("""{"$key":30}"""))
        assertEquals(1_800_000L, SellwildAdRules.refreshBudgetResetMs("""{"$key":"30"}"""))
        assertEquals(30_000L, SellwildAdRules.refreshBudgetResetMs("""{"$key":0.5}"""))
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs("""{"$key":0}"""))
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs("""{"$key":-5}"""))
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs("""{"$key":"example"}"""))
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs("""{"$key":true}"""))
        assertEquals(0L, SellwildAdRules.refreshBudgetResetMs("""{"$key":1e12}"""))
    }

    @Test
    fun `the refresh cap starts again only after an old render`() {
        assertFalse(SellwildAdRules.budgetResets(0, lastRenderAtMs = 0, nowMs = 10_000_000))
        assertFalse(SellwildAdRules.budgetResets(60_000, lastRenderAtMs = null, nowMs = 10_000_000))
        assertFalse(SellwildAdRules.budgetResets(60_000, lastRenderAtMs = 1_000, nowMs = 60_999))
        assertTrue(SellwildAdRules.budgetResets(60_000, lastRenderAtMs = 1_000, nowMs = 61_000))
    }

    @Test
    fun `an unfilled slot asks again on reattach only with refresh off`() {
        assertTrue(SellwildAdRules.retriesNoFillOnReattach(enabled = true, refreshMax = 0, slotFailed = true))
        assertFalse(SellwildAdRules.retriesNoFillOnReattach(enabled = false, refreshMax = 0, slotFailed = true))
        assertFalse(SellwildAdRules.retriesNoFillOnReattach(enabled = true, refreshMax = 3, slotFailed = true))
        assertFalse(SellwildAdRules.retriesNoFillOnReattach(enabled = true, refreshMax = 0, slotFailed = false))
    }

    @Suppress("LongParameterList") // the rule's own conditions, each with the value that retries
    private fun renderRetry(
        enabled: Boolean = true,
        auctionFailed: Boolean = false,
        wasRetry: Boolean = false,
        attached: Boolean = true,
        paused: Boolean = false,
        inBackground: Boolean = false,
        refreshMax: Int = 3,
        hasRefreshBudget: Boolean = true,
    ) = SellwildAdRules.retriesAfterRenderFailure(
        enabled,
        auctionFailed,
        wasRetry,
        attached,
        paused,
        inBackground,
        refreshMax,
        hasRefreshBudget,
    )

    @Test
    fun `a render failure gets one new request`() {
        assertTrue(renderRetry())
        assertFalse(renderRetry(enabled = false))
        assertFalse(renderRetry(auctionFailed = true))
        assertFalse(renderRetry(wasRetry = true))
        assertFalse(renderRetry(attached = false))
        assertFalse(renderRetry(paused = true))
        assertFalse(renderRetry(inBackground = true))
        assertFalse(renderRetry(hasRefreshBudget = false))
        // Refresh off: there is no cap to run out of.
        assertTrue(renderRetry(refreshMax = 0, hasRefreshBudget = false))
    }

    @Test
    fun `only the ad under the header is above the fold`() {
        assertNull(SellwildAdRules.bannerPosition(enabled = false, rowIndex = 1))
        assertNull(SellwildAdRules.bannerPosition(enabled = true, rowIndex = null))
        assertNull(SellwildAdRules.bannerPosition(enabled = true, rowIndex = -1))
        assertEquals(1, SellwildAdRules.bannerPosition(enabled = true, rowIndex = 1))
        assertEquals(3, SellwildAdRules.bannerPosition(enabled = true, rowIndex = 2))
        assertEquals(3, SellwildAdRules.bannerPosition(enabled = true, rowIndex = 40))
    }

    @Test
    fun `near the viewport means within one screen`() {
        val screen = 2000
        assertTrue(SellwildAdRules.isNearViewport(top = 100, bottom = 350, screenHeight = screen))
        assertTrue(SellwildAdRules.isNearViewport(top = 3900, bottom = 4150, screenHeight = screen))
        assertFalse(SellwildAdRules.isNearViewport(top = 4100, bottom = 4350, screenHeight = screen))
        assertTrue(SellwildAdRules.isNearViewport(top = -2200, bottom = -1950, screenHeight = screen))
        assertFalse(SellwildAdRules.isNearViewport(top = -2400, bottom = -2150, screenHeight = screen))
        assertFalse(SellwildAdRules.isNearViewport(top = 0, bottom = 250, screenHeight = 0))
    }

    @Test
    fun `a stopped slot asks again for its new row`() {
        assertTrue(SellwildAdRules.asksAgainOnNewPlacement(hadStopped = true, waitingForResume = false))
        assertFalse(SellwildAdRules.asksAgainOnNewPlacement(hadStopped = false, waitingForResume = false))
        assertFalse(SellwildAdRules.asksAgainOnNewPlacement(hadStopped = true, waitingForResume = true))
    }

    @Test
    fun `text that reads as a number but is not finite is no number`() {
        assertNull(SellwildAdRules.number("NaN"))
        assertNull(SellwildAdRules.number("Infinity"))
        assertEquals(2.5, SellwildAdRules.number(" 2.5 ") ?: 0.0, 0.0)
    }
}
