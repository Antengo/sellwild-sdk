package com.sellwild.sdk

import com.sellwild.sdk.core.FeedRow
import com.sellwild.sdk.core.FeedSchedule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The feed's rows as [SellwildFeedView] builds them with [FeedSchedule]. Pins down that ad
 * rows do not depend on listings: when the listings fetch fails (zero listings) the
 * schedule's ad rows still render.
 */
class SellwildFeedSchedulerTest {

    private fun buildRows(cfg: SellwildConfig, schedule: String, listings: List<SellwildListing>): List<FeedRow> =
        FeedSchedule.build(
            schedule,
            listings,
            cfg.mobileZids,
            FeedSchedule.bannerZone(cfg.mobileBannerZid, cfg.bannerZid, cfg.bottomBannerZid),
        ) { SellwildGpid.resolveBase(cfg.remoteJson, it) }.value

    private fun placeholderRows(cfg: SellwildConfig, schedule: String): List<FeedRow> =
        FeedSchedule.placeholderRows(
            schedule,
            cfg.mobileZids,
            FeedSchedule.bannerZone(cfg.mobileBannerZid, cfg.bannerZid, cfg.bottomBannerZid),
        ) { SellwildGpid.resolveBase(cfg.remoteJson, it) }.value

    private val config = SellwildConfig(
        partnerCode = "acme",
        mobileZids = listOf("101", "102"),
        mobileBannerZid = "201",
    )

    private fun listing(id: String) = SellwildListing(id = id, status = "active", title = "Item $id")

    @Test
    fun `zero listings still yields the schedule's ad rows`() {
        val rows = buildRows(config, "LLGLLBLD", emptyList())

        assertEquals(
            listOf(
                FeedRow.Header,
                FeedRow.GamAd("101"),
                FeedRow.Banner("201"),
                FeedRow.DirectAd("102"),
            ),
            rows,
        )
    }

    @Test
    fun `zero listings and no configured zones yields only the header`() {
        val noZones = SellwildConfig(partnerCode = "acme")

        assertEquals(
            listOf<FeedRow>(FeedRow.Header),
            buildRows(noZones, "LLGLLBLD", emptyList()),
        )
    }

    @Test
    fun `rebuilding with the same inputs yields equal rows`() {
        // The feed skips a rebind when a repeated failure produces the same rows.
        assertEquals(
            buildRows(config, "LLGLLB", emptyList()),
            buildRows(config, "LLGLLB", emptyList()),
        )
    }

    @Test
    fun `listings interleave with the same ad rows once they load`() {
        val a = listing("a")
        val b = listing("b")
        val c = listing("c")

        val rows = buildRows(config, "LLGLLB", listOf(a, b, c))

        assertEquals(
            listOf(
                FeedRow.Header,
                FeedRow.Listing(a),
                FeedRow.Listing(b),
                FeedRow.GamAd("101"),
                FeedRow.Listing(c),
                FeedRow.Banner("201"),
            ),
            rows,
        )
    }

    @Test
    fun `ad rows carry the configured gpid with zero listings`() {
        val withGpid = config.copy(remoteJson = """{"GPID_BASE":"/acme/feed"}""")

        val rows = buildRows(withGpid, "GB", emptyList())

        // Two slots share one base → disambiguated in row order.
        assertEquals(
            listOf(
                FeedRow.Header,
                FeedRow.GamAd("101", "/acme/feed#1"),
                FeedRow.Banner("201", "/acme/feed#2"),
            ),
            rows,
        )
    }

    // ── Ads before listings (MOBILE_FEED_ADS_BEFORE_LISTINGS) ────────────────

    @Test
    fun `placeholder rows are the top of the schedule with stand-ins for listings`() {
        val rows = placeholderRows(config, "LLGLLGLLG")

        assertEquals(
            listOf(
                FeedRow.Header,
                FeedRow.Placeholder(0),
                FeedRow.Placeholder(1),
                FeedRow.GamAd("101"),
                FeedRow.Placeholder(2),
                FeedRow.Placeholder(3),
                FeedRow.GamAd("102"),
            ),
            rows,
        )
    }

    @Test
    fun `placeholder rows without an ad row are just the header`() {
        assertEquals(listOf<FeedRow>(FeedRow.Header), placeholderRows(config, "LLLLLLG"))
        assertEquals(
            listOf<FeedRow>(FeedRow.Header),
            placeholderRows(SellwildConfig(partnerCode = "example"), "LLGLLG"),
        )
    }

    @Test
    fun `placeholder rows carry the GPIDs of the full feed and report its dropped ad rows`() {
        val rows = FeedSchedule.placeholderRows("LGLLLLGB", listOf("101"), null) { "/acme/feed" }

        assertEquals(
            listOf(FeedRow.Header, FeedRow.Placeholder(0), FeedRow.GamAd("101", "/acme/feed#1")),
            rows.value.take(3),
        )
        assertEquals("the fifth stand-in and all after it wait for the listings", 6, rows.value.size)
        assertEquals(listOf("COL1 B rows dropped: no banner zone (1)"), rows.issues.map { it.message })
        // No stand-ins asked for: the header alone.
        assertEquals(
            listOf<FeedRow>(FeedRow.Header),
            FeedSchedule.placeholderRows("GLG", listOf("101"), null, count = 0) { null }.value,
        )
    }

