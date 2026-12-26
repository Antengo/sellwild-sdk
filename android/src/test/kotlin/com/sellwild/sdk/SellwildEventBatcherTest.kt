package com.sellwild.sdk

import com.sellwild.sdk.SellwildEventBatcher.Companion.FLUSH_INTERVAL_MS
import com.sellwild.sdk.SellwildEventBatcher.Companion.MAX_BATCH
import com.sellwild.sdk.SellwildEventBatcher.Companion.MAX_QUEUE
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.delay
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

/** Unit tests for [SellwildEventBatcher]: when events are sent, and in what groups. */
@OptIn(ExperimentalCoroutinesApi::class)
class SellwildEventBatcherTest {
    private val sent = mutableListOf<List<Int>>()
    private var fail = false
    private var postMs = 0L

    private fun TestScope.batcher() = SellwildEventBatcher<Int>(this) { batch ->
        delay(postMs)
        sent += batch
        fail
    }

    /** A batcher whose first event has already gone out. */
    private fun TestScope.warm() = batcher().also {
        it.track(0)
        runCurrent()
        sent.clear()
    }

    @Test
    fun `the first event goes out at once, later ones together after the interval`() = runTest {
        val b = batcher()
        b.track(0)
        runCurrent()
        assertEquals(listOf(listOf(0)), sent)

        b.track(1)
        advanceTimeBy(FLUSH_INTERVAL_MS - 1)
        b.track(2)
        runCurrent()
        assertEquals("not before the interval", 1, sent.size)
        advanceTimeBy(2)
        assertEquals(listOf(listOf(0), listOf(1, 2)), sent)
        advanceUntilIdle()
        assertEquals("nothing left to send", 2, sent.size)
    }

    @Test
    fun `a full batch does not wait`() = runTest {
        val b = warm()
        (1..MAX_BATCH).forEach { b.track(it) }
        runCurrent()
        assertEquals(listOf((1..MAX_BATCH).toList()), sent)
    }

    @Test
    fun `events that arrive during a send wait for the next batch`() = runTest {
        val b = warm()
        postMs = 500
        b.track(1)
        advanceTimeBy(FLUSH_INTERVAL_MS + 100) // the send is under way
        b.track(2)
        b.track(3)
        advanceTimeBy(1_000)
        assertEquals(listOf(listOf(1)), sent)
        advanceUntilIdle()
        assertEquals(listOf(listOf(1), listOf(2, 3)), sent)
    }

    @Test
    fun `going to the background sends what is queued, and later events at once`() = runTest {
        val b = warm()
        b.track(1)
        b.onAppBackgrounded()
        runCurrent()
        b.track(2)
        runCurrent()
        assertEquals(listOf(listOf(1), listOf(2)), sent)

        b.onAppForegrounded()
        b.track(3)
        runCurrent()
        assertEquals("batching again", 2, sent.size)
        advanceUntilIdle()
        assertEquals(listOf(3), sent.last())
    }

    @Test
    fun `a failed batch is sent again on the timer, with newer events after it`() = runTest {
        val b = warm()
        fail = true
        b.track(1)
        b.track(2)
        advanceTimeBy(FLUSH_INTERVAL_MS + 1)
        fail = false
        b.track(3)
        runCurrent()
        assertEquals(listOf(listOf(1, 2)), sent)
        advanceUntilIdle()
        assertEquals(listOf(listOf(1, 2), listOf(1, 2, 3)), sent)
    }

    @Test
    fun `an outage makes one try per interval, keeps the newest events, then drains in batches`() = runTest {
        val b = warm()
        fail = true
        (1..MAX_QUEUE + 50).forEach { b.track(it) }
        runCurrent()
        sent.clear()
        advanceTimeBy(FLUSH_INTERVAL_MS + 1)
        (1..5).forEach { b.track(MAX_QUEUE + 50 + it) }
        runCurrent()
        assertEquals("a backlog doesn't make new events send at once", 1, sent.size)

        fail = false
        sent.clear()
        advanceUntilIdle()
        assertEquals(MAX_QUEUE / MAX_BATCH, sent.size)
        assertEquals((56..MAX_QUEUE + 55).toList(), sent.flatten())
    }

    @Test
    fun `flush sends now and leaves no timer behind`() = runTest {
        val b = warm()
        b.track(1)
        b.flush()
        assertEquals(listOf(listOf(1)), sent)
        advanceUntilIdle()
        assertEquals(1, sent.size)
    }

    @Test
    fun `add alone sends nothing until flush`() = runTest {
        val b = batcher()
        b.add(1)
        advanceUntilIdle()
        assertEquals(0, sent.size)
        b.flush()
        assertEquals(listOf(listOf(1)), sent)
    }
}
