package com.sellwild.sdk

import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.sellwild.sdk.factories.jsonArrayOf
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The ad rows that are up when a later step of the feed comes in (spec/FEED-PARITY.md 8.3): each
 * keeps its ad, on screen or off it, and an empty one gets a house card no row shows.
 */
internal class SellwildFeedViewKeptAdsTest : FeedStepsRig() {

    /** The feed in its default, scrolling form, [height] px high: rows off screen are recycled. */
    private fun scrolling(vararg overrides: Pair<String, Any?>, height: Int = 900): SellwildFeedView =
        feed(*overrides).apply {
            scrollEnabled = true
            load()
            idle()
            attach(activity, this, 320, height, FrameLayout.LayoutParams(320, height))
            idleFor(50)
        }

    /** Four ad rows, the last below the screen until the reader scrolls. */
    private fun fourAds(): SellwildFeedView {
        val zones = jsonArrayOf("z1", "z2", "z3", "z4")
        // With no animator an ad row that is pushed off goes to the pool at once.
        return scrolling("COL1" to "LLGLLGLLGLLG", "MOBILE_ZID" to zones, height = 750)
            .apply { recycler().itemAnimator = null }
    }

    /** The row at [position], scrolled to. */
    private fun SellwildFeedView.rowAt(position: Int): ViewGroup {
        recycler().scrollToPosition(position)
        idleFor(50)
        return checkNotNull(recycler().findViewHolderForAdapterPosition(position)).itemView as ViewGroup
    }

    private fun noFill(ad: SellwildAdView) {
        checkNotNull(ad.listener).onAdFailed(ad, "No fill.")
        idle()
    }

    /** One feed in a [height] px box, its ads up before its cards, then its ad rows gone to in [order]. */
    private fun checkEarlyAdsStay(height: Int, animated: Boolean, order: List<Int>) {
        val case = "height $height, animated $animated, rows $order"
        val asked = ads.network.gamLoads.size
        val feed = scrolling(height = height)
        if (!animated) feed.recycler().itemAnimator = null
        answer(listingsUrl, SellwildFetch.Timeout)
        val early = feed.adViews()
        assertEquals("$case: all three were on screen", 3, early.size)

        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        idleFor(1_000)
        assertTrue("$case: the cards pushed some off", feed.adViews().size < 3)

        val rows = order.associateWith { feed.rowAt(it).adViews().single() }
        assertEquals("$case: each row has the ad it had", early, listOf(3, 6, 9).map(rows::getValue))
        assertEquals("$case: asked for once", 3, ads.network.gamLoads.size - asked)
        feed.destroy()
    }

    @Test
    fun `in a scrolling feed the ads the cards push off screen keep their rows and their requests`() {
        for (height in listOf(700, 900, 1_200)) {
            for (order in listOf(listOf(3, 6, 9), listOf(9, 6, 3), listOf(6, 9, 3))) {
                checkEarlyAdsStay(height, animated = true, order)
                checkEarlyAdsStay(height, animated = false, order)
            }
        }
    }

    @Test
    fun `an ad row reached for the first time does not take the ad of one that is off screen`() {
        val feed = fourAds()
        answer(listingsUrl, SellwildFetch.Timeout)
        val early = feed.adViews()
        assertEquals("the fourth was below the screen", 3, early.size)

        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6", "7", "8")
        idleFor(1_000)
        val fourth = feed.rowAt(12).adViews().single()

        assertTrue(fourth !in early)
        assertEquals(early.reversed(), listOf(9, 6, 3).map { feed.rowAt(it).adViews().single() })
        assertEquals("one request each", 4, ads.network.gamLoads.size)
    }

    /** A feed of four ads whose fourth row took the row view of an early ad, which is now in none. */
    private fun feedWithAnAdInNoRow(): Pair<SellwildFeedView, SellwildAdView> {
        val feed = fourAds()
        answer(listingsUrl, SellwildFetch.Timeout)
        val early = feed.adViews()
        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6", "7", "8")
        idleFor(1_000)
        feed.rowAt(12)
        return feed to early.first { it.parent == null }
    }

