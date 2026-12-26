package com.sellwild.sdk

import android.content.res.Configuration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Unit tests for [SellwildColorMode]. */
class SellwildColorModeTest {
    private val night = Configuration.UI_MODE_TYPE_NORMAL or Configuration.UI_MODE_NIGHT_YES
    private val day = Configuration.UI_MODE_TYPE_NORMAL or Configuration.UI_MODE_NIGHT_NO

    @Test
    fun `system follows the device`() {
        assertEquals(true, SellwildColorMode.SYSTEM.isDark(night))
        assertEquals(false, SellwildColorMode.SYSTEM.isDark(day))
        assertNull(SellwildColorMode.SYSTEM.isDark(Configuration.UI_MODE_NIGHT_UNDEFINED))
    }

    @Test
    fun `light and dark ignore the device`() {
        assertEquals(false, SellwildColorMode.LIGHT.isDark(night))
        assertEquals(true, SellwildColorMode.DARK.isDark(day))
    }

    @Test
    fun `unspecified never guesses`() {
        assertNull(SellwildColorMode.UNSPECIFIED.isDark(night))
        assertNull(SellwildColorMode.UNSPECIFIED.isDark(day))
    }
}