    @Test
    fun `row keys tell the kinds of row apart`() {
        val rows = listOf(
            FeedRow.Header,
            FeedRow.Placeholder(0),
            FeedRow.Listing(listing("a")),
            FeedRow.GamAd("1"),
            FeedRow.DirectAd("1"),
            FeedRow.Banner("2"),
        )

        assertEquals(
            listOf("header", "placeholder:0", "listing:a#1", "ad:0:G:1", "ad:1:D:1", "ad:2:B:2"),
            FeedSchedule.keys(rows),
        )
    }

    @Test
    fun `listings replace their stand-ins and every ad row stays`() {
        val before = placeholderRows(config, "LLGLLGLLG")
        val after = buildRows(config, "LLGLLGLLG", (1..6).map { listing("$it") })

        val changes = SellwildFeedDiff.changes(FeedSchedule.keys(before), FeedSchedule.keys(after))!!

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
        val before = placeholderRows(config, "LLGLLGLLG")
        val after = buildRows(config, "LLGLLGLLG", emptyList())

        val changes = SellwildFeedDiff.changes(FeedSchedule.keys(before), FeedSchedule.keys(after))!!

        assertEquals(listOf(1, 2, 4, 5), changes.removed)
        assertEquals(listOf(3), changes.inserted)
    }

    @Test
    fun `row keys are unique even when a listing repeats`() {
        val rows = buildRows(config, "LLGLL", listOf(listing("1"), listing("1"), listing("2")))
        val keys = FeedSchedule.keys(rows)
        assertEquals(keys.size, keys.toSet().size)
    }

    // ── Local files mixed in below what the reader has seen (spec 8.3) ───────

    private fun mixedRows(schedule: String, kept: List<FeedRow>, listings: List<SellwildListing>): List<FeedRow> =
        FeedSchedule.build(schedule, listings, listOf("101", "102"), "201", kept) { "/acme/feed" }.value

    @Test
    fun `kept rows come out the same and the slots below take the new listings`() {
        val (a, b, c) = listOf("a", "b", "c").map { listing(it) }
        val x = listing("x")
        val before = mixedRows("LLGLBL", emptyList(), listOf(a, b, c))

        val after = mixedRows("LLGLBL", before.take(4), listOf(a, b, x, c))

        assertEquals(before.take(4), after.take(4))
        assertEquals(
            listOf(
                FeedRow.Header,
                FeedRow.Listing(a),
                FeedRow.Listing(b),
                FeedRow.GamAd("101", "/acme/feed#1"),
                FeedRow.Listing(x),
                FeedRow.Banner("201", "/acme/feed#2"),
                FeedRow.Listing(c),
            ),
            after,
        )
    }

    @Test
    fun `a listing slot that was empty among the kept rows stays empty`() {
        val (a, x, y) = listOf("a", "x", "y").map { listing(it) }
        val before = mixedRows("LGLGLL", emptyList(), listOf(a))
        assertEquals(4, before.size)

        // All four were on screen: x would push the second ad down, so it goes below it.
        val after = mixedRows("LGLGLL", before, listOf(a, x, y))

        assertEquals(before + FeedRow.Listing(x) + FeedRow.Listing(y), after)
        // The header alone was: every slot is free.
        val free = mixedRows("LGLGLL", before.take(1), listOf(a, x, y))
        assertEquals(listOf(a, x, y), free.filterIsInstance<FeedRow.Listing>().map { it.listing })
        assertEquals(FeedRow.Listing(x), free[3])
    }

    @Test
    fun `listings below that change order are put in anew, and the ad rows still stay`() {
        val old = listOf("header", "listing:1#1", "ad:0", "listing:2#1", "listing:3#1", "ad:1")
        val new = listOf("header", "listing:1#1", "ad:0", "listing:3#1", "listing:2#1", "ad:1")
        fun below(new: List<String>, kept: Int) =
            SellwildFeedDiff.changesBelow(old, new, kept, FeedSchedule::isListingKey)

        assertNull(SellwildFeedDiff.changes(old, new))
        assertEquals(SellwildFeedDiff.Changes(removed = listOf(3, 4), inserted = listOf(3, 4)), below(new, 3))
        // In the same order only what changed is touched.
        val oneNew = old.take(3) + "listing:9#1" + old[3] + old[5]
        assertEquals(SellwildFeedDiff.Changes(removed = listOf(4), inserted = listOf(3)), below(oneNew, 3))
        assertNull("ads in another order", below(listOf("header", "ad:1", "ad:0"), 1))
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
