package com.sellwild.sdk

import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import com.sellwild.sdk.failures.SellwildFailureCode
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.robolectric.Shadows.shadowOf
import java.time.Duration

/**
 * The feed drawn in steps (spec/FEED-PARITY.md 8.3): the ads do not wait for a dead listings
 * host, the cards do not wait for the local files, and those go in below what the reader has
 * seen.
 */
internal class SellwildFeedViewStepsTest : FeedStepsRig() {

    private val adsOnly = listOf(0, 2, 2, 2)
    private val full = listOf(0, 1, 1, 2, 1, 1, 2, 1, 1, 2)

    // ── The ads and a dead listings host ─────────────────────────────────────

    @Test
    fun `the ads go up after the first miss and keep their requests when the retry brings the cards`() {
        val feed = feed()
        feed.load()
        idle()
        show(feed)
        assertEquals(0, ads.network.gamLoads.size)

        answer(listingsUrl, SellwildFetch.Timeout)

        assertEquals("before the retry is even sent", adsOnly, feed.types())
        assertEquals(3, ads.network.gamLoads.size)
        assertTrue(waiting.isEmpty())
        assertTrue("not an error yet", calls.calls.none { it.startsWith("error") })
        assertTrue(events.named("listingsError").isEmpty())
        val before = feed.adViews()

        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")

        assertEquals(full, feed.types())
        assertEquals(listOf("1", "2", "ad", "3", "4", "ad", "5", "6", "ad"), feed.rows())
        assertEquals("the same ads, moved", before.toSet(), feed.adViews().toSet())
        assertEquals("asked for once", 3, ads.network.gamLoads.size)
        assertEquals(listOf("load", "ready:6"), calls.calls.filter { it != "height" })
        assertEquals(1, events.named("view").size)
        assertEquals(1, events.named("firstAdViewed").size)
        assertTrue(events.named("listingsError").isEmpty())
    }

    @Test
    fun `the ads stay when the retry misses too, and only then is it an error`() {
        val feed = feed()
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, SellwildFetch.Timeout)
        val before = feed.adViews()

        passRetryWait()
        answer(listingsUrl, SellwildFetch.Timeout)

