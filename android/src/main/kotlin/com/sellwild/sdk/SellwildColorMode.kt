package com.sellwild.sdk

import android.content.res.Configuration

/**
 * Whether [SellwildFeedView] keeps its header text readable on light and dark
 * screens, and how it knows which one it is on. Off unless the app sets it.
 */
enum class SellwildColorMode {
    /** Default. Off: the configured header colors are always used as they are. */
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
