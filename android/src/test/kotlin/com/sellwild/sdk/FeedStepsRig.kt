package com.sellwild.sdk

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.recyclerview.widget.RecyclerView
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout
import com.sellwild.sdk.factories.ListingFactory
import com.sellwild.sdk.factories.ListingsResponseFactory
import com.sellwild.sdk.factories.jsonArrayOf
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.support.NetworkBlockRule
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.util.Locale

/**
 * A feed whose every fetch is held until the test answers it, for the feed drawn in steps
 * (spec/FEED-PARITY.md 8.3).
 */
// The load runs in place, as in SellwildFeedViewTest. Abstract, so that it is not run as a test.
@Suppress("InjectDispatcher", "UnnecessaryAbstractClass")
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w320dp-h6000dp") // tall: the host's scroll view decides what is on screen
internal abstract class FeedStepsRig {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    @get:Rule
    val ads = AdNetworkRule()

    protected lateinit var events: CapturedEvents
    protected lateinit var activity: Activity
    protected val calls = SellwildFeedViewTest.FeedEvents()
    protected val listingsUrl = "https://cache.sellwild.com/listings-img-data-sm-fixture"
    protected val carManifest = "https://cache.sellwild.com/vehicles/examplecars/states/tx.json"
    protected val carSlice = "https://cache.sellwild.com/vehicles/examplecars/s/car-a.json"
    protected val slices = "https://cache.sellwild.com/slices/pubs/minimal.json"
    protected val slice = "https://cache.sellwild.com/slices/s-a1"

    /** The fetches not answered yet, by URL, oldest first. */
    protected val waiting = mutableListOf<Pair<String, CompletableDeferred<SellwildFetch>>>()

    /** The load's waits not over yet, by their length: the clock moves when the test says so ([pass]). */
    private val clocks = mutableListOf<Pair<Long, CompletableDeferred<Unit>>>()

    /** Every wait of [ms] that is running ends. */
    protected fun pass(ms: Long) {
        val over = clocks.filter { it.first == ms }
        clocks.removeAll(over)
        over.forEach { it.second.complete(Unit) }
        idle()
        idleFor(50)
    }

    /** The wait before the retry is over. */
    protected fun passRetryWait() = pass(SellwildAPIClient.RETRY_DELAY_MS)

    @Before
    fun setUp() {
        events = CapturedEvents().install()
        activity = newActivity()
        Locale.setDefault(Locale.US)
        SellwildGeoStore.current = SellwildGeo(state = "TX")
        SellwildFeedView.apiClient = { ctx ->
            SellwildAPIClient(ctx, Dispatchers.Unconfined) { }.apply {
                delayMs = { ms -> CompletableDeferred<Unit>().also { clocks += ms to it }.await() }
                fetcher = SellwildFetcher { url, _, _ ->
                    CompletableDeferred<SellwildFetch>().also { waiting += url to it }.await()
                }
            }
        }
        FeedImages.io = Dispatchers.Unconfined
        FeedImages.fetch = { pixel() }
        FeedImages.decode = { pixel() }
    }

    @After
    fun clearGeo() {
        SellwildGeoStore.current = null
    }

    /** Answers the oldest fetch of [url] still waiting. */
    protected fun answer(url: String, with: SellwildFetch) {
        val at = waiting.indexOfFirst { it.first == url }
        assertTrue("no fetch of $url among ${waiting.map { it.first }}", at >= 0)
        waiting.removeAt(at).second.complete(with)
        idle()
        idleFor(50)
    }

    protected fun answer(url: String, vararg ids: String) = answer(url, SellwildFetch.Body(body(*ids)))

    protected fun body(vararg ids: String): String {
        val items = ids.map { ListingFactory.checked(mapOf("id" to it, "title" to "Item $it", "locationText" to null)) }
        return ListingsResponseFactory.withItems(*items.toTypedArray()).toString()
    }

    protected fun answerCars(vararg ids: String) {
        val manifest = """{"v":1,"lane":"examplecars","state":"tx","slices":["car-a"]}"""
        answer(carManifest, SellwildFetch.Body(manifest))
        answer(carSlice, *ids)
    }

    protected val lane = "LOCAL_CAR_LANES" to JSONArray("""[{"lane":"examplecars","percent":50}]""")

    protected fun feed(vararg overrides: Pair<String, Any?>): SellwildFeedView = SellwildFeedView(activity).apply {
        listener = calls
        scrollEnabled = false
        setup(
            configWith(
                "LISTINGS" to listingsUrl,
                "GAM" to "/1234/fixture",
                "AD_STACK" to "gamOnly",
                "COL1" to "LLGLLGLLG",
                "MOBILE_ZID" to jsonArrayOf("z1", "z2", "z3"),
                *overrides,
            ),
        )
    }

    /** In a host's scroll view [height] px high: rows below it are laid out but not on screen. */
    protected fun show(feed: SellwildFeedView, height: Int = 20_000): ScrollView {
        val host = ScrollView(activity)
        // A host gives the feed its height: inside a scroll view it has none of its own.
        val box = FrameLayout(activity)
        box.addView(feed, FrameLayout.LayoutParams(320, 20_000))
        host.addView(box)
        attach(activity, host, 320, height, FrameLayout.LayoutParams(320, height))
        idleFor(50)
        return host
    }

    protected fun SellwildFeedView.recycler() = (getChildAt(0) as SwipeRefreshLayout).getChildAt(0) as RecyclerView

    protected fun SellwildFeedView.types(): List<Int> =
        recycler().adapter!!.let { a -> (0 until a.itemCount).map(a::getItemViewType) }

    protected fun View.adViews(): List<SellwildAdView> = when (this) {
        is SellwildAdView -> listOf(this)
        is ViewGroup -> childrenList().flatMap { it.adViews() }
        else -> emptyList()
    }

    protected fun View.firstText(): String? = when (this) {
        is TextView -> text.toString()
        is ViewGroup -> childrenList().firstNotNullOfOrNull { it.firstText() }
        else -> null
    }

    /** Each row in place, top to bottom: a card's title, or `ad`. */
    protected fun SellwildFeedView.rows(): List<String> = recycler().let { r ->
        (0 until r.childCount).map(r::getChildAt).sortedBy { it.top }.drop(1)
            .map { row -> if (row.adViews().isEmpty()) row.firstText()!!.removePrefix("Item ") else "ad" }
    }

    protected fun SellwildFeedView.cards(): List<String> = rows().filter { it != "ad" }

    protected fun SellwildFeedView.click(title: String) {
        val r = recycler()
        (0 until r.childCount).map(r::getChildAt).first { it.firstText() == "Item $title" }.performClick()
    }
}