        assertEquals(adsOnly, feed.types())
        assertEquals(before, feed.adViews())
        assertEquals(3, ads.network.gamLoads.size)
        assertEquals(listOf("error:Timed out loading $listingsUrl"), calls.calls.filter { it != "height" })
        assertEquals(1, events.named("listingsError").size)
        assertEquals(1, events.named("view").size)
    }

    @Test
    fun `with ads before listings the first miss moves nothing, and the retry's cards take the stand-ins' places`() {
        val feed = feed("MOBILE_FEED_ADS_BEFORE_LISTINGS" to true)
        show(feed)
        val early = feed.types()
        assertEquals(listOf(0, 5, 5, 2, 5, 5, 2), early)
        val before = feed.adViews()

        answer(listingsUrl, SellwildFetch.Timeout)
        assertEquals("the ads are up already", early, feed.types())
        assertEquals(before, feed.adViews())

        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        assertEquals(full, feed.types())
        assertEquals(before, feed.adViews().take(2))
        assertEquals("the two early ads and the third", 3, ads.network.gamLoads.size)
    }

    @Test
    fun `with ads before listings and none among the stand-ins, the first miss draws them`() {
        val feed = feed("MOBILE_FEED_ADS_BEFORE_LISTINGS" to true, "COL1" to "LLLLLLG")
        show(feed)
        assertEquals(listOf(0), feed.types())

        answer(listingsUrl, SellwildFetch.Timeout)

        assertEquals(listOf(0, 2), feed.types())
    }

    // ── The local files ──────────────────────────────────────────────────────

    @Test
    fun `cards go up without the cars, which go in below the rows on screen`() {
        val feed = feed(lane)
        feed.load()
        idle()
        show(feed, height = 600)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        assertEquals(listOf("1", "2", "ad", "3", "4", "ad", "5", "6", "ad"), feed.rows())
        assertEquals(listOf("load", "ready:6"), calls.calls.filter { it != "height" })
        val recycler = feed.recycler()
        val rows = (0 until recycler.childCount).map(recycler::getChildAt)
        val onScreen = rows.filter { it.getGlobalVisibleRect(android.graphics.Rect()) }
        assertTrue("some rows are on screen and some not", onScreen.size in 2 until rows.size)
        val places = onScreen.map { it to it.top }
        val seen = feed.rows().take(onScreen.size - 1)
        val adViews = feed.adViews()

        answerCars("c1", "c2", "c3")

        assertEquals("the rows on screen did not move", places, places.map { (row, _) -> row to row.top })
        assertEquals(seen, feed.rows().take(seen.size))
        assertTrue(feed.rows().toString(), feed.rows().any { it.startsWith("c") })
        assertEquals("the ad rows are the same", adViews.toSet(), feed.adViews().toSet())
        assertEquals(3, ads.network.gamLoads.size)
        assertEquals("the host hears of one load", listOf("load", "ready:6"), calls.calls.filter { it != "height" })
        assertEquals(1, events.named("view").size)
    }

    @Test
    fun `cars that answer before a frame is drawn go in as in a full load`() {
        val feed = feed(lane)
        feed.load()
        idle()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        answerCars("c1", "c2", "c3")

        show(feed)

        assertEquals(listOf("1", "c1", "2", "c2", "3", "c3"), feed.cards())
    }

    @Test
    fun `slices are drawn at once, and the listings feed is never asked for`() {
        val feed = feed("SLICES" to true)
        feed.load()
        idle()
        show(feed)
        assertEquals("the slices come first", listOf(slices), waiting.map { it.first })
        answer(slices, SellwildFetch.Body("""{"slices":["s-a1"]}"""))
        answer(slice, "6", "5", "4", "20", "21", "22")

        assertEquals(listOf("6", "5", "ad", "4", "20", "ad", "21", "22", "ad"), feed.rows())
        assertTrue(waiting.isEmpty())
        assertEquals(3, ads.network.gamLoads.size)
        feed.click("20")
        assertEquals("s-a1", events.named("click").single().getJSONObject("attributes").getString("swr"))
    }

    @Test
    fun `slices that miss put the ads up, and the feed's cards join them`() {
        val feed = feed("SLICES" to true)
        feed.load()
        idle()
        show(feed)
        answer(slices, SellwildFetch.Http(404))
        assertEquals(adsOnly, feed.types())
        val before = feed.adViews()

        answer(listingsUrl, "1", "2", "3", "4", "5", "6")

        assertEquals(full, feed.types())
        assertEquals(before.toSet(), feed.adViews().toSet())
        assertEquals("asked for once", 3, ads.network.gamLoads.size)
        assertEquals(listOf(SellwildFailureCode.FEED_SLICE_MISSING), events.codes)
        feed.click("1")
        assertEquals("manifest", events.named("click").single().getJSONObject("attributes").getString("swv"))
    }

    @Test
    fun `at 1500 ms with no cards the ads go up alone, and at 3000 ms the feed that is in is shown`() {
        val feed = feed("SLICES" to true)
        feed.load()
        idle()
        show(feed)
        assertEquals(0, feed.adViews().size)

        pass(SellwildFeedSlices.BACKUP_MS)
        assertEquals(adsOnly, feed.types())
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        assertEquals("the slices may still come", adsOnly, feed.types())

        pass(SellwildFeedSlices.WAIT_MS - SellwildFeedSlices.BACKUP_MS)
        assertEquals(full, feed.types())
        assertEquals(3, ads.network.gamLoads.size)
        assertEquals("a slow slice is not reported", emptyList<String>(), events.codes)
        answer(slices, SellwildFetch.Body("""{"slices":["s-a1"]}"""))
        assertEquals("a late slice changes nothing", listOf("1", "2", "3", "4", "5", "6"), feed.cards())
        assertEquals(listOf("load", "ready:6"), calls.calls.filter { it != "height" })
    }

    @Test
    fun `cars that are not here 2000 ms after the cards are left out for the rest of the load`() {
        val feed = feed(lane)
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")

        pass(SellwildLocalFeeds.LOCAL_WAIT_MS)
        answerCarsLate("c1", "c2")

        assertEquals(listOf("1", "2", "3", "4", "5", "6"), feed.cards())
    }

    /** The cars' manifest answers after nobody waits for it: no slice is asked for. */
    private fun answerCarsLate(vararg ids: String) {
        answer(carManifest, SellwildFetch.Body("""{"v":1,"lane":"examplecars","state":"tx","slices":["car-a"]}"""))
        assertTrue("${ids.toList()} are not asked for", waiting.isEmpty())
    }

    @Test
    fun `rows the reader scrolled past keep their places too`() {
        val feed = feed(lane)
        feed.load()
        idle()
        val host = show(feed, height = 600)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        // The whole feed goes by, and the reader is back at its top.
        host.scrollTo(0, 2_600)
        idleFor(50)
        // Robolectric draws no frame: this is the call each real one starts with.
        feed.viewTreeObserver.dispatchOnPreDraw()
        host.scrollTo(0, 0)

        answerCars("c1", "c2", "c3")

        assertEquals(listOf("1", "2", "3", "4", "5", "6"), feed.cards())
    }

    @Test
    fun `local files with nothing in them leave every row alone`() {
        val feed = feed(lane)
        feed.load()
        idle()
        show(feed, height = 300)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        val rows = feed.rows()
        answer(carManifest, SellwildFetch.Http(404))
        waiting.toList().forEach { (url, _) -> answer(url, SellwildFetch.Http(404)) }

        assertEquals(rows, feed.rows())
        assertEquals(3, ads.network.gamLoads.size)
        assertEquals(emptyList<String>(), events.codes)
    }

    @Test
    fun `a house card whose extra cars are on their way at a reload takes the feed's own pick`() {
        val feed = feed(lane, "COL1" to "LLG")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        val twoSlices = """{"v":1,"lane":"examplecars","state":"tx","slices":["car-a","car-b"]}"""
        answer(carManifest, SellwildFetch.Body(twoSlices))
        val first = waiting.single().first
        answer(first, "c1")
        val ad = feed.adViews().single()
        checkNotNull(ad.listener).onAdFailed(ad, "No fill.")
        idle()
        val extra = waiting.single()

        feed.refresh()
        idle()
        answer(listingsUrl, "1", "2")
        waiting.remove(extra)
        extra.second.complete(SellwildFetch.Body(body("c2")))
        idle()
        assertEquals("the old load's cars are not used", View.VISIBLE, ad.visibility)

        idleFor(2_000)
        assertEquals("the wait for them is over", View.GONE, ad.visibility)
        assertTrue(feed.rows().none { it == "c2" })
    }

    @Test
    fun `an empty feed is drawn with its ads and reported once, and no local file changes it`() {
        val feed = feed(lane)
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl)
        assertEquals(adsOnly, feed.types())
        assertEquals(listOf("load", "ready:0"), calls.calls.filter { it != "height" })
        assertEquals(listOf(SellwildFailureCode.LISTINGS_RESULT_MISSING), events.codes)

        answerCars("c1")

        assertEquals(adsOnly, feed.types())
        assertEquals(listOf(SellwildFailureCode.LISTINGS_RESULT_MISSING), events.codes)
        assertEquals(3, ads.network.gamLoads.size)
    }

    // ── Events, detach and reload ────────────────────────────────────────────

    private fun feedViews(): List<JSONObject> = events.named("feedView").map { it.getJSONObject("attributes") }

    @Test
    fun `one feedView has the cards of both steps, the cars counted once they are drawn`() {
        val feed = feed(lane, "COL1" to "LLLL")
        feed.load()
        idle()
        val parent = show(feed, height = 300)
        answer(listingsUrl, "1", "2", "3", "4")
        foreground(feed)
        idleFor(1_500)
        feed.click("1")

        answerCars("c1", "c2")
        for (v in listOf(parent, parent.parent as View)) v.layoutParams = v.layoutParams.apply { this.height = 5_000 }
        idleFor(50)
        idleFor(1_500)
        assertEquals("the load goes on", 0, feedViews().size)
        feed.dispatchWindowVisibilityChanged(View.GONE)

        val sent = feedViews().single()
        assertEquals("the tap before the cars", "1", sent.getString("pf_fk"))
        assertEquals("ok", sent.getString("pf_cr"))
        assertEquals("car-a", sent.getString("pf_cf"))
        val cars = feed.cards().count { it.startsWith("c") }
        assertTrue("$cars cars drawn", cars > 0)
        assertEquals("$cars", sent.getString("pf_cs"))
        assertEquals("the seen card is counted once", 1, events.named("view").size)
    }

    @Test
    fun `a reader who leaves within a second and comes back is still counted`() {
        val feed = feed("COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        foreground(feed)
        feed.dispatchWindowVisibilityChanged(View.GONE)
        assertEquals("nothing seen, nothing to say", 0, feedViews().size)

        feed.dispatchWindowVisibilityChanged(View.VISIBLE)
        foreground(feed)
        idleFor(2_000)
        feed.click("1")
        feed.dispatchWindowVisibilityChanged(View.GONE)

        val sent = feedViews().single()
        assertEquals("base", sent.getString("pf_fx"))
        assertEquals("1", sent.getString("pf_fk"))
    }

    @Test
    fun `a reader who leaves within a second of a feed with cars is still counted`() {
        val feed = feed(lane, "COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        answerCars("c1")
        foreground(feed)
        feed.dispatchWindowVisibilityChanged(View.GONE)
        assertEquals("only why the cars were shown: that can wait", 0, feedViews().size)

        feed.dispatchWindowVisibilityChanged(View.VISIBLE)
        foreground(feed)
        idleFor(2_000)
        feed.click("1")
        feed.dispatchWindowVisibilityChanged(View.GONE)

        val sent = feedViews().single()
        assertEquals("base", sent.getString("pf_fx"))
        assertEquals("1", sent.getString("pf_fk"))
        assertEquals("ok", sent.getString("pf_cr"))
    }

    @Test
    fun `a load nobody saw still says why its cars were or were not shown, once it is over`() {
        val feed = feed(lane, "COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        answerCars("c1")
        feed.dispatchWindowVisibilityChanged(View.GONE)
        assertEquals(0, feedViews().size)

        feed.destroy()

        assertEquals("ok", feedViews().single().getString("pf_cr"))
    }

    @Test
    fun `a feed detached while its cars are on their way still gets them, and does not load again`() {
        val feed = feed(lane)
        feed.load()
        idle()
        show(feed, height = 300)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")

        val parent = feed.parent as FrameLayout
        parent.removeView(feed)
        answerCars("c1", "c2", "c3")
        parent.addView(feed)
        idle()
        idleFor(50)

        assertTrue(feed.rows().toString(), feed.rows().any { it.startsWith("c") })
        assertTrue("no second load", waiting.isEmpty())
        assertEquals(listOf("load", "ready:6"), calls.calls.filter { it != "height" })
    }

    @Test
    fun `a refresh drops the last load's cars and draws the new feed at once`() {
        val feed = feed(lane)
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        val stale = waiting.single()

        feed.refresh()
        idle()
        answer(listingsUrl, "7", "8")
        assertEquals(listOf("7", "8"), feed.cards())
        stale.second.complete(SellwildFetch.Http(404))
        idle()

        assertEquals(listOf("7", "8"), feed.cards())
        assertEquals(listOf("load", "ready:2", "load", "ready:2"), calls.calls.filter { it != "height" })
    }

    @Test
    fun `a refresh whose first try misses leaves the loaded feed alone`() {
        val feed = feed("COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")

        feed.refresh()
        idle()
        answer(listingsUrl, SellwildFetch.Timeout)

        assertEquals(listOf("1", "2"), feed.cards())
    }

    @Test
    fun `a tap the app handles counts as a tap, on a feed card and on a car`() {
        val feed = feed(lane, "COL1" to "LLLLL")
        calls.consumeTaps = true
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2", "3", "4")
        answerCars("c1")
        idleFor(1_500)
        feed.click("1")
        feed.click("c1")
        setForeground(feed, false)

        assertEquals(listOf("tap:1", "tap:c1"), calls.calls.filter { it.startsWith("tap") })
        val sent = feedViews().single()
        assertEquals(
            "both go off sellwild.com",
            listOf("1", "1", "1", "1"),
            listOf("pf_fk", "pf_fo", "pf_ck", "pf_co").map(sent::getString)
        )
        assertEquals("the app opens it", null, shadowOf(activity).nextStartedActivity)
    }

    @Test
    fun `a refresh that fails leaves the old load able to send its feedView`() {
        val feed = feed("COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")

        feed.refresh()
        idle()
        answer(listingsUrl, SellwildFetch.Http(404))
        idleFor(2_000)
        feed.click("1")
        assertEquals("the load is not over", 0, feedViews().size)
        setForeground(feed, false)

        val sent = feedViews().single()
        assertEquals("1", sent.getString("pf_fk"))
        assertEquals("1,2", sent.getString("pf_ids"))
    }

    @Test
    fun `a load that is replaced or torn down before its cards were up sends no feedView`() {
        val feed = feed(lane, "COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        val first = waiting.single()

        feed.refresh()
        idle()
        first.second.complete(SellwildFetch.Body(body("7", "8")))
        idle()
        assertTrue("the replaced load draws nothing", feed.cards().isEmpty())
        feed.destroy()
        waiting.last().second.complete(SellwildFetch.Body(body("1", "2")))
        idle()

        assertEquals(0, feedViews().size)
        assertEquals(emptyList<String>(), calls.calls.filter { it != "height" })
    }

    // ── The background (spec section 6) ──────────────────────────────────────

    @Test
    fun `no timer runs while the app is in the background, and a second in view starts over`() {
        val feed = feed("COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "7", "8")
        // The feed itself has been seen, so only the cards' clock is left for the next load.
        idleFor(2_000)
        feed.refresh()
        idle()
        answer(listingsUrl, "1", "2")
        assertEquals("the first load's", "7,8", feedViews().single().getString("pf_ids"))
        idleFor(500)

        setForeground(feed, false)
        idle()
        assertEquals(
            "nothing is posted for later",
            Duration.ZERO,
            shadowOf(Looper.getMainLooper()).nextScheduledTaskTime
        )
        idleFor(5_000)
        setForeground(feed, true)
        idleFor(600)
        setForeground(feed, false)
        assertEquals("600 ms is no second", 1, feedViews().size)

        setForeground(feed, true)
        idleFor(1_500)
        setForeground(feed, false)
        assertEquals("1,2", feedViews().last().getString("pf_ids"))
    }

    @Test
    fun `time off the window is no time in view`() {
        val feed = feed("COL1" to "LL")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        idleFor(400)
        val parent = feed.parent as FrameLayout
        parent.removeView(feed)
        idleFor(5_000)
        parent.addView(feed)
        idleFor(600)
        setForeground(feed, false)
        assertEquals(0, feedViews().size)
    }

    @Test
    fun `a feed attached in the background loads when the reader is back`() {
        val feed = feed()
        show(feed)
        val parent = feed.parent as FrameLayout
        parent.removeView(feed)
        waiting.clear()
        setForeground(parent, false)

        parent.addView(feed)
        idle()
        assertTrue("nothing is asked for", waiting.isEmpty())

        setForeground(parent, true)
        idle()
        assertEquals(listOf(listingsUrl), waiting.map { it.first })
        // Once: coming back again asks for nothing more.
        setForeground(parent, false)
        setForeground(parent, true)
        idle()
        assertEquals(1, waiting.size)
    }

    // ── The app's own storage (spec 8.3.1) ───────────────────────────────────

    @Test
    fun `storage that does not answer holds the first request back 1000 ms, and never the main thread`() {
        val held = HeldDispatcher()
        val answered = SellwildFeedView.apiClient
        SellwildFeedView.apiClient = { ctx ->
            val waits = answered(ctx)
            SellwildAPIClient(ctx, held) { }.apply {
                delayMs = waits.delayMs
                fetcher = waits.fetcher
            }
        }
        val feed = feed("COL1" to "LL")
        feed.load()
        idle()
        val storage = held.takeAll()
        assertEquals("logFailure's attach and the read of the reader id", 2, storage.size)
        assertTrue("the load waits for the id", waiting.isEmpty())

        pass(1000)
        val (report, load) = held.takeAll()
        load.run()
        idle()
        assertEquals("the load went on without it", listOf(listingsUrl), waiting.map { it.first })

        // The read and the report come through later. The report is one.
        (storage + report).forEach(Runnable::run)
        held.runAll()
        assertEquals(listOf(SellwildFailureCode.STORAGE_READ_EXCEPTION), events.codes)
        assertEquals("uid", events.failures.single().getJSONObject("attributes").getString("ctx.op"))
        answer(listingsUrl, "1", "2")
        held.runAll()
        idle()
        val url = feed.urlFor(SellwildListing(id = "9", status = "1", title = "x"))!!
        assertTrue("this load has no reader id: $url", "sw_wuid" !in url)
    }
}
