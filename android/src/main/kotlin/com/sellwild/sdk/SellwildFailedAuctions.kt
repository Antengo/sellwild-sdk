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

/** One slot's failed auctions in a row. */
internal class FailedAuctionStreak {
    var count = 0
        private set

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
        return reachedFailedAuctionCap(count, max)
    }
}
