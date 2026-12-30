package com.sellwild.sdk

import android.os.SystemClock
import android.view.View
import com.sellwild.sdk.failures.SellwildLog
import com.sellwild.sdk.timing.SellwildTiming
import java.util.UUID

/**
 * The analytics events of one ad slot, and its ad.firstLoad timing. The view says what
 * happened; this decides what is sent and with which fields: the surface's once-only events
 * ([SellwildFirstAdViewedGuard]), each result, and the per-slot events of
 * `MOBILE_EVENTS_DETAIL` ([SellwildEventDetail]). Main thread only.
 */
@Suppress("TooManyFunctions") // one small method per thing that happens to a slot
internal class SellwildAdSlotEvents(private val view: View, private val slot: Slot) {

    /** What the events say about the slot, read when each is sent. */
    interface Slot {
        /** The zone, or "" when there is none. */
        val zone: String

        /** The feed row this ad is in; null on its own. */
        val row: Int?
        val stack: SellwildAdStack
        val guard: SellwildFirstAdViewedGuard
    }

    private val queue: SellwildEventQueue get() = SellwildEventQueue.shared(view.context)

    /** Tells the slots of one surface apart in the detailed events. */
    private val slotId = UUID.randomUUID().toString().take(SLOT_ID_LENGTH)

    /** When the last request we started went out, until its result (elapsedRealtime). */
    private var requestedAtMs: Long? = null

    /** Bidder of the creative on screen, sent with its click. */
    private var renderedBidder: String? = null
    private val viewSeen = SellwildSeenWatch(view)
    private val adSeen = SellwildSeenWatch(view)

    // The ad.firstLoad timing: started by the first load(), stopped by the first render.
    private var firstLoadTimer: (() -> Long)? = null
    private var firstLoadTimed = false

    /**
     * load() was called: `view`, then `viewSeen` once it has been on screen. Before anything
     * that can hold the request back. Does nothing in a feed, which has already sent its own.
     */
    fun surfaceLoads() {
        val viewEvent = slot.guard.viewEvent(SellwildFirstAdViewedGuard.Surface.AD) ?: return
        queue.track(viewEvent)
        viewSeen.start { queue.track(slot.guard.seenEvent()) }
    }

    /** ad.firstLoad: from the first load() that asks for an ad to the first render, once per zone per process. */
    fun loadStarts() {
        if (firstLoadTimer == null && !firstLoadTimed) firstLoadTimer = SellwildTiming.start("ad.firstLoad", slot.zone)
    }

    /**
     * Every ad request the SDK starts comes through here, right before it goes out. The
     * surface's first one sends `firstAdViewed`, as the web widget does when an auction
     * starts: on GAM_ONLY the plain Google request stands in.
     */
    fun requested(reason: SellwildAdRequestReason) {
        val first = slot.guard.auctionStartEvents()
        first.forEach { queue.track(it) }
        if (first.isNotEmpty()) {
            SellwildLog.debug { "[firstAdViewed] fired once for this ad surface (zone ${slot.zone})" }
        }
        requestedAtMs = SystemClock.elapsedRealtime()
        queue.trackDetail {
            SellwildEventFields("adRequest", reason.key, slot.zone, attributes() + ("stack" to slot.stack.eventName))
        }
    }

    /**
     * `adRenderSucceeded`: an ad was drawn, on every render and refresh. [bidder], its bid's
     * [cpm] and the size where Prebid drew the ad and so knows the winner: the same fields
     * the web widget sends.
     */
    fun rendered(bidder: String? = null, cpm: Double? = null, widthDp: Int = 0, heightDp: Int = 0) {
        stopFirstLoadTimer()
        renderedBidder = bidder
        val size = if (widthDp > 0 && heightDp > 0) mapOf("size" to "${widthDp}x$heightDp") else emptyMap()
        queue.track(
            "adRenderSucceeded",
            action = bidder,
            label = slot.zone,
            amount = cpm?.takeIf { it > 0 },
            attributes = (takeResultDetail() + size).ifEmpty { null },
        )
        adSeen.stop()
        if (!queue.detail) return
        adSeen.start {
            queue.trackDetail { SellwildEventFields("adSeen", bidder, slot.zone, attributes()) }
        }
    }

    /** `adError`: the request, or the creative it won, gave no ad. */
    fun failed(message: String?) {
        adSeen.stop()
        queue.track(
            "adError",
            action = message,
            label = slot.zone,
            attributes = takeResultDetail().ifEmpty { null },
        )
    }

    fun clicked() = queue.track(SellwildSurfaceEvents.adClick(slot.zone, renderedBidder))

    /** `adBlocked`: Boltive blanked the creative [source] won. */
    fun blocked(source: String) {
        adSeen.stop()
        queue.track("adBlocked", action = source, label = slot.zone)
    }

    /** `houseAdImpression`, while detailed events are on: once per row and listing (or image), as on web. */
    fun houseShown(size: AdSize, listingId: String?) = queue.trackDetail {
        slot.guard.houseAdImpression(slot.row, slot.zone, size.width, size.height, listingId)
    }

    fun attachChanged(attached: Boolean) {
        viewSeen.attachChanged(attached)
        adSeen.attachChanged(attached)
    }

    fun stop() {
        viewSeen.stop()
        adSeen.stop()
    }

    /** Which slot of which surface, for the detailed events. */
    private fun attributes(): Map<String, Any?> = slot.guard.attributes() + buildMap {
        put("slot", slotId)
        slot.row?.let { put("row", "$it") }
    }

    /**
     * Added to an ad result while `MOBILE_EVENTS_DETAIL` is on: the slot, and `ms` since the
     * request, unless Prebid started it.
     */
    private fun takeResultDetail(): Map<String, Any?> {
        val requestedAt = requestedAtMs
        requestedAtMs = null
        if (!queue.detail) return emptyMap()
        val ms = requestedAt?.let { mapOf("ms" to "${SystemClock.elapsedRealtime() - it}") }.orEmpty()
        return attributes() + ms
    }

    private fun stopFirstLoadTimer() {
        val timer = firstLoadTimer ?: return
        firstLoadTimer = null
        firstLoadTimed = true
        if (SellwildTiming.claimOnce("ad.firstLoad:${slot.zone}")) timer()
    }

    private companion object {
        const val SLOT_ID_LENGTH = 8
    }
}
