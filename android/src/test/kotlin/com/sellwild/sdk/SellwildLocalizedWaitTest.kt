package com.sellwild.sdk

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SellwildLocalizedWaitTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    @After
    fun stop() = scope.cancel()

    private fun answer(limitMs: Long, fetch: suspend () -> Result<Int>): Int? =
        runBlocking { SellwildLocalizedListings.firstAnswer(scope, limitMs, fetch) }

    @Test
    fun aFileInTimeIsUsed() = assertEquals(7, answer(5_000) { Result.success(7) })

    @Test
    fun aFailureDoesNotWaitForTheLimit() {
        val start = System.nanoTime()
        assertNull(answer(30_000) { Result.failure(IllegalStateException("HTTP 403")) })
        assertTrue(elapsedMs(start) < 10_000)
    }

    /** As HttpURLConnection does: the read blocks its thread and ignores cancellation. */
    @Test
    fun aBlockedReadDoesNotHoldTheFeed() {
        val start = System.nanoTime()
        assertNull(answer(100) { withContext(Dispatchers.IO) { Thread.sleep(4_000); Result.success(7) } })
        assertTrue("waited for the blocked read", elapsedMs(start) < 3_000)
    }

    private fun elapsedMs(start: Long) = (System.nanoTime() - start) / 1_000_000
}
