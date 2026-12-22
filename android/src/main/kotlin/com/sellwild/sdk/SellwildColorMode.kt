package com.sellwild.sdk

import android.content.res.Configuration

/**
 * How [SellwildFeedView] decides whether the screen behind it is light or dark.
 * Only matters when the app makes the feed's background see-through; on an
 * opaque background the header text adapts by itself.
 */
enum class SellwildColorMode {
    /** Default. Don't guess: the configured header colors are used as they are. */
    UNSPECIFIED,

    /** Follow the device's (or the activity's own) dark mode, and changes to it. */
    SYSTEM,

    /** The app's screen is light, whatever the device's dark mode says. */
    LIGHT,

    /** The app's screen is dark, whatever the device's dark mode says. */
    DARK;

    /** Whether the screen is dark, or `null` when unknown. [uiMode] is `Configuration.uiMode`. */
    internal fun isDark(uiMode: Int): Boolean? = when (this) {
        UNSPECIFIED -> null
        LIGHT -> false
        DARK -> true
        SYSTEM -> when (uiMode and Configuration.UI_MODE_NIGHT_MASK) {
            Configuration.UI_MODE_NIGHT_YES -> true
            Configuration.UI_MODE_NIGHT_NO -> false
            else -> null
        }
    }
}
