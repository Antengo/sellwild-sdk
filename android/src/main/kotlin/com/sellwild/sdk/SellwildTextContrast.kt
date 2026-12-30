package com.sellwild.sdk

import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Keeps the feed header readable on whatever is behind it. Pure ARGB maths (no
 * Android classes), so it is unit-testable on the JVM.
 */
@Suppress("MagicNumber") // the WCAG formula's own constants, and ARGB byte shifts
internal object SellwildTextContrast {
    /** WCAG AA for large or bold text. Below this a configured color is replaced. */
    const val MIN_CONTRAST = 3.0

    const val LIGHT_TEXT = 0xFFFFFFFF.toInt()
    const val DARK_TEXT = 0xFF111827.toInt()

    /** What we assume is behind a see-through feed. */
    private const val DARK_SURFACE = 0xFF121212.toInt()
    private const val LIGHT_SURFACE = 0xFFFFFFFF.toInt()

    /**
     * The color behind the header, or `null` to leave the header colors alone.
     *
     * [darkMode] comes from the host's [SellwildColorMode]; `null` means the host
     * hasn't opted in, so nothing changes. [ownBackground] is the feed's own
     * background color, `null` if it has none or isn't a plain color. An opaque
     * one is the answer. Through anything else the host's screen shows, which a
     * view can't see, so [darkMode] stands in for it.
     */
    fun backdrop(ownBackground: Int?, darkMode: Boolean?): Int? {
        val dark = darkMode ?: return null
        return over(ownBackground ?: 0, if (dark) DARK_SURFACE else LIGHT_SURFACE)
    }

    /** [preferred] if it is readable on [backdrop] (or there is none), else light or dark text. */
    fun readable(preferred: Int, backdrop: Int?): Int {
        if (backdrop == null || contrast(over(preferred, backdrop), backdrop) >= MIN_CONTRAST) return preferred
        return if (contrast(LIGHT_TEXT, backdrop) >= contrast(DARK_TEXT, backdrop)) LIGHT_TEXT else DARK_TEXT
    }

    /** WCAG contrast ratio of two opaque colors, 1.0 to 21.0. */
    fun contrast(a: Int, b: Int): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /** [top] painted over the opaque [bottom]. */
    fun over(top: Int, bottom: Int): Int {
        val a = alpha(top) / 255.0
        fun mix(shift: Int) =
            (((top ushr shift) and 0xFF) * a + ((bottom ushr shift) and 0xFF) * (1 - a)).roundToInt()
        return (0xFF shl 24) or (mix(16) shl 16) or (mix(8) shl 8) or mix(0)
    }

    private fun alpha(color: Int) = color ushr 24

    private fun luminance(color: Int): Double {
        fun channel(shift: Int): Double {
            val c = ((color ushr shift) and 0xFF) / 255.0
            return if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
}