    @Test
    fun `an early ad waiting for its row goes with the feed, or when a refresh draws the rows anew`() {
        val (destroyed, first) = feedWithAnAdInNoRow()
        checkNotNull(first.listener).onAdLoaded(first)
        destroyed.destroy()
        assertEquals("destroy() reaches it", null, first.listener)

        val (refreshed, second) = feedWithAnAdInNoRow()
        refreshed.refresh()
        idle()
        answer(listingsUrl, "9", "8")
        assertEquals("nothing is left to auction for no row", null, second.listener)
    }

    @Test
    fun `an ad with no fill that is in no row draws no card, and gets one when its row is back`() {
        val (feed, ad) = feedWithAnAdInNoRow()
        noFill(ad)
        assertEquals(0, calls.calls.count { it.startsWith("house") })
        assertEquals(View.VISIBLE, ad.visibility)

        for (row in listOf(9, 6, 3)) feed.rowAt(row)
        assertEquals(1, calls.calls.count { it.startsWith("house") })
        assertEquals(View.GONE, ad.visibility)
    }

    @Test
    fun `an ad with no fill before the cards came gets its house card with them`() {
        val feed = feed()
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, SellwildFetch.Timeout)
        val (first, second) = feed.adViews()
        noFill(first)
        assertEquals("no listing to show yet", View.VISIBLE, first.visibility)

        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6", "7", "8")

