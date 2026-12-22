package com.sellwild.sdk

import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Keeps the feed header readable on whatever is behind it. Pure ARGB maths (no
 * Android classes), so it is unit-testable on the JVM.
 */
internal object SellwildTextContrast {
    /** WCAG AA for large or bold text. Below this a configured color is replaced. */
    const val MIN_CONTRAST = 3.0

    const val LIGHT_TEXT = 0xFFFFFFFF.toInt()
    const val DARK_TEXT = 0xFF111827.toInt()

    /** What we assume is behind a see-through feed once the host says which mode it is in. */
    private const val DARK_SURFACE = 0xFF121212.toInt()
    private const val LIGHT_SURFACE = 0xFFFFFFFF.toInt()

    /**
     * The color behind the header, or `null` when it can't be known.
     *
     * [ownBackground] is the feed's own background color, `null` if it has none
     * or isn't a plain color. An opaque one is the answer. Through anything else
     * the host's screen shows, which a view can't see, so only [darkMode] (from
     * the host's [SellwildColorMode]) can tell. Without it we don't guess from the
     * device's dark mode: a light-only app on a dark phone would get white on white.
     */
    fun backdrop(ownBackground: Int?, darkMode: Boolean?): Int? {
        val own = ownBackground ?: 0
        if (alpha(own) == 255) return own
        val dark = darkMode ?: return null
        return over(own, if (dark) DARK_SURFACE else LIGHT_SURFACE)
    }

    /** [preferred] if it is readable on [backdrop] (or that is unknown), else light or dark text. */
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
