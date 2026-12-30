package com.sellwild.sdk

import android.app.Activity
import android.content.Context
import android.os.SystemClock
import android.widget.FrameLayout
import androidx.test.core.app.ApplicationProvider
import com.sellwild.prebid.api.exceptions.AdException
import com.sellwild.prebid.api.rendering.BannerView
import com.sellwild.prebid.rendering.models.AdPosition
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.support.NetworkBlockRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import com.sellwild.prebid.AdSize as PrebidAdSize

/**
 * SellwildAdView under the ad-loading switches of SellwildAdRules (budget reset, no-fill retry,
 * render retry, lazy first load, banner position), and the feed's reuse of a view for another
 * row. The rules themselves are SellwildAdRulesTest's; these check that the view follows them.
 */
@RunWith(RobolectricTestRunner::class)
class SellwildAdViewSwitchesTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    @get:Rule
    val ads = AdNetworkRule()

    private val context: Context = ApplicationProvider.getApplicationContext()
    private lateinit var events: CapturedEvents
    private lateinit var activity: Activity

    private val prebid = arrayOf<Pair<String, Any?>>("AD_STACK" to "prebidOnly", "MOBILE_EVENTS_DETAIL" to 100)
    private val gam = arrayOf<Pair<String, Any?>>(
        "AD_STACK" to "gamOnly",
        "GAM" to "/1234/fixture",
        "MOBILE_EVENTS_DETAIL" to 100,
    )

    @Before
    fun capture() {
        events = CapturedEvents().install()
        activity = newActivity()
        ads.prebidReady(context)
    }

    private fun adView(vararg config: Pair<String, Any?>, configure: SellwildAdView.() -> Unit = {}): SellwildAdView =
        SellwildAdView(activity).apply {
            configure()
            setup(configWith(*config), AdSize.MREC_300x250, "43")
        }

    private fun loaded(vararg config: Pair<String, Any?>): Pair<SellwildAdView, FrameLayout> {
        val view = adView(*config)
        val parent = attach(activity, view)
        view.load()
        return view to parent
    }

    private fun FrameLayout.reattach(view: SellwildAdView) {
        removeView(view)
        addView(view)
        idle()
    }

    private val prebidLoads: Int get() = ads.network.renderingLoads.size

    /** Why each ad request was made, in order (the detailed `adRequest`). */
    private val reasons: List<String> get() = events.named("adRequest").map { it.getString("action") }

    private fun SellwildAdView.renders() = prebidEvents.onAdLoaded(FakeBanner(context))

    private fun SellwildAdView.noBids() =
        prebidEvents.onAdFailed(prebid(), AdException(AdException.NO_BIDS, "There are no bids"))

    private fun SellwildAdView.failsToRender() =
        prebidEvents.onAdFailed(prebid(), AdException(AdException.INTERNAL_ERROR, "Creative factory Timeout"))

    private fun leaveApp() {
        SellwildAppState.shared.onStopped(ACTIVITY)
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
    }

    private fun returnToApp() {
        SellwildAppState.shared.onStarted(ACTIVITY)
        idle()
    }

    // ── MOBILE_REFRESH_BUDGET_RESET_MINUTES ──────────────────────────────────

    @Test
    fun `a spent cap starts again on return to the app once the last render is old enough`() {
        val (view, _) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 1, "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 10)
        repeat(2) { view.renders() }
        leaveApp()
        idleFor(5 * MINUTE)
        returnToApp()
        assertEquals("not old enough", 1, prebidLoads)

        leaveApp()
        idleFor(5 * MINUTE)
        returnToApp()

        assertEquals(listOf("load", "reattach"), reasons)
        leaveApp()
        idleFor(11 * MINUTE)
        returnToApp()
        assertEquals("once per render", 2, prebidLoads)
    }

    @Test
    fun `a GAM slot's spent cap starts again, on its timer`() {
        val (view, parent) = loaded(*gam, "AD_REFRESH_MAX_MOBILE" to 1, "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 1)
        view.gam().adListener.onAdLoaded()
        idleFor(30_000)
        view.gam().adListener.onAdLoaded()
        idleFor(2 * MINUTE)
        assertEquals("the cap is spent", 2, ads.network.gamLoads.size)

        leaveApp()
        returnToApp()
        idleFor(30_000)
        assertEquals(3, ads.network.gamLoads.size)

        // Back on screen: the resume starts the timer, with a full cap.
        view.gam().adListener.onAdLoaded()
        parent.removeView(view)
        idleFor(2 * MINUTE)
        parent.addView(view)
        idleFor(30_000)
        assertEquals(4, ads.network.gamLoads.size)
    }

    @Test
    fun `the cap does not start again with the switch off, refresh off, or budget left`() {
        val (off, _) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 1)
        repeat(2) { off.renders() }
        val (noRefresh, _) = loaded(*prebid, "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 1)
        noRefresh.renders()
        val (running, _) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 5, "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 1)
        running.renders()
        assertEquals(3, prebidLoads)

        leaveApp()
        idleFor(2 * MINUTE)
        returnToApp()

        assertEquals(3, prebidLoads)
    }

    @Test
    fun `a Prebid slot back on screen with a spent cap asks once, from its resume`() {
        val (view, parent) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 1, "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 1)
        repeat(2) { view.renders() }
        parent.removeView(view)
        idleFor(2 * MINUTE)

        parent.addView(view)

        assertEquals(listOf("load", "reattach"), reasons)
    }

    @Test
    fun `a GAM slot with cap left keeps its timer on return to the app`() {
        val (view, _) = loaded(*gam, "AD_REFRESH_MAX_MOBILE" to 5, "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 1)
        view.gam().adListener.onAdLoaded()
        // Its next ad never answers, so no timer runs and the last render grows old.
        idleFor(2 * MINUTE)
        val asked = ads.network.gamLoads.size

        leaveApp()
        returnToApp()
        idleFor(2 * MINUTE)

        assertEquals(asked, ads.network.gamLoads.size)
    }

    // ── MOBILE_RETRY_NOFILL_ON_REATTACH ──────────────────────────────────────

    @Test
    fun `with refresh off an empty slot asks once more each time it comes back on screen`() {
        val (view, parent) = loaded(*prebid, "MOBILE_RETRY_NOFILL_ON_REATTACH" to true)
        view.noBids()

        parent.reattach(view)
        assertEquals(listOf("load", "reattach"), reasons)

        // Its answer is not in yet, so the slot is not known to be empty.
        parent.reattach(view)
        assertEquals(2, prebidLoads)
        view.renders()
        parent.reattach(view)
        assertEquals("filled: nothing to ask", 2, prebidLoads)
    }

    @Test
    fun `the no-fill retry is off by default`() {
        val (view, parent) = loaded(*prebid)
        view.noBids()

        parent.reattach(view)

        assertEquals(1, prebidLoads)
    }

    // ── A reattach without the detached pause ────────────────────────────────

    @Test
    fun `a slot the failed-auction cap stopped starts again on reattach when detaching does not pause`() {
        val (view, parent) = loaded(
            *prebid,
            "AD_REFRESH_MAX_MOBILE" to 3,
            "MAX_FAILED_AUCTIONS" to 2,
            "MOBILE_PAUSE_REFRESH_DETACHED" to false,
        )
        view.noBids()
        parent.reattach(view)
        assertEquals("still refreshing: a reattach adds no auction", 1, prebidLoads)
        view.noBids()

        parent.reattach(view)
        assertEquals(listOf("load", "reattach"), reasons)
        parent.reattach(view)
        assertEquals("the streak started again", 2, prebidLoads)
    }

    // ── MOBILE_RENDER_RETRY ──────────────────────────────────────────────────

    @Test
    fun `a won creative that fails to render is asked for once more a second later`() {
        failures.expectRepeats() // the retry fails to render too
        val (view, _) = loaded(*prebid, "MOBILE_RENDER_RETRY" to true)

        view.failsToRender()
        idleFor(999)
        assertEquals(1, prebidLoads)
        idleFor(1)
        assertEquals(listOf("load", "retry"), reasons)

        view.failsToRender()
        idleFor(5_000)
        assertEquals("one retry per failure", 2, prebidLoads)
    }

    @Test
    fun `no render retry with the switch off, for a no-bid, or once the slot is off screen`() {
        val (off, _) = loaded(*prebid)
        off.failsToRender()
        val (noBid, _) = loaded(*prebid, "MOBILE_RENDER_RETRY" to true)
        noBid.noBids()
        idleFor(5_000)
        assertEquals(2, prebidLoads)
    }

    @Test
    fun `a render retry is dropped when the slot leaves the screen before its second is up`() {
        val (view, parent) = loaded(*prebid, "MOBILE_RENDER_RETRY" to true, "MOBILE_PAUSE_REFRESH_DETACHED" to false)
        view.failsToRender()

        parent.removeView(view)
        idleFor(5_000)

        assertEquals(1, prebidLoads)
    }

    @Test
    fun `a render retry is dropped when the app is away, or the slot paused, once its second is up`() {
        val (view, _) = loaded(*prebid, "MOBILE_RENDER_RETRY" to true)
        view.failsToRender()
        leaveApp()
        idleFor(5_000)
        assertEquals("the app is away", 1, prebidLoads)
        returnToApp()

        var paused = false
        var asked = 0
        val retry = SellwildRenderRetry(view, isPaused = { paused }, ask = { asked++ })
        retry.failed(enabled = true, auctionFailed = false, refreshMax = 0, hasRefreshBudget = false)
        paused = true
        idleFor(5_000)
        assertEquals("paused by its host", 0, asked)
    }

    // ── MOBILE_LAZY_FIRST_LOAD ───────────────────────────────────────────────

    /** A slot [top] px below the top of a page. */
    private fun farSlot(view: SellwildAdView, top: Int): FrameLayout {
        val lp = FrameLayout.LayoutParams(300, 250).apply { topMargin = top }
        return attach(activity, view, height = 20_000, lp = lp)
    }

    @Test
    fun `a far slot's first request waits until it comes near the screen, once`() {
        val view = adView(*prebid, "MOBILE_LAZY_FIRST_LOAD" to true)
        val parent = farSlot(view, top = 15_000)

        view.load()
        view.load()
        assertEquals(0, prebidLoads)
        assertEquals("the surface asked to load, so its view is sent", 1, events.named("view").size)
        assertTrue(events.named("firstAdViewed").isEmpty())

        parent.scrollTo(0, 14_900)
        view.viewTreeObserver.dispatchOnGlobalLayout()
        assertEquals(1, prebidLoads)
        assertEquals(1, events.named("firstAdViewed").size)
        view.viewTreeObserver.dispatchOnGlobalLayout()
        assertEquals("a refresh no longer waits, and the watch is over", 1, prebidLoads)
    }

    @Test
    fun `a slot loaded before it is attached waits for the attach, and a near one loads then`() {
        val view = adView(*prebid, "MOBILE_LAZY_FIRST_LOAD" to true)
        view.load()
        assertEquals(0, prebidLoads)

        farSlot(view, top = 0)

        assertEquals(1, prebidLoads)
    }

    @Test
    fun `a waiting slot stays waiting through a detach and a pause, and never loads once destroyed`() {
        val view = adView(*prebid, "MOBILE_LAZY_FIRST_LOAD" to true)
        val parent = farSlot(view, top = 15_000)
        view.load()

        parent.reattach(view)
        assertEquals(0, prebidLoads)
        view.pause()
        parent.scrollTo(0, 14_900)
        view.viewTreeObserver.dispatchOnGlobalLayout()
        assertEquals("paused by its host", 0, prebidLoads)
        view.resume()
        assertEquals("resumed near the screen", 1, prebidLoads)

        val gone = adView(*prebid, "MOBILE_LAZY_FIRST_LOAD" to true)
        val page = farSlot(gone, top = 15_000)
        gone.load()
        gone.destroy()
        page.scrollTo(0, 14_900)
        gone.viewTreeObserver.dispatchOnGlobalLayout()
        assertEquals(1, prebidLoads)
    }

    // ── MOBILE_BANNER_POS ────────────────────────────────────────────────────

    @Test
    fun `the Prebid banner carries the position the feed gave its row`() {
        val top = adView(*prebid) { bannerPosition = SellwildAdRules.POS_ABOVE_THE_FOLD }
        val below = adView(*prebid) { bannerPosition = SellwildAdRules.POS_BELOW_THE_FOLD }

        assertEquals(AdPosition.ABOVE_THE_FOLD, top.prebid().adPosition)
        assertEquals(AdPosition.BELOW_THE_FOLD, below.prebid().adPosition)
        val untouched = BannerView(context, "43", PrebidAdSize(300, 250))
        assertEquals("none given: none sent", untouched.adPosition, adView(*prebid).prebid().adPosition)
    }

    // ── updateConfig ─────────────────────────────────────────────────────────

    @Test
    fun `updateConfig applies from the next request and asks for nothing itself`() {
        val (view, _) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 1)
        val banner = view.prebid()
        repeat(2) { view.renders() }

        view.updateConfig(configWith(*prebid, "AD_REFRESH_MAX_MOBILE" to 5, "EVENTS_ENABLED" to false))
        assertEquals(1, prebidLoads)
        assertEquals("the ad on screen stays", banner, view.prebid())
        assertFalse(SellwildEventQueue.shared(context).enabled)

        view.pause()
        view.resume()
        assertEquals("the new cap has room", 2, prebidLoads)
    }

    @Test
    fun `updateConfig before setup does nothing`() {
        val view = SellwildAdView(activity)

        view.updateConfig(configWith(*prebid, "EVENTS_ENABLED" to false))

        assertTrue(SellwildEventQueue.shared(context).enabled)
        assertEquals(emptyList<String>(), events.codes)
    }

    // ── beginNewPlacement: a holder reused for another row of its zone ───────

    @Test
    fun `a new row of the same zone gets its own cap, GPID and position, and asks only if the slot had stopped`() {
        val (view, _) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 1)
        view.renders()

        view.bannerPosition = SellwildAdRules.POS_BELOW_THE_FOLD
        view.beginNewPlacement("/acme/feed#2")
        assertEquals("still refreshing: nothing new", 1, prebidLoads)
        assertEquals("/acme/feed#2", impExt(view.prebid().impOrtbConfig).second)
        assertEquals(AdPosition.BELOW_THE_FOLD, view.prebid().adPosition)

        repeat(2) { view.renders() }
        view.beginNewPlacement("/acme/feed#3")
        assertEquals(listOf("load", "new_row"), reasons)
    }

    @Test
    fun `a new row starts a slot the failed-auction cap stopped, and a paused one waits for resume`() {
        val (view, parent) = loaded(*prebid, "AD_REFRESH_MAX_MOBILE" to 3, "MAX_FAILED_AUCTIONS" to 1)
        view.noBids()
        view.beginNewPlacement(null)
        assertEquals(listOf("load", "new_row"), reasons)

        view.noBids()
        parent.removeView(view)
        view.beginNewPlacement(null)
        assertEquals("off screen: resume() asks when it is back", 2, prebidLoads)
        parent.addView(view)
        assertEquals(listOf("load", "new_row", "reattach"), reasons)
    }

    @Test
    fun `a new row of a GAM slot restarts its timer with a full cap`() {
        val (view, _) = loaded(*gam, "AD_REFRESH_MAX_MOBILE" to 1)
        view.gam().adListener.onAdLoaded()
        idleFor(30_000)
        view.gam().adListener.onAdLoaded()
        idleFor(60_000)
        assertEquals(2, ads.network.gamLoads.size)

        view.beginNewPlacement(null)
        idleFor(30_000)

        assertEquals(3, ads.network.gamLoads.size)
        assertEquals(listOf("load", "refresh", "refresh"), reasons)
    }

    @Test
    fun `a new row of a GAM slot still refreshing asks for nothing new`() {
        val (view, _) = loaded(*gam, "AD_REFRESH_MAX_MOBILE" to 5)
        view.gam().adListener.onAdLoaded()

        view.beginNewPlacement(null)

        assertEquals(1, ads.network.gamLoads.size)
    }

    @Test
    fun `a new row of a slot still waiting to come near the screen keeps waiting`() {
        val view = adView(*prebid, "MOBILE_LAZY_FIRST_LOAD" to true, "AD_REFRESH_MAX_MOBILE" to 1)
        farSlot(view, top = 15_000)
        view.load()

        view.beginNewPlacement("/acme/feed#2")

        assertEquals(0, prebidLoads)
    }

    @Test
    fun `a native slot has no refresh cap to start again and no no-fill to retry`() {
        val (view, parent) = loaded(
            *prebid,
            "NATIVE_ENABLED" to true,
            "AD_REFRESH_MAX_MOBILE" to 1,
            "MOBILE_RETRY_NOFILL_ON_REATTACH" to true,
            "MOBILE_REFRESH_BUDGET_RESET_MINUTES" to 1,
            "MOBILE_PAUSE_REFRESH_DETACHED" to false,
        )
        val asked = reasons

        view.beginNewPlacement("/acme/feed#2")
        parent.reattach(view)

        assertEquals("the one load", listOf("load"), asked)
        assertEquals(asked, reasons)
    }

    @Test
    fun `a new row changes nothing before setup or with refresh off`() {
        val unset = SellwildAdView(activity)
        unset.beginNewPlacement("/acme/feed#1")
        assertEquals("/acme/feed#1", unset.gpidOverride)

        val (view, _) = loaded(*prebid)
        view.renders()
        view.beginNewPlacement("/acme/feed#2")

        assertNull(view.prebid().impOrtbConfig)
        assertEquals(1, prebidLoads)
    }

    @Test
    fun `the clock the budget reads runs with the test's`() {
        // The tests above depend on it: Robolectric's idleFor moves elapsedRealtime.
        val before = SystemClock.elapsedRealtime()
        idleFor(MINUTE)
        assertEquals(MINUTE, SystemClock.elapsedRealtime() - before)
    }

    private companion object {
        const val ACTIVITY = 1
        const val MINUTE = 60_000L
    }
}
