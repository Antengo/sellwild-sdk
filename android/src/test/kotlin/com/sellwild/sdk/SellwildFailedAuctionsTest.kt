package com.sellwild.sdk

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SellwildFailedAuctionsTest {

    @Test
    fun auctionFailuresCount() {
        listOf(
            "No bids: There are no bids or bids don't have required targeting keywords",
            "Failed to load bids: No internet connection detected",
            "Failed to load bids: timeout",
            "SDK internal error: Invalid bid response: Initialization failed: No internet connection detected",
        ).forEach { assertTrue(it, isFailedAuction(it)) }
        assertTrue(isFailedAuction(null))
    }

    @Test
    fun renderFailuresDoNotCount() {
        assertFalse(isFailedAuction("SDK internal error: Creative factory Timeout"))
        assertFalse(isFailedAuction("SDK internal error: Creative Timeout"))
    }

    @Test
    fun cap() {
        assertFalse(reachedFailedAuctionCap(2, 3))
        assertTrue(reachedFailedAuctionCap(3, 3))
        assertTrue(reachedFailedAuctionCap(4, 3))
        assertFalse(reachedFailedAuctionCap(100, 0))
        assertFalse(reachedFailedAuctionCap(100, -1))
    }

    @Test
    fun aStreakCountsAuctionsUntilItIsReset() {
        val streak = FailedAuctionStreak()
        assertFalse(streak.reachesCap("No bids", 2))
        assertFalse("a render failure is not an auction", streak.reachesCap("Creative Timeout", 2))
        assertFalse(streak.hasReached(2))
        assertTrue(streak.reachesCap("No bids", 2))
        assertTrue(streak.hasReached(2))
        streak.reset()
        assertFalse(streak.hasReached(2))
    }

    @Test
    fun onlyAStoppedSlotWithBudgetRestartsOnReattach() {
        assertTrue(restartsOnReattach(stoppedByFailures = true, hasRefreshBudget = true))
        // Still refreshing: a reattach must not add an auction.
        assertFalse(restartsOnReattach(stoppedByFailures = false, hasRefreshBudget = true))
        // Refresh cap spent: the last ad stays.
        assertFalse(restartsOnReattach(stoppedByFailures = true, hasRefreshBudget = false))
        assertFalse(restartsOnReattach(stoppedByFailures = false, hasRefreshBudget = false))
    }
}
