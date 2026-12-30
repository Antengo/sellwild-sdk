package com.sellwild.sdk

import com.sellwild.sdk.core.RemoteValues

/**
 * Remote-config switches for ad loading, and the rules they turn on. Every
 * switch is off unless the config sets it, and off means the SDK behaves as it
 * did before the switch existed. Pure (no Android classes), so the parsing and
 * the rules are unit-tested on the JVM. iOS has the same keys and rules in
 * `SellwildAdRules.swift`.
 */
@Suppress("TooManyFunctions") // one small pure rule per switch, tested one by one
internal object SellwildAdRules {

    /** Minutes since the last render after which the refresh cap starts again. 0 = never. */
    const val KEY_REFRESH_BUDGET_RESET_MINUTES = "MOBILE_REFRESH_BUDGET_RESET_MINUTES"

    /** With refresh off, ask once more each time an unfilled slot comes back on screen. */
    const val KEY_RETRY_NOFILL_ON_REATTACH = "MOBILE_RETRY_NOFILL_ON_REATTACH"

    /** Ask once more, about a second later, when a won creative fails to render. */
    const val KEY_RENDER_RETRY = "MOBILE_RENDER_RETRY"

    /** Hold the first request until the slot is within about one screen of view. */
    const val KEY_LAZY_FIRST_LOAD = "MOBILE_LAZY_FIRST_LOAD"

    /** Send `banner.pos` for feed ads: 1 for the ad at the top, 3 for the rest. */
    const val KEY_BANNER_POS = "MOBILE_BANNER_POS"

    /** Build the feed's ad rows before the listings arrive. */
    const val KEY_FEED_ADS_BEFORE_LISTINGS = "MOBILE_FEED_ADS_BEFORE_LISTINGS"

    /** A longer [KEY_REFRESH_BUDGET_RESET_MINUTES] is a mistake, and counts as unset. */
    private const val MAX_RESET_MINUTES = 100_000
    private const val MS_PER_MINUTE = 60_000

    /** Wait before the one new request after a render failure. */
    const val RENDER_RETRY_DELAY_MS = 1_000L

    /** OpenRTB `banner.pos` values. */
    const val POS_ABOVE_THE_FOLD = 1
    const val POS_BELOW_THE_FOLD = 3

    private fun value(remoteJson: String?, key: String): Any? = RemoteValues.optAny(remoteObject(remoteJson), key)

    /** The ad view's switches, read once per config so a reattach parses nothing. */
    data class Switches(
        val refreshBudgetResetMs: Long = 0,
        val retryNoFillOnReattach: Boolean = false,
        val renderRetry: Boolean = false,
        val lazyFirstLoad: Boolean = false,
    )

    /** One view's [switches], parsed again only when its config changes. */
    class SwitchesReader {
        private var source: String? = null
        private var read = Switches()

        fun of(remoteJson: String?): Switches {
            if (remoteJson != source) {
                read = switches(remoteJson)
                source = remoteJson
            }
            return read
        }
    }

    fun switches(remoteJson: String?): Switches {
        val obj = remoteObject(remoteJson) ?: return Switches()
        return Switches(
            refreshBudgetResetMs = resetMs(RemoteValues.optAny(obj, KEY_REFRESH_BUDGET_RESET_MINUTES)),
            retryNoFillOnReattach = truthy(RemoteValues.optAny(obj, KEY_RETRY_NOFILL_ON_REATTACH)),
            renderRetry = truthy(RemoteValues.optAny(obj, KEY_RENDER_RETRY)),
            lazyFirstLoad = truthy(RemoteValues.optAny(obj, KEY_LAZY_FIRST_LOAD)),
        )
    }

    /** A switch written as true/false, 1/0, or the text "true", "1", "yes", "on". */
    fun truthy(value: Any?, default: Boolean = false): Boolean = when (value) {
        is Boolean -> value
        is Number -> RemoteValues.isNotZero(value)
        is String -> value.trim().lowercase() in setOf("1", "true", "yes", "on")
        else -> default
    }

    fun flag(remoteJson: String?, key: String): Boolean = truthy(value(remoteJson, key))

    /** A number written as a number or as text. Null for anything else. */
    fun number(value: Any?): Double? = when (value) {
        is Boolean -> null
        is Number -> value.toDouble()
        is String -> value.trim().toDoubleOrNull()
        else -> null
    }?.takeIf { it.isFinite() }

    /** [KEY_REFRESH_BUDGET_RESET_MINUTES] in milliseconds. 0 (off) when unset, not a number, or negative. */
    fun refreshBudgetResetMs(remoteJson: String?): Long =
        resetMs(value(remoteJson, KEY_REFRESH_BUDGET_RESET_MINUTES))

    private fun resetMs(value: Any?): Long {
        val minutes = number(value) ?: 0.0
        return if (minutes > 0 && minutes <= MAX_RESET_MINUTES) (minutes * MS_PER_MINUTE).toLong() else 0
    }

    /**
     * Whether the refresh cap starts again: the switch is on, the slot has
     * rendered, and that render is at least [resetMs] old.
     */
    fun budgetResets(resetMs: Long, lastRenderAtMs: Long?, nowMs: Long): Boolean =
        resetMs > 0 && lastRenderAtMs != null && nowMs - lastRenderAtMs >= resetMs

    /**
     * Whether a slot coming back on screen asks once more: only with refresh
     * off (a slot that refreshes already retries), and only when its last
     * request left it without an ad.
     */
    fun retriesNoFillOnReattach(enabled: Boolean, refreshMax: Int, slotFailed: Boolean): Boolean =
        enabled && refreshMax <= 0 && slotFailed

    /**
     * Whether a failure gets one new request: a won creative that failed to
     * render (not an auction with no bids), not itself the retry, with the slot
     * attached, the app in front, and room in the refresh cap.
     */
    @Suppress("LongParameterList") // the doc's conditions, one each
    fun retriesAfterRenderFailure(
        enabled: Boolean,
        auctionFailed: Boolean,
        wasRetry: Boolean,
        attached: Boolean,
        paused: Boolean,
        inBackground: Boolean,
        refreshMax: Int,
        hasRefreshBudget: Boolean,
    ): Boolean =
        enabled && !auctionFailed && !wasRetry && attached && !paused && !inBackground &&
            (refreshMax <= 0 || hasRefreshBudget)

    /**
     * `banner.pos` for a feed ad, or null to send none. Only the ad directly
     * under the feed header counts as above the fold.
     */
    fun bannerPosition(enabled: Boolean, rowIndex: Int?): Int? = when {
        !enabled || rowIndex == null || rowIndex < 0 -> null
        rowIndex <= 1 -> POS_ABOVE_THE_FOLD
        else -> POS_BELOW_THE_FOLD
    }

    /**
     * Whether a slot is within one screen of the visible area. [top] and
     * [bottom] are the slot's edges measured from the top of the screen.
     */
    fun isNearViewport(top: Int, bottom: Int, screenHeight: Int): Boolean =
        screenHeight > 0 && bottom >= -screenHeight && top <= 2 * screenHeight

    /**
     * Whether a slot that stopped asking starts again when the feed gives it a
     * new row: it had stopped (cap spent, or too many failed auctions), and is
     * not waiting for a resume that will ask anyway.
     */
    fun asksAgainOnNewPlacement(hadStopped: Boolean, waitingForResume: Boolean): Boolean =
        hadStopped && !waitingForResume
}
