package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * [SellwildAdSizes.renderedSize]: the fork reports 0 when the winning bid has
 * no `w`/`h`; the host must get the primary size instead.
 */
class SellwildAdSizesTest {

    private val mrec = SellwildAdSizes.Size(300, 250)

    @Test fun keepsReportedSize() {
        assertEquals(SellwildAdSizes.Size(320, 50), SellwildAdSizes.renderedSize(SellwildAdSizes.Size(320, 50), mrec))
    }

    @Test fun zeroSizeFallsBackToPrimary() {
        assertEquals(mrec, SellwildAdSizes.renderedSize(SellwildAdSizes.Size(0, 0), mrec))
    }

    @Test fun halfZeroSizeFallsBackToPrimary() {
        assertEquals(mrec, SellwildAdSizes.renderedSize(SellwildAdSizes.Size(300, 0), mrec))
        assertEquals(mrec, SellwildAdSizes.renderedSize(SellwildAdSizes.Size(0, 250), mrec))
    }

    // ── resolve: tablet size keys ──

    private val remote = """
        {"BANNER_SIZES": ["320x50"],
         "BANNER_SIZES_BY_ZONE": {"acme-mobile-android": ["728x90"]},
         "BANNER_SIZES_TABLET": ["300x600", "320x50"]}
    """.trimIndent()
    private val tall = SellwildAdSizes.Size(300, 600)
    private val banner = SellwildAdSizes.Size(320, 50)

    @Test fun phoneIgnoresTabletKeys() {
        assertEquals(listOf(mrec, banner), SellwildAdSizes.resolve(remote, "1", mrec, isTablet = false))
    }

    @Test fun tabletUsesTabletKeys() {
        assertEquals(listOf(mrec, tall, banner), SellwildAdSizes.resolve(remote, "1", mrec, isTablet = true))
    }

    @Test fun tabletKeyWinsOverPerZone() {
        assertEquals(listOf(mrec, tall, banner), SellwildAdSizes.resolve(remote, "acme-mobile-android", mrec, isTablet = true))
        assertEquals(listOf(mrec, SellwildAdSizes.Size(728, 90)), SellwildAdSizes.resolve(remote, "acme-mobile-android", mrec, isTablet = false))
    }

    @Test fun tabletFallsBackToPhoneKeys() {
        val phoneOnly = """{"BANNER_SIZES_BY_ZONE": {"1": ["320x50"]}, "BANNER_SIZES_TABLET": null}"""
        assertEquals(listOf(mrec, banner), SellwildAdSizes.resolve(phoneOnly, "1", mrec, isTablet = true))
    }

    @Test fun tabletThresholdIs600dp() {
        assertEquals(false, SellwildAdSizes.isTablet(599))
        assertEquals(true, SellwildAdSizes.isTablet(600))
    }
}
