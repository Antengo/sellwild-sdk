package com.sellwild.sdk

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Decides when queued events are sent. Matches iOS `SellwildAPIClient`: the first
 * event of the process goes out at once, later ones wait up to [FLUSH_INTERVAL_MS]
 * or until [MAX_BATCH] have built up. Sending each event as it happened opened
 * several connections at a time, because ad callbacks arrive in bursts.
 *
 * Unlike iOS, events added while the app is in the background go out at once,
 * because Android can freeze or kill the process before the timer fires.
 *
 * [send] posts one batch and returns true if it should be sent again later.
 * Thread-safe.
 */
internal class SellwildEventBatcher<E>(
    private val scope: CoroutineScope,
    private val send: suspend (List<E>) -> Boolean,
) {
    // All guarded by `queue`.
    private val queue = mutableListOf<E>()
    private var timer: Job? = null
    private var sentFirst = false
    private var inBackground = false

    /** Queue one event without scheduling a send. */
    fun add(event: E) {
        synchronized(queue) {
            queue.add(event)
            trimLocked()
        }
    }

    /** Queue one event, and send it now or with the next batch. */
    fun track(event: E) {
        val sendNow = synchronized(queue) {
            queue.add(event)
            trimLocked()
            // `==`, not `>=`: with a backlog from an outage, new events must wait
            // for the timer rather than each start a send.
            val now = !sentFirst || inBackground || queue.size == MAX_BATCH
            sentFirst = true
            if (!now) scheduleLocked()
            now
        }
        if (sendNow) scope.launch { flush() }
    }

    fun onAppBackgrounded() {
        synchronized(queue) { inBackground = true }
        scope.launch { flush() }
    }

    fun onAppForegrounded() {
        synchronized(queue) { inBackground = false }
    }

    /**
     * Send everything queued now, at most [MAX_BATCH] per POST so that one
     * oversized body rejected with a 4xx can't drop a whole backlog. Events that
     * arrive while this runs wait for the next batch.
     */
    suspend fun flush() {
        var remaining = synchronized(queue) {
            timer?.cancel()
            timer = null
            queue.size
        }
        while (remaining > 0) {
            val batch = synchronized(queue) {
                val head = queue.subList(0, minOf(remaining, queue.size, MAX_BATCH))
                head.toList().also { head.clear() }
            }
            if (batch.isEmpty()) return
            remaining -= batch.size
            if (send(batch)) {
                // Back to the head, oldest first, and try again on the timer so an
                // outage recovers without a new event.
                synchronized(queue) {
                    queue.addAll(0, batch)
                    trimLocked()
                    scheduleLocked()
                }
                return
            }
        }
        // A flush cancels the timer, so anything left over needs a new one.
        synchronized(queue) { if (queue.isNotEmpty()) scheduleLocked() }
    }

    private fun scheduleLocked() {
        if (timer != null) return
        timer = scope.launch {
            delay(FLUSH_INTERVAL_MS)
            // Clear first, so flush() doesn't cancel the job it is running in.
            synchronized(queue) { timer = null }
            flush()
        }
    }

    // Drop oldest so a persistently-failing endpoint can't grow unbounded
    // (in-memory only; matches the iOS / web cap).
    private fun trimLocked() {
        if (queue.size > MAX_QUEUE) queue.subList(0, queue.size - MAX_QUEUE).clear()
    }

    companion object {
        const val MAX_QUEUE = 1000
        const val MAX_BATCH = 100 // matches iOS maxEventBatch
        const val FLUSH_INTERVAL_MS = 10_000L // matches iOS eventFlushInterval
    }
}
