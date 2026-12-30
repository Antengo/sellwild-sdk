package com.sellwild.sdk

/**
 * Whether a prebidOnly failure was the auction itself (no bids, offline, bid
 * request timeout or error), as opposed to a won creative that failed to render.
 * Render failures don't count toward [SellwildConfig.maxFailedAuctions]: on slow
 * phones they are common and the next auction often renders.
 */
internal fun isFailedAuction(message: String?): Boolean {
    val m = message ?: return true
    // Prebid's render failures all name the creative ("Creative factory
    // Timeout", "Creative Timeout", ...); everything else is the auction.
    return !m.contains("creative", ignoreCase = true)
}

/** True once [failures] in a row reach [max]. A max of 0 or less never caps. */
internal fun reachedFailedAuctionCap(failures: Int, max: Int): Boolean = max > 0 && failures >= max

/**
 * Whether a slot coming back on screen asks for an ad again: only one the
 * failed-auction cap stopped, and only while its refresh cap still has room. A
 * slot that is still refreshing needs nothing, and a spent one keeps its last ad.
 */
internal fun restartsOnReattach(stoppedByFailures: Boolean, hasRefreshBudget: Boolean): Boolean =
    stoppedByFailures && hasRefreshBudget

/** One slot's failed auctions in a row. */
internal class FailedAuctionStreak {
    private var count = 0

    fun reset() {
        count = 0
    }

    /**
     * Counts a failure with [message] when the auction itself failed; whether refreshing
     * should stop now. Prebid arms the next refresh before it tells its listener, so a
     * stopRefresh() there cancels it. A reattach or load() starts again.
     */
    fun reachesCap(message: String?, max: Int): Boolean {
        if (!isFailedAuction(message)) return false
        count++
        return hasReached(max)
    }

    /** Whether the streak already stopped this slot's refreshing. */
    fun hasReached(max: Int): Boolean = reachedFailedAuctionCap(count, max)
}
