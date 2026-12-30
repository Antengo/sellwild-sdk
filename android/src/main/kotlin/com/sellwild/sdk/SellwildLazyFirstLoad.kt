package com.sellwild.sdk

import android.view.View
import android.view.ViewTreeObserver

/**
 * MOBILE_LAZY_FIRST_LOAD (default OFF): holds one ad view's first request until the slot is
 * within about one screen of the visible area, so a slot far down a long page does not ask
 * for an ad the reader may never reach. Off: load() asks at once, as before. Main thread only.
 *
 * @param mayLoad false while the host has the view paused.
 * @param load asks again, now that the slot is near.
 */
internal class SellwildLazyFirstLoad(
    private val view: View,
    private val mayLoad: () -> Boolean,
    private val load: () -> Unit,
) {
    /** A load() is waiting for the slot to come near the screen. */
    var isPending = false
        private set

    private var started = false
    private var watching = false
    private val onScroll = ViewTreeObserver.OnScrollChangedListener { check() }
    private val onLayout = ViewTreeObserver.OnGlobalLayoutListener { check() }

    /** True when load() must wait: the switch is [on] and the slot is far away. Later loads never wait. */
    fun defers(on: Boolean): Boolean {
        if (started) return false
        started = !on || isNearScreen()
        isPending = !started
        if (started) stopWatch() else startWatch()
        return isPending
    }

    /** Asks if a load is waiting and the slot has come near the screen. */
    fun check() {
        if (isPending && mayLoad() && isNearScreen()) load()
    }

    /** The view is back on screen: watch again and look now. */
    fun resume() {
        startWatch()
        check()
    }

    /** Watches scrolling and layout while attached. */
    fun startWatch() {
        if (watching || !view.isAttachedToWindow) return
        watching = true
        view.viewTreeObserver.addOnScrollChangedListener(onScroll)
        view.viewTreeObserver.addOnGlobalLayoutListener(onLayout)
    }

    fun stopWatch() {
        if (!watching) return
        watching = false
        view.viewTreeObserver.removeOnScrollChangedListener(onScroll)
        view.viewTreeObserver.removeOnGlobalLayoutListener(onLayout)
    }

    /** The view is destroyed: whatever waited never loads. */
    fun cancel() {
        stopWatch()
        isPending = false
    }

    /** Laid out and within one screen of the visible area. */
    private fun isNearScreen(): Boolean {
        if (!view.isAttachedToWindow || !view.isLaidOut) return false
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        return SellwildAdRules.isNearViewport(
            top = location[1],
            bottom = location[1] + view.height,
            screenHeight = view.resources.displayMetrics.heightPixels,
        )
    }
}
