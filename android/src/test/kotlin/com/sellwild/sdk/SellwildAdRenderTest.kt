package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * A Prebid render sends the winning bidder and its CPM, as the web widget
 * does, so the dash's render check can set app renders against what each SSP
 * billed. Before, the app sent the zone alone (380,016,196 WeatherBug renders
 * with no bidder and no price, 2026-11-23..12-06).
 */
class SellwildAdRenderTest {

    @Test
    fun `a Prebid render sends the bidder and its CPM`() {
        assertEquals(SellwildAdRender.Render("pubmatic", 2.35), SellwildAdRender.of("pubmatic", 2.35))
        assertEquals(SellwildAdRender.Render("rubicon", 0.0), SellwildAdRender.of("rubicon", 0.0))
    }

    @Test
    fun `a render with no bidder sends the zone alone, with no price`() {
        listOf(null, "", "   ").forEach {
            assertEquals("bidder '$it'", SellwildAdRender.Render(null, null), SellwildAdRender.of(it, 1.5))
        }
    }

    @Test
    fun `a bad CPM is left out but the bidder kept`() {
        listOf(null, -1.0, Double.NaN, Double.POSITIVE_INFINITY).forEach {
            assertEquals("cpm $it", SellwildAdRender.Render("openx", null), SellwildAdRender.of(" openx ", it))
        }
    }

    @Test
    fun `the batch carries the bidder and the CPM, beside the stamped attributes`() {
        val render = SellwildAdRender.of("pubmatic", 2.35)
        val e = SellwildEvent(event = SellwildAdRender.EVENT, action = render.action, label = "weatherbug-43", amount = render.amount, uid = "u1", createdTime = 1L)
        val json = SellwildEventQueue.eventJson(e, "weatherbug")

        assertEquals("adRenderSucceeded", json.getString("event"))
        assertEquals("pubmatic", json.getString("action"))
        assertEquals(2.35, json.getDouble("amount"), 0.0)
        assertEquals("weatherbug-43", json.getString("label"))
        assertEquals("android", json.getJSONObject("attributes").getString("type"))
        assertEquals("weatherbug", json.getJSONObject("attributes").getString("code"))
    }

    @Test
    fun `an event with no price sends no amount key, as before`() {
        val json = SellwildEventQueue.eventJson(SellwildEvent(event = "click", label = "z", uid = "u1", createdTime = 1L), null)
        assertFalse(json.has("amount"))
        assertFalse(json.has("action"))
        assertFalse(json.getJSONObject("attributes").has("code"))
        assertNull(SellwildAdRender.of(null, null).amount)
    }
}