        assertEquals("the house card shows", View.GONE, first.visibility)
        assertEquals("an ad with no answer yet keeps its slot", View.VISIBLE, second.visibility)
        assertEquals(listOf("house:z1"), calls.calls.filter { it.startsWith("house") })
        checkNotNull(first.listener).onAdLoaded(first)
        assertEquals("a later fill takes the slot back", View.VISIBLE, first.visibility)
    }

    @Test
    fun `an ad with no fill while its row is off screen gets its house card when the row is back`() {
        val feed = scrolling()
        answer(listingsUrl, SellwildFetch.Timeout)
        val early = feed.adViews()
        passRetryWait()
        answer(listingsUrl, "1", "2", "3", "4", "5", "6", "7", "8")
        idleFor(1_000)
        // The last row's own holder now has another row's ad, and both are away.
        feed.rowAt(6)
        feed.recycler().scrollToPosition(0)
        idleFor(50)
        noFill(early[2])
        noFill(early[1])

        feed.rowAt(6)
        assertEquals(View.GONE, early[1].visibility)
        feed.rowAt(9)
        assertEquals(View.GONE, early[2].visibility)
        assertEquals(3, ads.network.gamLoads.size)
        assertEquals(setOf("house:z2", "house:z3"), calls.calls.filter { it.startsWith("house") }.toSet())
    }

    /** Header, 1, 2 and the ad on screen, with 3 and 4 below them; 5 and 6 are in no row. The cars are on their way. */
    private fun carFeedWithAnAd(): Pair<SellwildFeedView, SellwildAdView> {
        val feed = feed(lane, "COL1" to "LLGLL")
        feed.load()
        idle()
        show(feed, height = 1_000)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6")
        assertEquals(listOf("1", "2", "ad", "3", "4"), feed.rows())
        val recycler = feed.recycler()
        val onScreen = (0 until recycler.childCount).map(recycler::getChildAt)
            .filter { it.getGlobalVisibleRect(android.graphics.Rect()) }
        assertEquals("the header, 1, 2 and the ad", 4, onScreen.size)
        return feed to feed.adViews().single()
    }

    private fun SellwildFeedView.houseCard(): String? {
        val r = recycler()
        val row = (0 until r.childCount).map(r::getChildAt).single { it.adViews().isNotEmpty() }
        return if (row.adViews().single().visibility == View.GONE) row.firstText()?.removePrefix("Item ") else null
    }

    @Test
    fun `an ad row that stayed picks its house card from the rows as they are now`() {
        val (feed, ad) = carFeedWithAnAd()
        // Every 2nd: 1 c1 2 c2 3 c3 4 5 6. With 1 and 2 seen, c1 and c2 are next, and 3 c3 4 5 6 are in no row.
        answerCars("c1", "c2", "c3")
        assertEquals(listOf("1", "2", "ad", "c1", "c2"), feed.rows())

        noFill(ad)

        assertEquals("the fourth of those, for the row in place 3", "5", feed.houseCard())
    }

    @Test
    fun `a slot picks once a load, and the mix draws the same card again without counting it`() {
        val (feed, ad) = carFeedWithAnAd()
        noFill(ad)
        // The slot waits for the extra cars, 1.5 s at most.
        assertEquals(null, feed.houseCard())
        idleFor(1_500)
        val card = feed.houseCard()
        assertEquals("one no row shows", true, card in listOf("5", "6"))
        assertEquals(listOf("house:z1"), calls.calls.filter { it.startsWith("house") })

        answerCars("c1", "c2", "c3")
        idleFor(2_000)

        assertEquals(listOf("1", "2", "c1", "c2"), feed.cards().filter { it != card })
        assertEquals("the same card", card, feed.houseCard())
        assertEquals("drawn again, counted once", listOf("house:z1"), calls.calls.filter { it.startsWith("house") })

        // An answer of the ad itself is another matter: one more empty slot.
        noFill(ad)
        assertEquals(card, feed.houseCard())
        assertEquals(2, calls.calls.count { it.startsWith("house") })
    }

    @Test
    fun `an ad with no fill keeps its slot when the feed has no listings`() {
        val feed = feed("COL1" to "LG")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl)
        val ad = feed.adViews().first()

        noFill(ad)

        assertEquals(null, feed.houseCard())
        assertEquals(View.VISIBLE, ad.visibility)
        assertEquals(0, calls.calls.count { it.startsWith("house") })
    }

    @Test
    fun `a new load picks its own house card and counts it`() {
        val feed = feed("COL1" to "LG")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        noFill(feed.adViews().single())
        assertEquals("2", feed.houseCard())

        feed.refresh()
        idle()
        answer(listingsUrl, "7", "8")

        noFillIfAsked(feed)
        assertEquals("8", feed.houseCard())
        assertEquals(2, calls.calls.count { it.startsWith("house") })
    }

    @Test
    fun `a slot that waits for the new load's extra cars does not show the last load's card`() {
        val feed = feed(lane, "COL1" to "LG", "MOBILE_FEED_ADS_BEFORE_LISTINGS" to true)
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2")
        noFill(feed.adViews().single())
        idleFor(1_500)
        assertEquals("2", feed.houseCard())

        feed.refresh()
        idle()
        answer(listingsUrl, "7", "8")
        assertEquals("an empty slot, not a card that is gone", null, feed.houseCard())

        idleFor(1_500)
        assertEquals("8", feed.houseCard())
    }

    /** A refresh that drew every row anew made a new ad, which has not answered yet. */
    private fun noFillIfAsked(feed: SellwildFeedView) {
        if (feed.houseCard() == null) noFill(feed.adViews().single())
    }

    @Test
    fun `extra cars that never come leave no slot empty, also one that asks later`() {
        val feed = feed(lane, "COL1" to "LGLGLG")
        feed.load()
        idle()
        show(feed)
        answer(listingsUrl, "1", "2", "3", "4", "5", "6", "7", "8")
        val (first, second, third) = feed.adViews()
        noFill(first)
        idleFor(1_000)
        noFill(second)
        idleFor(600)
        assertEquals("1.5 s each", listOf(View.GONE, View.VISIBLE), listOf(first.visibility, second.visibility))
        idleFor(1_000)
        assertEquals(View.GONE, second.visibility)
        noFill(third)
        idleFor(1_500)
        assertEquals(View.GONE, third.visibility)
        val cards = feed.cards()
        assertEquals("no house card repeats another", cards.size, cards.toSet().size)
    }
}
