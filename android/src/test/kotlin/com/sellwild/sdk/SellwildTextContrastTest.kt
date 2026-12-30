package com.sellwild.sdk

import com.sellwild.sdk.SellwildTextContrast.DARK_TEXT
import com.sellwild.sdk.SellwildTextContrast.LIGHT_TEXT
import org.junit.Assert.assertEquals
import org.junit.Test

/** Unit tests for [SellwildTextContrast], which keeps the feed header readable. */
class SellwildTextContrastTest {
    private val black = 0xFF000000.toInt()
    private val white = 0xFFFFFFFF.toInt()
    private val scrim = 0x33000000 // 20% black over the host's own screen

    private fun title(preferred: Int, own: Int?, darkMode: Boolean?) =
        SellwildTextContrast.readable(preferred, SellwildTextContrast.backdrop(own, darkMode))

    @Test
    fun `contrast matches the WCAG reference values`() {
        assertEquals(21.0, SellwildTextContrast.contrast(black, white), 0.01)
        assertEquals(1.0, SellwildTextContrast.contrast(white, white), 0.01)
    }

    @Test
    fun `black title on the default dark background becomes light`() {
        assertEquals(LIGHT_TEXT, title(black, 0xFF333333.toInt(), true))
    }

    @Test
    fun `white title on a light background becomes dark`() {
        assertEquals(DARK_TEXT, title(white, 0xFFF5F5F5.toInt(), false))
    }

    @Test
    fun `a readable configured color is kept`() {
        val brand = 0xFF234966.toInt()
        assertEquals(brand, title(brand, white, false))
        assertEquals(black, title(black, white, false))
    }

    @Test
    fun `see-through feed follows the host's dark mode`() {
        assertEquals(LIGHT_TEXT, title(black, scrim, true))
        assertEquals(LIGHT_TEXT, title(black, null, true))
        assertEquals(black, title(black, scrim, false))
        assertEquals(DARK_TEXT, title(white, null, false))
    }

    @Test
    fun `with no color mode set nothing changes on any background`() {
        assertEquals(black, title(black, 0xFF333333.toInt(), null))
        assertEquals(white, title(white, white, null))
        assertEquals(black, title(black, scrim, null))
        assertEquals(white, title(white, null, null))
    }

    @Test
    fun `an opaque background wins over dark mode`() {
        assertEquals(black, title(black, white, true))
    }

    @Test
    fun `over blends by alpha`() {
        assertEquals(0xFFCCCCCC.toInt(), SellwildTextContrast.over(scrim, white))
        assertEquals(white, SellwildTextContrast.over(0, white))
    }
}
