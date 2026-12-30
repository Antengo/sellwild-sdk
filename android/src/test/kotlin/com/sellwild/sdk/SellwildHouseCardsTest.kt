package com.sellwild.sdk

import com.sellwild.sdk.core.FeedRow
import com.sellwild.sdk.core.FeedSchedule
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The house cards of one feed load (spec/FEED-PARITY.md section 3.8). */
@OptIn(ExperimentalCoroutinesApi::class)
class SellwildHouseCardsTest {

    private fun car(id: String, title: String) =
        SellwildListing(
            id = id,
            status = "1",
            title = title,
            photos = listOf(SellwildPhoto("https://img.example/$id.jpg", ""))
        )

    /** Rows of one listing and one ad, twice, then a listing: `1 ad 2 ad 3`. */
    private class Page(override var listings: List<SellwildListing>) : SellwildFeedPage {
        override var rows: List<FeedRow> = build("LGLGL")
        override val rowKeys get() = FeedSchedule.keys(rows)

        fun build(schedule: String) = FeedSchedule.build(schedule, listings, listOf("z1", "z2"), null) { null }.value
    }

    private val feed = listOf(
        car("1", "2020 Ford Focus"),
        car("2", "2021 Kia Rio"),
        car("3", "2022 Honda Fit"),
        car("4", "2019 Mazda 3"),
        car("5", "2018 Audi A4"),
    )
    private val slot1 = "ad:0:G:z1"
    private val slot2 = "ad:1:G:z2"

    private fun TestScope.cards(page: Page = Page(feed), extra: (suspend () -> List<SellwildListing>)?) =
        SellwildHouseCards(this, StandardTestDispatcher(testScheduler), extra, page)

    @Test
    fun `two slots never show the same title or kind`() = runTest {
        val cars =
            listOf(car("c1", "2024 Tesla Model 3"), car("c2", "2023 Tesla Model S"), car("c3", "2020 Volvo XC90"))
        val cards = cards { cars }
        val shown = mutableListOf<String?>()
        cards.resolve(slot1) { shown += it?.id }
        cards.resolve(slot2) { shown += it?.id }
        testScheduler.advanceUntilIdle()
        assertEquals("the second Tesla Model is the first slot's kind", listOf("c1", "c3"), shown)
    }

    @Test
    fun `the cars go in file order, and a car whose title a card shows is left out`() = runTest {
        val cars = listOf(car("c1", "2021 Kia Rio"), car("1", "2025 Fiat 500"), car("c2", "2020 Ford Focus SE"))
        // c2's kind is on the feed and beside the first slot, not beside the second.
        val cards = cards { cars }
        val shown = mutableListOf<String?>()
        cards.resolve(slot2) { shown += it?.id }
        testScheduler.advanceUntilIdle()
        assertEquals(listOf("c2"), shown)
        cards.resolve(slot1) { shown += it?.id }
        testScheduler.advanceUntilIdle()
        assertEquals("nothing fits: the feed's own", "4", shown.last())
    }

    @Test
    fun `the files are asked for once, by the first slot, and only then`() = runTest {
        var asked = 0
        val cards = cards {
            asked++
            listOf(car("c1", "2024 Tesla Model 3"))
        }
        testScheduler.advanceUntilIdle()
        assertEquals(0, asked)
        cards.resolve(slot1) { }
        cards.resolve(slot2) { }
        testScheduler.advanceUntilIdle()
        var third: SellwildListing? = null
        cards.resolve(slot1) { third = it }
        assertEquals("in place once it is known", "c1", third?.id)
        assertEquals(1, asked)
    }

    @Test
    fun `each slot waits 1500 ms at most, then the feed fills it`() = runTest {
        val cars = CompletableDeferred<List<SellwildListing>>()
        val cards = cards { cars.await() }
        val shown = mutableListOf<String?>()
        cards.resolve(slot1) { shown += it?.id }
        testScheduler.advanceTimeBy(1000)
        cards.resolve(slot2) { shown += it?.id }
        testScheduler.advanceTimeBy(500)
        assertTrue(shown.isEmpty())
        testScheduler.runCurrent()
        assertEquals("1500 ms after it asked", listOf("4"), shown)

        testScheduler.advanceTimeBy(499)
        cars.complete(listOf(car("c1", "2024 Tesla Model 3")))
        testScheduler.runCurrent()
        assertEquals("the second slot's wait was not over", listOf("4", "c1"), shown)
        // The first slot has picked.
        cards.resolve(slot1) { shown += it?.id }
        assertEquals("4", shown.last())
    }

    @Test
    fun `files that give nothing or never answer leave no slot empty`() = runTest {
        for (extra in listOf<suspend () -> List<SellwildListing>>({ emptyList() }, { awaitCancellation() })) {
            val scope = TestScope(testScheduler)
            val cards = SellwildHouseCards(scope, StandardTestDispatcher(testScheduler), extra, Page(feed))
            val shown = mutableListOf<String?>()
            cards.resolve(slot1) { shown += it?.id }
            cards.resolve(slot2) { shown += it?.id }
            testScheduler.advanceUntilIdle()
            assertEquals("two of the feed's that no card shows", setOf("4", "5"), shown.toSet())
        }
    }

    @Test
    fun `a slot is known by its row's name, wherever the row goes`() = runTest {
        val page = Page(feed)
        val cards = cards(page, null)
        var first: SellwildListing? = null
        cards.resolve(slot1) { first = it }
        assertEquals("4", first?.id)
        assertTrue(cards.noteShown(slot1))
        assertFalse("a redraw counts nothing new", cards.noteShown(slot1))
        assertTrue(cards.noteShown(slot2))

        page.listings = listOf(car("c9", "2020 Seat Leon")) + feed
        page.rows = page.build("LLLGLGL")
        cards.resolve(slot1) { first = it }
        assertEquals("4", first?.id)
    }

    @Test
    fun `no listing and no car is no card, and a row that is gone has none`() = runTest {
        val empty = cards(Page(emptyList()), null)
        var asked = 0
        empty.resolve(slot1) {
            asked++
            assertNull(it)
        }
        cards(Page(feed), null).resolve("ad:9:G:z9") {
            asked++
            assertNull(it)
        }
        assertEquals(2, asked)
    }
}
