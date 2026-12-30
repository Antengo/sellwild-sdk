package com.sellwild.sdk

import com.sellwild.sdk.core.FeedRow
import com.sellwild.sdk.core.FeedSchedule
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/** The feed as a house slot sees it when it picks. */
internal interface SellwildFeedPage {
    val listings: List<SellwildListing>
    val rows: List<FeedRow>

    /** The names of [rows] ([FeedSchedule.keys]). */
    val rowKeys: List<String>
}

/**
 * The house cards of one feed load (spec/FEED-PARITY.md section 3.8): the listing each empty
 * ad slot shows. A slot is known by its row's name, which stays when rows are put in above it,
 * and picks once. Main thread only.
 *
 * @param extraCars reads the car lane's extra files, on [io]; null with no lane on.
 */
internal class SellwildHouseCards(
    private val scope: CoroutineScope,
    private val io: CoroutineDispatcher,
    private val extraCars: (suspend () -> List<SellwildListing>)?,
    private val page: SellwildFeedPage,
) {
    private val picks = HashMap<String, SellwildListing>()
    private val shown = HashSet<String>()
    private var files: Deferred<List<SellwildListing>>? = null

    /**
     * Gives [done] the listing for the slot named [slot]: an extra car (the files are asked
     * for by the first slot, and each slot waits 1.5 s for them at most), else the feed's own
     * pick. Null when there is none.
     */
    fun resolve(slot: String, done: (SellwildListing?) -> Unit) {
        val more = extraCars
        val known = picks[slot]
        if (known != null || more == null) {
            done(known ?: pick(slot, emptyList()))
            return
        }
        val cars = files ?: scope.async(io) { more() }.also { files = it }
        // Undispatched: with the files here already, the slot fills in place.
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            done(pick(slot, withTimeoutOrNull(SellwildLocalFeeds.EXTRA_CARS_WAIT_MS) { cars.await() }.orEmpty()))
        }
    }

    /** The slot's card goes up. True the first time in this load: drawn again, it counts nothing new. */
    fun noteShown(slot: String): Boolean = shown.add(slot)

    private fun pick(slot: String, cars: List<SellwildListing>): SellwildListing? {
        val row = page.rowKeys.indexOf(slot)
        val chosen = picks[slot]
            ?: if (row < 0) null else SellwildLocalFeeds.pickExtraCar(cars, carsAround(row)) ?: feedListing(row)
        if (chosen != null) picks[slot] = chosen
        return chosen
    }

    private fun feedListing(row: Int): SellwildListing? =
        FeedSchedule.houseListing(page.listings, page.rows, row, picks.values.mapTo(HashSet()) { it.id })

    /** The card at [row]: its listing, or its house card's. */
    private fun cardAt(row: Int): SellwildListing? = when (val shown = page.rows[row]) {
        is FeedRow.Listing -> shown.listing
        else -> picks[page.rowKeys[row]]
    }

    /** Every card on the feed, the other house cards included, and the nearest ones before and after [row]. */
    private fun carsAround(row: Int): SellwildLocalFeeds.PageCars {
        val cards = page.rows.indices.mapNotNull(::cardAt)
        val before = (row - 1 downTo 0).firstNotNullOfOrNull(::cardAt)
        val after = (row + 1 until page.rows.size).firstNotNullOfOrNull(::cardAt)
        return SellwildLocalFeeds.PageCars(
            ids = cards.mapTo(HashSet()) { it.id },
            titles = cards.mapTo(HashSet()) { SellwildLocalFeeds.titleKey(it.title) },
            kinds = cards.mapTo(HashSet()) { SellwildLocalFeeds.carKind(it.title) },
            neighborKinds = listOfNotNull(before, after).mapTo(HashSet()) { SellwildLocalFeeds.carKind(it.title) },
        )
    }
}
