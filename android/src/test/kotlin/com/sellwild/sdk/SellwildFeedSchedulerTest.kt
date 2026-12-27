package com.sellwild.sdk

import com.sellwild.sdk.SellwildFeedView.Row
import org.junit.Assert.*
import org.junit.Test

/**
 * Unit tests for [SellwildFeedScheduler] — the pure row scheduler behind
 * [SellwildFeedView]. Pins down that ad rows do not depend on listings: when
 * the listings fetch fails (zero listings) the schedule's ad rows still render.
 */
class SellwildFeedSchedulerTest {

    private val config = SellwildConfig(
        partnerCode = "acme",
        mobileZids = listOf("101", "102"),
        mobileBannerZid = "201",
    )

    private fun listing(id: String) = SellwildListing(id = id, status = "active", title = "Item $id")

    @Test
    fun `zero listings still yields the schedule's ad rows`() {
        val rows = SellwildFeedScheduler.buildRows(config, "LLGLLBLD", emptyList())

        assertEquals(
            listOf(
                Row.Header,
                Row.GamAd("101"),
                Row.Banner("201"),
                Row.DirectAd("102"),
            ),
            rows,
        )
    }

    @Test
    fun `zero listings and no configured zones yields only the header`() {
        val noZones = SellwildConfig(partnerCode = "acme")

        assertEquals(
            listOf<Row>(Row.Header),
            SellwildFeedScheduler.buildRows(noZones, "LLGLLBLD", emptyList()),
        )
        assertEquals(
            listOf<Row>(Row.Header),
            SellwildFeedScheduler.buildRows(null, "LLGLLBLD", emptyList()),
        )
    }

    @Test
    fun `rebuilding with the same inputs yields equal rows`() {
        // The feed skips a rebind when a repeated failure produces the same rows.
        assertEquals(
            SellwildFeedScheduler.buildRows(config, "LLGLLB", emptyList()),
            SellwildFeedScheduler.buildRows(config, "LLGLLB", emptyList()),
        )
    }

    @Test
    fun `listings interleave with the same ad rows once they load`() {
        val a = listing("a")
        val b = listing("b")
        val c = listing("c")

        val rows = SellwildFeedScheduler.buildRows(config, "LLGLLB", listOf(a, b, c))

        assertEquals(
            listOf(
                Row.Header,
                Row.Listing(a),
                Row.Listing(b),
                Row.GamAd("101"),
                Row.Listing(c),
                Row.Banner("201"),
            ),
            rows,
        )
    }

    @Test
    fun `ad rows carry the configured gpid with zero listings`() {
        val withGpid = config.copy(remoteJson = """{"GPID_BASE":"/acme/feed"}""")

        val rows = SellwildFeedScheduler.buildRows(withGpid, "GB", emptyList())

        // Two slots share one base → disambiguated in row order.
        assertEquals(
            listOf(
                Row.Header,
                Row.GamAd("101", "/acme/feed#1"),
                Row.Banner("201", "/acme/feed#2"),
            ),
            rows,
        )
    }

    // ── Ads before listings (MOBILE_FEED_ADS_BEFORE_LISTINGS) ────────────────

    @Test
    fun `placeholder rows are the top of the schedule with stand-ins for listings`() {
        val rows = SellwildFeedScheduler.placeholderRows(config, "LLGLLGLLG")

        assertEquals(
            listOf(
                Row.Header,
                Row.Placeholder(0), Row.Placeholder(1), Row.GamAd("101"),
                Row.Placeholder(2), Row.Placeholder(3), Row.GamAd("102"),
            ),
            rows,
        )
    }

    @Test
    fun `placeholder rows without an ad row are just the header`() {
        assertEquals(listOf(Row.Header), SellwildFeedScheduler.placeholderRows(config, "LLLLLLG"))
        assertEquals(
            listOf(Row.Header),
            SellwildFeedScheduler.placeholderRows(SellwildConfig(partnerCode = "example"), "LLGLLG"),
        )
        assertEquals(listOf(Row.Header), SellwildFeedScheduler.placeholderRows(null, "LLGLLG"))
    }

    @Test
    fun `listings replace their stand-ins and every ad row stays`() {
        val before = SellwildFeedScheduler.placeholderRows(config, "LLGLLGLLG")
        val after = SellwildFeedScheduler.buildRows(config, "LLGLLGLLG", (1..6).map { listing("$it") })

        val changes = SellwildFeedDiff.changes(SellwildFeedScheduler.keys(before), SellwildFeedScheduler.keys(after))!!

        // Out: the four stand-ins. In: six listings and the third ad row.
        assertEquals(listOf(1, 2, 4, 5), changes.removed)
        assertEquals(listOf(1, 2, 4, 5, 7, 8, 9), changes.inserted)
        assertEquals(before.size - changes.removed.size + changes.inserted.size, after.size)
        // The two ad rows that were on screen are not touched.
        assertEquals(after[3], before[3])
        assertEquals(after[6], before[6])
    }

    @Test
    fun `a failed listings fetch drops the stand-ins and keeps the ad rows`() {
        val before = SellwildFeedScheduler.placeholderRows(config, "LLGLLGLLG")
        val after = SellwildFeedScheduler.buildRows(config, "LLGLLGLLG", emptyList())

        val changes = SellwildFeedDiff.changes(SellwildFeedScheduler.keys(before), SellwildFeedScheduler.keys(after))!!

        assertEquals(listOf(1, 2, 4, 5), changes.removed)
        assertEquals(listOf(3), changes.inserted)
    }

    @Test
    fun `row keys are unique even when a listing repeats`() {
        val rows = SellwildFeedScheduler.buildRows(config, "LLGLL", listOf(listing("1"), listing("1"), listing("2")))
        val keys = SellwildFeedScheduler.keys(rows)
        assertEquals(keys.size, keys.toSet().size)
    }

    @Test
    fun `no diff when shared rows change order or a key repeats`() {
        assertNull(SellwildFeedDiff.changes(listOf("a", "b", "c"), listOf("b", "a", "c")))
        assertNull(SellwildFeedDiff.changes(listOf("a", "a"), listOf("a")))
        assertNull(SellwildFeedDiff.changes(listOf("a"), listOf("b", "b")))
        assertEquals(
            SellwildFeedDiff.Changes(removed = emptyList(), inserted = emptyList()),
            SellwildFeedDiff.changes(listOf("a", "b"), listOf("a", "b")),
        )
        assertEquals(
            SellwildFeedDiff.Changes(removed = listOf(0, 1), inserted = listOf(0)),
            SellwildFeedDiff.changes(listOf("a", "b"), listOf("c")),
        )
    }
}
