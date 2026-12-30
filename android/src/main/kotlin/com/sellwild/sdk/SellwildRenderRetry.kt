package com.sellwild.sdk

import android.os.Handler
import android.os.Looper
import android.view.View

/**
 * MOBILE_RENDER_RETRY (default OFF): a won creative failed to render, so ask once more about
 * a second later. One retry per failure: if the retry fails to render too, the slot waits for
 * its normal refresh. Main thread only.
 *
 * @param isPaused the host has the view paused.
 */
internal class SellwildRenderRetry(
    private val view: View,
    private val isPaused: () -> Boolean,
    private val ask: () -> Unit,
) {
    private val handler = Handler(Looper.getMainLooper())

    /** The request that is out now is the retry. */
    private var inFlight = false

    /** The slot was filled, or loads afresh. */
    fun reset() {
        inFlight = false
    }

    /** Drop the pending retry, if any. */
    fun cancel() = handler.removeCallbacksAndMessages(null)

    /** The slot's request failed; [auctionFailed] when the auction did, not the creative it won. */
    fun failed(enabled: Boolean, auctionFailed: Boolean, refreshMax: Int, hasRefreshBudget: Boolean) {
        val wasRetry = inFlight
        inFlight = false
        val retries = SellwildAdRules.retriesAfterRenderFailure(
            enabled = enabled,
            auctionFailed = auctionFailed,
            wasRetry = wasRetry,
            attached = view.isAttachedToWindow,
            paused = isPaused(),
            inBackground = SellwildAppState.shared.isBackground,
            refreshMax = refreshMax,
            hasRefreshBudget = hasRefreshBudget,
        )
        if (!retries) return
        cancel()
        handler.postDelayed({
            // Still on screen, running and in front a second later.
            if (view.isAttachedToWindow && !isPaused() && !SellwildAppState.shared.isBackground) {
                inFlight = true
                ask()
            }
        }, SellwildAdRules.RENDER_RETRY_DELAY_MS)
    }
}
