package com.sellwild.sdk

import android.app.Activity
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.google.android.gms.ads.LoadAdError
import com.sellwild.prebid.ResultCode
import com.sellwild.prebid.api.exceptions.AdException
import com.sellwild.prebid.configuration.AdUnitConfiguration
import com.sellwild.prebid.rendering.bidding.data.bid.Bid
import com.sellwild.prebid.rendering.bidding.data.bid.BidResponse
import com.sellwild.sdk.core.ListingsParser
import com.sellwild.sdk.factories.ListingFactory
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.support.NetworkBlockRule
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The analytics events of an ad view on its own: the once-only surface events (`view`,
 * `firstAdViewed`, `viewSeen`), what the render and click events carry, and the per-slot
 * events of MOBILE_EVENTS_DETAIL.
 */
@RunWith(RobolectricTestRunner::class)
class SellwildAdViewEventsTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    @get:Rule
    val ads = AdNetworkRule()

    private val context: Context = ApplicationProvider.getApplicationContext()
    private lateinit var events: CapturedEvents
    private lateinit var activity: Activity

    private val gamOnly = arrayOf<Pair<String, Any?>>("AD_STACK" to "gamOnly", "GAM" to "/1234/fixture")
    private val prebidOnly = arrayOf<Pair<String, Any?>>("AD_STACK" to "prebidOnly")
    private val image = "https://cdn.sellwild.com/house/mrec.png"

    @Before
    fun capture() {
        events = CapturedEvents().install()
        activity = newActivity()
        ads.prebidReady(context)
        SellwildHouseAd.runner = { it.run() }
        SellwildHouseAd.download = { ByteArray(4) }
        SellwildHouseAd.decode = { pixel() }
    }

    private fun adView(vararg config: Pair<String, Any?>): SellwildAdView =
        SellwildAdView(activity).apply { setup(configWith(*config), AdSize.MREC_300x250, "43") }

    private fun attributes(event: String): JSONObject = events.named(event).single().getJSONObject("attributes")

    private fun noFill() = LoadAdError(3, "No fill.", "com.google.android.gms.ads", null, null)

    /** A Prebid response won by [bidder] at [price]. */
    private class Won(private val bidder: String, private val price: Double) : BidResponse(
        "{}",
        AdUnitConfiguration()
    ) {
        override fun getWinningBid(): Bid =
            Bid.fromJSONObject(JSONObject(mapOf("id" to "b1", "impid" to "i1", "price" to price)))

        override fun getTargeting(): HashMap<String, String> = hashMapOf("hb_bidder" to bidder)
    }

    // ── The surface's events ─────────────────────────────────────────────────

    @Test
    fun `load sends view, the first request sends firstAdViewed, and both name the surface`() {
        val view = adView(*gamOnly)
        assertTrue("nothing before load", events.all.isEmpty())

        view.load()
        view.gam().adListener.onAdLoaded()
        view.load()

        assertEquals(listOf("view", "firstAdViewed", "adRenderSucceeded"), events.all.map { it.getString("event") })
        val sent = attributes("view")
        assertEquals("ad", sent.getString("surface"))
        assertEquals(sent.getString("view_id"), attributes("firstAdViewed").getString("view_id"))
    }

    @Test
    fun `viewSeen goes once, after a second on screen`() {
        val view = adView(*gamOnly)
        attach(activity, view)

        view.load()
        idleFor(900)
        assertTrue(events.named("viewSeen").isEmpty())
        idleFor(200)
        assertEquals("ad", attributes("viewSeen").getString("surface"))

        view.load()
        idleFor(5_000)
        assertEquals(1, events.named("viewSeen").size)
    }

    // ── Renders and clicks ───────────────────────────────────────────────────

    @Test
    fun `a Prebid render carries the bidder, its CPM and the size, and its click the bidder`() {
        val view = adView(*prebidOnly)
        view.load()

        view.prebidEvents.onAdLoaded(FakeBanner(context, Won("bidder-a", 1.25), wonWidth = 320, wonHeight = 50))
        view.prebidEvents.onAdClicked(null)

        val render = events.named("adRenderSucceeded").single()
        assertEquals("bidder-a", render.getString("action"))
        assertEquals("43", render.getString("label"))
        assertEquals(1.25, render.getDouble("amount"), 0.0)
        assertEquals("320x50", render.getJSONObject("attributes").getString("size"))
        val click = events.named("click").single()
        assertEquals("bidder-a", click.getString("action"))
        assertEquals("ad", click.getJSONObject("attributes").getString("target"))
    }

    @Test
    fun `a render with no price or bidder leaves them out`() {
        val view = adView(*gamOnly)
        view.load()

        view.gam().adListener.onAdLoaded()
        view.gam().adListener.onAdClicked()

        val render = events.named("adRenderSucceeded").single()
        assertFalse(render.has("amount"))
        assertFalse(render.has("action"))
        assertFalse(render.getJSONObject("attributes").has("size"))
        assertFalse(events.named("click").single().has("action"))
    }

    @Test
    fun `a bid with a price of 0 sends no amount`() {
        val view = adView(*prebidOnly)
        view.load()

        view.prebidEvents.onAdLoaded(FakeBanner(context, Won("bidder-a", 0.0), wonWidth = 300, wonHeight = 250))

        assertFalse(events.named("adRenderSucceeded").single().has("amount"))
    }

    @Test
    fun `a tap on a house listing is one click, as a feed card's`() {
        val listing = ListingsParser.parseListing(
            ListingFactory.checked(
                mapOf(
                    "id" to "l1",
                    "remote_url" to "https://www.dealer.example/?ad=1",
                    "dataSourceId" to ExampleLinkRules.DEALER_SOURCE,
                )
            )
        )
        val view = SellwildAdView(activity).apply {
            houseFallbackListing = listing
            setup(configWith(*gamOnly, SellwildLinkRules.KEY to ExampleLinkRules.json()), AdSize.MREC_300x250, "43")
        }
        view.load()

        checkNotNull(view.house()).performClick()

        val click = events.all.single { it.optString("label") == "l1" }
        assertEquals("clickDealer", click.getString("event"))
        val sent = click.getJSONObject("attributes")
        assertEquals("listing", sent.getString("target"))
        assertEquals("31", sent.getString("dataSourceId"))
        assertFalse("outside a feed there is no feed tag", sent.has("swx"))
    }

    // ── MOBILE_EVENTS_DETAIL ─────────────────────────────────────────────────

    @Test
    fun `the per-slot events are off by default`() {
        val view = adView(*gamOnly, "MOBILE_HOUSE_AD_IMAGE" to image)
        attach(activity, view)
        view.load()

        view.gam().adListener.onAdFailedToLoad(noFill())
        view.gam().adListener.onAdLoaded()
        idleFor(5_000)

        val names = events.all.map { it.getString("event") }.toSet()
        assertEquals(setOf("view", "firstAdViewed", "viewSeen", "adError", "adRenderSucceeded"), names)
        assertFalse(events.named("adError").single().getJSONObject("attributes").has("slot"))
    }

    @Test
    fun `with detail on a slot's request, result, house ad and seen ad can be matched up`() {
        val view = adView(*gamOnly, "MOBILE_EVENTS_DETAIL" to 100, "MOBILE_HOUSE_AD_IMAGE" to image)
        view.feedRow = 3
        attach(activity, view)
        view.load()
        idleFor(400)
        view.gam().adListener.onAdFailedToLoad(noFill())
        view.gam().adListener.onAdFailedToLoad(noFill())

        val request = events.named("adRequest").single()
        assertEquals("load", request.getString("action"))
        assertEquals("43", request.getString("label"))
        val asked = request.getJSONObject("attributes")
        assertEquals("gamOnly", asked.getString("stack"))
        assertEquals("3", asked.getString("row"))
        val slot = asked.getString("slot")

        val (error, second) = events.named("adError").map { it.getJSONObject("attributes") }
        assertEquals(slot, error.getString("slot"))
        assertEquals("400", error.getString("ms"))
        assertFalse("no request of ours behind the second", second.has("ms"))

        val house = events.named("houseAdImpression").single()
        assertEquals("the same house image counts once", "image", house.getString("action"))
        assertEquals("300x250", house.getJSONObject("attributes").getString("size"))

        view.gam().adListener.onAdLoaded()
        assertTrue(events.named("adSeen").isEmpty())
        idleFor(1_100)
        assertEquals(slot, attributes("adSeen").getString("slot"))
    }

    @Test
    fun `an ad that leaves before its second on screen is not seen`() {
        val view = adView(*gamOnly, "MOBILE_EVENTS_DETAIL" to 100)
        val parent = attach(activity, view)
        view.load()
        view.gam().adListener.onAdLoaded()
        idleFor(400)

        parent.removeView(view)
        idleFor(5_000)
        assertTrue(events.named("adSeen").isEmpty())

        parent.addView(view)
        idleFor(1_100)
        assertEquals(1, events.named("adSeen").size)
    }

    @Test
    fun `a house listing's impression names the listing`() {
        val listing = ListingsParser.parseListing(ListingFactory.checked(mapOf("id" to "l1")))
        val view = SellwildAdView(activity).apply {
            houseFallbackListing = listing
            setup(configWith(*prebidOnly, "MOBILE_EVENTS_DETAIL" to true), AdSize.MREC_300x250, "43")
        }
        view.load()

        view.prebidEvents.onAdFailed(null, AdException(AdException.NO_BIDS, "There are no bids"))

        val house = events.named("houseAdImpression").single()
        assertEquals("listing", house.getString("action"))
        assertEquals("l1", house.getJSONObject("attributes").getString("listingId"))
    }

    @Test
    fun `the both stack and native name themselves in adRequest`() {
        val both = adView("AD_STACK" to "both", "GAM" to "/1234/fixture", "MOBILE_EVENTS_DETAIL" to 100)
        both.load()
        ads.network.bannerAuctions.single().finish(ResultCode.NO_BIDS)
        val native = adView(*prebidOnly, "NATIVE_ENABLED" to true, "MOBILE_EVENTS_DETAIL" to 100)
        native.load()

        assertEquals(
            listOf("both", "prebidOnly"),
            events.named("adRequest").map { it.getJSONObject("attributes").getString("stack") },
        )
    }
}
