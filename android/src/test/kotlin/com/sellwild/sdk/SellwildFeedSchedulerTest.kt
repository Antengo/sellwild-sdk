package com.sellwild.sdk

import com.sellwild.sdk.core.FeedRow
import com.sellwild.sdk.core.FeedSchedule
import org.junit.Assert.assertEquals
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
}
