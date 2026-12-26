package com.sellwild.sdk

/**
 * Holds one ad view's requests while the app is in the background, and makes them when it
 * returns (MOBILE_PAUSE_IN_BACKGROUND, on unless turned off). Main thread only.
 *
 * Prebid already holds the refresh of a slot that shows an ad until the slot is visible, but
 * it skips that check after a failed auction, so an empty slot kept asking every interval.
 * Such a slot stops here and asks again as soon as the app returns. A slot with an ad is left
 * alone: its creative stays, so it can still be seen and counted.
 */
internal class SellwildBackgroundHold(
    /** Whether requests wait in the background, read each time: the config can change. */
    private val isOn: () -> Boolean,
    private val slot: Slot,
) : SellwildAppState.Listener {

    /** What the view does for its hold. */
    interface Slot {
        fun load()
        fun resume()

        /** A new prebidOnly auction now. */
        fun askAgain()

        /** Stop Prebid's retry timer. */
        fun stopAsking()

        /** The app returned to an empty slot: a new auction, if the refresh cap allows one. */
        fun refill()

        /** Drops the first request's wait for Prebid to start; whether there was one. */
        fun cancelFirstWait(): Boolean
    }

    /** A request held back in the background. */
    enum class Action { LOAD, RESUME, REFILL }

    private var held: Action? = null

    /** Between pause() and the next resume() or load(). */
    private var isPaused = false

    /** The last prebidOnly auction or render failed, so the slot has no ad. */
    private var isEmpty = false

    private val isInBackground: Boolean
        get() = SellwildAppState.shared.isBackground && isOn()

    /** Whether a load() or resume() waits for the app to return; a waiting load() stays one. */
    fun holds(action: Action): Boolean {
        isPaused = false
        val wait = isInBackground
        if (!wait) held = null else if (held != Action.LOAD) held = action
        return wait
    }

    /** The host paused the view; whether that dropped a waiting load(). */
    fun pause(): Boolean {
        val droppedLoad = held == Action.LOAD
        isPaused = true
        held = null
        return droppedLoad
    }

    /** The slot asks for its first ad, or was filled. */
    fun slotRenewed() {
        isEmpty = false
        if (held == Action.REFILL) held = null
    }

    fun slotFailed() {
        isEmpty = true
        if (isInBackground) holdRefill()
    }

    /** A refresh that came due: now, or when the app returns. */
    fun refresh() {
        if (isInBackground) holdRefill() else slot.askAgain()
    }

    private fun holdRefill() {
        slot.stopAsking()
        if (!isPaused && held == null) held = Action.REFILL
    }

    override fun onAppBackgrounded() {
        if (!isInBackground) return
        if (slot.cancelFirstWait()) held = Action.LOAD else if (isEmpty) holdRefill()
    }

    override fun onAppForegrounded() {
        val action = held ?: return
        held = null
        when (action) {
            Action.LOAD -> slot.load()
            Action.RESUME -> slot.resume()
            Action.REFILL -> slot.refill()
        }
    }
}
