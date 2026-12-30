package com.sellwild.sdk

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import androidx.test.core.app.ApplicationProvider
import com.sellwild.prebid.api.exceptions.AdException
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.failures.SellwildLog
import com.sellwild.sdk.support.NetworkBlockRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner

/**
 * SellwildAdView while the app is in the background: requests wait until it returns
 * (MOBILE_PAUSE_IN_BACKGROUND), and a slot that keeps failing stops asking
 * (MAX_FAILED_AUCTIONS). On Robolectric with a fake ad network.
 */
@RunWith(RobolectricTestRunner::class)
class SellwildAdViewBackgroundTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    @get:Rule
    val ads = AdNetworkRule()

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val prebidOnly = arrayOf<Pair<String, Any?>>(
        "AD_STACK" to "prebidOnly",
        "GAM" to "/1234/fixture",
        "AD_REFRESH_MAX_MOBILE" to 3,
    )

    @Before
    fun capture() {
        CapturedEvents().install()
    }

    private fun adView(
        vararg overrides: Pair<String, Any?>,
        zone: String? = "43",
        ctx: Context = context,
    ): SellwildAdView =
        SellwildAdView(ctx).apply { setup(configWith(*prebidOnly, *overrides), AdSize.MREC_300x250, zone) }

    /** The app's last activity stops, and stays stopped. */
    private fun leaveApp() {
        SellwildAppState.shared.onStopped(ACTIVITY)
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
    }

    private fun returnToApp() {
        SellwildAppState.shared.onStarted(ACTIVITY)
        idle()
    }

    private val prebidLoads: Int get() = ads.network.renderingLoads.size

    private fun noBids() = AdException(AdException.NO_BIDS, "There are no bids")

    // ── Watching the app ─────────────────────────────────────────────────────

    @Test
    fun `the app's activities are watched once installed`() {
        val app = context
        SellwildAppState.install(app)
        SellwildAppState.install(app)
        val activity = Robolectric.buildActivity(Activity::class.java).setup()
        assertFalse(SellwildAppState.shared.isBackground)

        activity.pause().stop()
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
        assertTrue(SellwildAppState.shared.isBackground)

        activity.restart().resume()
        assertFalse(SellwildAppState.shared.isBackground)
        activity.saveInstanceState(android.os.Bundle()).pause().stop().destroy()
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
        assertTrue(SellwildAppState.shared.isBackground)
    }

    @Test
    fun `a context that gives no Application watches nothing`() {
        SellwildAppState.resetForTesting()
        SellwildAppState.install(object : ContextWrapper(context) {
            override fun getApplicationContext(): Context = this
        })

        Robolectric.buildActivity(Activity::class.java).setup().pause().stop()
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)

        assertFalse(SellwildAppState.shared.isBackground)
    }

    // ── load() and resume() ──────────────────────────────────────────────────

    @Test
    fun `a load in the background waits for the app to return`() {
        ads.prebidReady(context)
        val view = adView()
        leaveApp()

        view.load()
        view.resume()
        assertEquals("the load is still what waits", 0, prebidLoads)

        returnToApp()
        assertEquals(1, prebidLoads)
        leaveApp()
        returnToApp()
        assertEquals("held once, asked once", 1, prebidLoads)
    }

    @Test
    fun `a resume in the background waits for the app to return`() {
        ads.prebidReady(context)
        val view = adView()
        view.load()
        view.pause()
        leaveApp()

        view.resume()
        assertEquals(1, prebidLoads)

        returnToApp()
        assertEquals(2, prebidLoads)
    }

    @Test
    fun `a load held in the background and then paused runs on resume`() {
        ads.prebidReady(context)
        val view = adView()
        leaveApp()
        view.load()
        view.pause()

        returnToApp()
        assertEquals("paused by its host", 0, prebidLoads)
        view.resume()
        assertEquals(1, prebidLoads)
    }

    @Test
    fun `leaving while the first load waits for Prebid holds it until the app returns`() {
        val view = adView()
        view.load()
        leaveApp()
        idleFor(LONG)
        assertEquals(0, prebidLoads)

        returnToApp()
        ads.network.finishPrebidInit()
        idleFor(LONG)
        assertEquals(1, prebidLoads)
    }

    @Test
    fun `a GAM refresh that comes due in the background waits for the app to return`() {
        val view = adView("AD_STACK" to "gamOnly")
        view.load()
        view.gam().adListener.onAdLoaded()
        leaveApp()
        idleFor(LONG)
        assertEquals(1, ads.network.gamLoads.size)

        returnToApp()
        assertEquals(2, ads.network.gamLoads.size)
    }

    @Test
    fun `MOBILE_PAUSE_IN_BACKGROUND off keeps loading in the background`() {
        ads.prebidReady(context)
        val view = adView("MOBILE_PAUSE_IN_BACKGROUND" to false)
        leaveApp()

        view.load()

        assertEquals(1, prebidLoads)
    }

    // ── A slot with no ad ────────────────────────────────────────────────────

    @Test
    fun `an empty slot stops asking in the background and asks when the app returns`() {
        ads.prebidReady(context)
        val view = adView()
        view.load()
        view.prebidEvents.onAdFailed(view.prebid(), noBids())
        leaveApp()
        assertEquals(1, prebidLoads)

        returnToApp()
        assertEquals(2, prebidLoads)
    }

    @Test
    fun `an auction that fails in the background is asked again once, when the app returns`() {
        ads.prebidReady(context)
        val view = adView()
        val banner = FakeBanner(context)
        view.load()
        leaveApp()
        repeat(2) { view.prebidEvents.onAdFailed(banner, noBids()) }
        assertEquals(1, prebidLoads)

        returnToApp()
        assertEquals(2, prebidLoads)
    }

    @Test
    fun `a slot filled before the app returns is left alone`() {
        ads.prebidReady(context)
        val view = adView()
        view.load()
        leaveApp()
        view.prebidEvents.onAdFailed(view.prebid(), noBids())
        view.prebidEvents.onAdLoaded(FakeBanner(context))

        returnToApp()

        assertEquals(1, prebidLoads)
    }

    @Test
    fun `an empty slot paused by its host, or with no refresh left, does not ask on return`() {
        ads.prebidReady(context)
        val paused = adView()
        paused.load()
        paused.prebidEvents.onAdFailed(paused.prebid(), noBids())
        paused.pause()
        val spent = adView("AD_REFRESH_MAX_MOBILE" to 1, zone = "44")
        spent.load()
        repeat(2) { spent.prebidEvents.onAdLoaded(FakeBanner(context)) }
        spent.prebidEvents.onAdFailed(spent.prebid(), noBids())
        val noZone = adView(zone = null)
        noZone.prebidEvents.onAdFailed(null, noBids())
        assertEquals(2, prebidLoads)

        leaveApp()
        returnToApp()

        assertEquals(2, prebidLoads)
    }

    @Test
    fun `a kept creative's refresh that comes due in the background waits`() {
        ads.prebidReady(context)
        val activity = newActivity()
        val view = adView("MOBILE_PREBID_KEEP_CREATIVE_ON_REATTACH" to true, ctx = activity)
        attach(activity, view)
        view.load()
        view.prebidEvents.onAdLoaded(FakeBanner(context))
        view.pause()
        view.resume()
        leaveApp()
        idleFor(LONG)
        assertEquals(1, prebidLoads)

        returnToApp()
        assertEquals(2, prebidLoads)
    }

    @Test
    fun `a destroyed view hears nothing when the app returns`() {
        ads.prebidReady(context)
        val view = adView()
        leaveApp()
        view.load()
        view.destroy()

        returnToApp()

        assertEquals(0, prebidLoads)
    }

    // ── MAX_FAILED_AUCTIONS ──────────────────────────────────────────────────

    @Test
    fun `refresh stops after that many failed auctions in a row, and a render starts the count again`() {
        ads.prebidReady(context)
        val view = adView("MAX_FAILED_AUCTIONS" to 2)
        val banner = FakeBanner(context)
        view.load()

        view.prebidEvents.onAdFailed(banner, noBids())
        view.prebidEvents.onAdLoaded(banner)
        view.prebidEvents.onAdFailed(banner, noBids())
        assertEquals(0, banner.stopped)
        SellwildLog.enabled = true
        view.prebidEvents.onAdFailed(banner, noBids())

        assertEquals(1, banner.stopped)
        assertTrue(failures.lines.any { it.contains("refresh stopped after failed auctions, zone 43") })
    }

    @Test
    fun `a won creative that does not render is not a failed auction`() {
        ads.prebidReady(context)
        val view = adView("MAX_FAILED_AUCTIONS" to 1)
        val banner = FakeBanner(context)
        view.load()

        view.prebidEvents.onAdFailed(banner, AdException(AdException.INTERNAL_ERROR, "Creative factory Timeout"))
        assertEquals(0, banner.stopped)
        view.prebidEvents.onAdFailed(null, null)
        assertEquals(0, banner.stopped)
    }

    @Test
    fun `a reattach starts the count of failed auctions again`() {
        ads.prebidReady(context)
        val view = adView("MAX_FAILED_AUCTIONS" to 2)
        val banner = FakeBanner(context)
        view.load()
        view.prebidEvents.onAdFailed(banner, noBids())

        view.pause()
        view.resume()
        assertEquals(2, prebidLoads)
        view.prebidEvents.onAdFailed(banner, noBids())
        assertEquals(0, banner.stopped)
        view.prebidEvents.onAdFailed(banner, noBids())

        assertEquals(1, banner.stopped)
    }

    private companion object {
        const val ACTIVITY = 1

        /** Past the refresh interval and the cold-start wait. */
        const val LONG = 60_000L
    }
}
