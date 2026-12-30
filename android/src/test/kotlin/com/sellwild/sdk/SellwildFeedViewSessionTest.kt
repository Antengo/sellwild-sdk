package com.sellwild.sdk

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.TextView
import androidx.recyclerview.widget.RecyclerView
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout
import com.sellwild.sdk.factories.ListingFactory
import com.sellwild.sdk.factories.ListingsResponseFactory
import com.sellwild.sdk.factories.jsonArrayOf
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.support.HttpStub
import com.sellwild.sdk.support.NetworkBlockRule
import com.sellwild.sdk.support.StubResponse
import kotlinx.coroutines.Dispatchers
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.net.URL
import java.util.Locale

/**
 * SellwildFeedView's load session on Robolectric: the tap URL before and after a load, the
 * viewable ticks, the load's feedView, and the house cards that take a car from the lane's
 * extra files (spec/FEED-PARITY.md sections 3.4, 5 and 6).
 */
@Suppress("InjectDispatcher") // the listings client and photos run in place, as in SellwildFeedViewTest
@RunWith(RobolectricTestRunner::class)
class SellwildFeedViewSessionTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    @get:Rule
    val ads = AdNetworkRule()

    private lateinit var events: CapturedEvents
    private lateinit var activity: Activity
    private val calls = SellwildFeedViewTest.FeedEvents()
    private val listingsUrl = "https://cache.sellwild.com/listings-img-data-sm-fixture"
    private val carManifest = "https://cache.sellwild.com/vehicles/examplecars/states/tx.json"
    private val carFile = Regex("vehicles/examplecars/vehicles-img-data-sm-tx-(\\d+)\\.json$")

    @Before
    fun setUp() {
        events = CapturedEvents().install()
        activity = newActivity()
        Locale.setDefault(Locale.US)
        SellwildFeedView.apiClient = { ctx ->
            SellwildAPIClient(ctx, Dispatchers.Unconfined) { }.apply { delayMs = {} }
        }
        FeedImages.io = Dispatchers.Unconfined
        FeedImages.fetch = { pixel() }
        FeedImages.decode = { pixel() }
    }

    @After
    fun clearGeo() {
        SellwildGeoStore.current = null
    }

    private fun listing(id: String): JSONObject = ListingFactory.checked(mapOf("id" to id, "title" to "Item $id"))

    private fun body(vararg items: JSONObject): String = ListingsResponseFactory.withItems(*items).toString()

    private fun config(vararg overrides: Pair<String, Any?>): SellwildConfig =
        configWith(
            "LISTINGS" to listingsUrl,
            "GAM" to "/1234/fixture",
            "AD_STACK" to "gamOnly",
            "COL1" to "L",
            SellwildLinkRules.KEY to ExampleLinkRules.json(),
            *overrides,
        )

    private fun feed(config: SellwildConfig? = config()): SellwildFeedView = SellwildFeedView(activity).apply {
        listener = calls
        scrollEnabled = false
        config?.let { setup(it) }
    }

    /** Attached as wide as Robolectric's screen (320 px), so a card on it is all visible. */
    private fun show(feed: SellwildFeedView): FrameLayout =
        attach(activity, feed, 320, 20_000, FrameLayout.LayoutParams(320, ViewGroup.LayoutParams.WRAP_CONTENT))
            .also { idleFor(50) }

    private fun SellwildFeedView.rows(): List<View> =
        (
            (
                getChildAt(
                    0
                ) as SwipeRefreshLayout
                ).getChildAt(0) as RecyclerView
            ).let { r -> (0 until r.childCount).map(r::getChildAt) }

    private fun SellwildFeedView.types(): List<Int> =
        (
            (
                getChildAt(
                    0
                ) as SwipeRefreshLayout
                ).getChildAt(
                0
            ) as RecyclerView
            ).adapter!!.let { a -> (0 until a.itemCount).map(a::getItemViewType) }

    private fun View.texts(): List<String> = when (this) {
        is TextView -> listOf(text.toString())
        is ViewGroup -> childrenList().flatMap { it.texts() }
        else -> emptyList()
    }

    private fun View.adViews(): List<SellwildAdView> = when (this) {
        is SellwildAdView -> listOf(this)
        is ViewGroup -> childrenList().flatMap { it.adViews() }
        else -> emptyList()
    }

    private fun SellwildFeedView.adRows(): List<Pair<ViewGroup, SellwildAdView>> =
        rows().mapNotNull { row -> row.adViews().singleOrNull()?.let { (row as ViewGroup) to it } }

    /**
     * Robolectric leaves a test activity's window GONE; a real one in front is VISIBLE.
     * The viewable rule counts only while it is (spec section 6).
     */
    private fun foreground(view: View) {
        val info = org.robolectric.util.ReflectionHelpers.getField<Any>(view, "mAttachInfo")
        org.robolectric.util.ReflectionHelpers.setField(info, "mWindowVisibility", View.VISIBLE)
    }

    private fun noFill(ad: SellwildAdView) = checkNotNull(ad.listener).onAdFailed(ad, "No fill.")

    // ── The tap URL ──────────────────────────────────────────────────────────

    @Test
    fun `urlFor needs a config and something to open, and tags the load once there is one`() {
        val dealer = SellwildListing(
            id = "1",
            status = "1",
            title = "Car",
            dataSourceId = ExampleLinkRules.DEALER_SOURCE,
            remoteUrl = "https://www.dealer.example/?ad=1",
        )
        val nothing = SellwildListing(id = "", status = "1", title = "Nothing")
        assertNull(feed(config = null).urlFor(dealer))

        val feed = feed()
        assertNull(feed.urlFor(nothing))
        assertEquals("https://www.dealer.example/?ad=1&tag=minimal", feed.urlFor(dealer))
        val own = SellwildListing(id = "9", status = "1", title = "Own")
        assertTrue(feed.urlFor(own)!!.startsWith("https://sellwild.com/product/9?p=minimal&utm_source=minimal&sw="))

        HttpStub.install { StubResponse(200, body(listing("l1"))) }.use {
            feed.load()
            idle()
        }
        val loaded = feed.urlFor(own)!!
        assertTrue(loaded, loaded.contains("&sw=") && loaded.contains("sw_wuid="))
    }

    // ── Ticks, visibility and the feedView ───────────────────────────────────

    @Test
    fun `cards on screen turn viewable, a hidden window sends the feedView once, and a shown one ticks again`() {
        val feed = feed(config("COL1" to "LLLLLLLL"))
        // Not loaded: the window going away has no load to finish.
        feed.dispatchWindowVisibilityChanged(View.GONE)
        HttpStub.install { StubResponse(200, body(*(1..8).map { n -> listing("l$n") }.toTypedArray())) }.use {
            feed.load()
            idle()
        }
        show(feed)
        foreground(feed)
        // Hidden cards are not visible: nothing turns viewable while the feed is invisible.
        feed.visibility = View.INVISIBLE
        idleFor(1_500)
        feed.visibility = View.VISIBLE
        idleFor(2_000)

        feed.dispatchWindowVisibilityChanged(View.GONE)
        feed.dispatchWindowVisibilityChanged(View.GONE)
        val sent = events.named("feedView").single().getJSONObject("attributes")
        assertEquals("base", sent.getString("pf_fx"))
        assertEquals("fixture", sent.getString("pf_fc"))

        feed.dispatchWindowVisibilityChanged(View.VISIBLE)
        idleFor(500)
        assertEquals(1, events.named("feedView").size)
        // The surface's one view, sent when the feed was asked to load.
        assertEquals("feed", events.named("view").single().getJSONObject("attributes").getString("surface"))
    }

    @Test
    fun `destroy before any load has no load to finish or cancel`() {
        val feed = feed()
        feed.destroy()
        assertNull(feed.urlFor(SellwildListing(id = "1", status = "1", title = "x")))
        assertTrue(events.named("feedView").isEmpty())
    }

    @Test
    fun `a first load that fails shows the schedule's ad rows, and a later failure keeps the loaded feed`() {
        val feed = feed(config("COL1" to "LG", "MOBILE_ZID" to jsonArrayOf("z1")))
        HttpStub.install { StubResponse(404) }.use {
            feed.load()
            idle()
        }
        assertEquals(listOf(0, 2), feed.types())
        HttpStub.install { StubResponse(200, body(listing("l1"))) }.use {
            feed.load()
            idle()
        }
        assertEquals(listOf(0, 1, 2), feed.types())
        HttpStub.install { StubResponse(403) }.use {
            feed.load()
            idle()
        }
        assertEquals(listOf(0, 1, 2), feed.types())
        assertEquals(2, calls.calls.count { it.startsWith("error:") })
    }

    // ── House cards from the extra car files ─────────────────────────────────

    /** A car file: a priced car and one with no price, both with a place. */
    private fun cars(n: String): String {
        val rs = JSONArray()
            .put(
                JSONObject(
                    """{"id":"c$n","title":"2019 Sedan $n","price":"1000","currency":"USD",""" +
                        """"locationText":" Austin, TX ","photos":[{"url":"https://img.example/c.jpg"}]}"""
                )
            )
            .put(
                JSONObject(
                    """{"id":"p$n","title":"2018 Truck $n","locationText":"Dallas, TX",""" +
                        """"photos":[{"url":"https://img.example/p.jpg"}]}"""
                )
            )
        return JSONObject().put("result", JSONObject().put("rs", rs)).toString()
    }

    private fun carStub(listings: String): HttpStub = HttpStub.install { url: URL ->
        val u = url.toString()
        val car = carFile.find(u)
        when {
            u.startsWith(listingsUrl) -> StubResponse(200, listings)
            u == carManifest -> StubResponse(404)
            car != null -> StubResponse(200, cars(car.groupValues[1]))
            else -> null
        }
    }

    private fun carFeed(vararg overrides: Pair<String, Any?>): SellwildFeedView {
        SellwildGeoStore.current = SellwildGeo(state = "TX")
        return feed(
            config(
                "COL1" to "LGLGLG",
                "MOBILE_ZID" to jsonArrayOf("z1", "z2", "z3"),
                "LOCAL_CAR_LANES" to JSONArray("""[{"lane":"examplecars","percent":100}]"""),
                *overrides,
            )
        )
    }

    @Test
    fun `house cards take an extra car no card shows, fetched once and shared by every empty slot`() {
        val feed = carFeed()
        carStub(body(*(1..6).map { listing("l$it") }.toTypedArray())).use {
            feed.load()
            idle()
            show(feed)
            foreground(feed)
            // The local cars draw their place on the price line, and no seller.
            val carRow = feed.rows().first { row -> row.texts().any { t -> t.startsWith("2019 Sedan") } }
            assertTrue(carRow.texts().toString(), carRow.texts().any { t -> t.contains("Austin, TX") })

            val (firstRow, firstAd) = feed.adRows()[0]
            val (secondRow, secondAd) = feed.adRows()[1]
            // Two slots empty before the extra files are in: one fetch, both wait for it.
            noFill(firstAd)
            noFill(secondAd)
            idle()
            val first = firstRow.texts()
            val second = secondRow.texts()
            assertTrue(first.toString(), first.any { t -> t.startsWith("2019 Sedan") || t.startsWith("2018 Truck") })
            assertTrue(second.toString(), second.any { t -> t.startsWith("2019 Sedan") || t.startsWith("2018 Truck") })
            assertFalse("$first $second", first.first() == second.first())

            // The extra files are in: a third empty slot takes a car at once.
            val (thirdRow, thirdAd) = feed.adRows()[2]
            noFill(thirdAd)
            val third = thirdRow.texts().first()
            assertTrue(third, third.startsWith("2019 Sedan") || third.startsWith("2018 Truck"))
            // Each new empty slot takes a car no card shows, until none is left: then the feed's own pick.
            noFill(thirdAd)
            noFill(thirdAd)
            assertTrue(thirdRow.texts().toString(), thirdRow.texts().first().startsWith("Item l"))
            // The 1.5 s wait ends with every slot settled already.
            idleFor(2_000)
            assertEquals(View.GONE, firstAd.visibility)

            // A reload rebinds the rows: a house card keeps its car.
            feed.load()
            idle()
            idleFor(50)
            assertEquals(first.first(), firstRow.texts().first())
            feed.dispatchWindowVisibilityChanged(View.GONE)
        }
        // The first load's cars and its house cards were seen.
        val sent = events.named("feedView").first().getJSONObject("attributes")
        assertEquals("m404", sent.getString("pf_cr"))
        assertNotEquals("0", sent.getString("pf_cs"))
    }

    @Test
    fun `a house card asked for during a reload waits, then takes the feed's own pick`() {
        val feed = carFeed()
        carStub(body(*(1..6).map { listing("l$it") }.toTypedArray())).use {
            feed.load()
            idle()
            show(feed)
            val (row, ad) = feed.adRows()[0]
            // The reload runs first and drops the old load's waiters; its extra files are not used.
            feed.load()
            noFill(ad)
            idle()
            assertEquals(View.VISIBLE, ad.visibility)
            idleFor(2_000)
            assertEquals(View.GONE, ad.visibility)
            assertTrue(row.texts().toString(), row.texts().any { t -> t.startsWith("Item l") })
        }
    }

    @Test
    fun `an ad that fills while its house card waits for the extra cars stays on screen`() {
        val feed = carFeed()
        carStub(body(*(1..6).map { listing("l$it") }.toTypedArray())).use {
            feed.load()
            idle()
            show(feed)
            val (_, ad) = feed.adRows()[0]
            noFill(ad)
            // The render retry fills before the extra cars are in.
            checkNotNull(ad.listener).onAdLoaded(ad)
            idle()
            idleFor(2_000)
            assertEquals(View.VISIBLE, ad.visibility)
        }
        assertTrue(calls.calls.toString(), calls.calls.none { call -> call.startsWith("house:") })
    }

    @Test
    fun `a second no-fill while the house card waits shows and counts one card`() {
        val feed = carFeed()
        carStub(body(*(1..6).map { listing("l$it") }.toTypedArray())).use {
            feed.load()
            idle()
            show(feed)
            val (_, ad) = feed.adRows()[0]
            noFill(ad)
            noFill(ad)
            idle()
            idleFor(2_000)
            assertEquals(View.GONE, ad.visibility)
        }
        assertEquals(1, calls.calls.count { it.startsWith("house:") })
    }

    // ── Cards kept across a reload (MOBILE_FEED_ADS_BEFORE_LISTINGS) ─────────

    @Test
    fun `with ads before listings a card kept across a reload counts for the new load`() {
        val feed = carFeed("MOBILE_FEED_ADS_BEFORE_LISTINGS" to true)
        carStub(body(*(1..6).map { listing("l$it") }.toTypedArray())).use {
            feed.load()
            idle()
            show(feed)
            val carRow = feed.rows().first { row -> row.texts().any { t -> t.startsWith("2019 Sedan") } }
            val adViews = feed.adRows().map { row -> row.second }

            feed.load()
            idle()
            idleFor(50)
            assertTrue("the same card, in place", carRow in feed.rows())
            assertEquals("the same ads", adViews, feed.adRows().map { row -> row.second })
            foreground(feed)
            idleFor(2_000)
            carRow.performClick()
            feed.dispatchWindowVisibilityChanged(View.GONE)
        }
        val (first, second) = events.named("feedView").map { it.getJSONObject("attributes") }
        assertEquals("drawn from the same file", first.getString("pf_cf"), second.getString("pf_cf"))
        assertEquals("the tap is the car's", "1", second.getString("pf_ck"))
        assertEquals("not a plain feed click", "0", second.getString("pf_fk"))
        assertNotEquals("its cars were seen", "0", second.getString("pf_cs"))
    }
}
