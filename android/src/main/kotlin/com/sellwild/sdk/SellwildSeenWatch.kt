package com.sellwild.sdk

import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import android.view.View

/**
 * Calls back once when [view] has been on screen for a second: half of it, or,
 * for a view bigger than the screen, half the screen covered by it. The web
 * widget's `widget_seen` rule.
 *
 * Checks twice a second while the view is attached and the app is in the
 * foreground. It sees scrolling and clipping parents, but not another view
 * drawn on top. Main thread only.
 */
internal class SellwildSeenWatch(private val view: View) {
    private val handler = Handler(Looper.getMainLooper())
    private val rect = Rect()
    private var onSeen: (() -> Unit)? = null
    private var passed = 0
    private val check = object : Runnable {
        override fun run() {
            val screen = view.resources.displayMetrics
            val shown = view.isShown && view.getGlobalVisibleRect(rect)
            val seen = shown && isSeen(
                rect.width(), rect.height(), view.width, view.height, screen.widthPixels, screen.heightPixels,
            )
            passed = if (seen) passed + 1 else 0
            if (passed < CHECKS_NEEDED) {
                handler.postDelayed(this, INTERVAL_MS)
                return
            }
            val callback = onSeen
            stop()
            callback?.invoke()
        }
    }

    /** Held here because [SellwildAppState] keeps only a weak reference. */
    private val appState = object : SellwildAppState.Listener {
        override fun onAppBackgrounded() = attachChanged(false)
        override fun onAppForegrounded() = attachChanged(view.isAttachedToWindow)
    }

    /** Start over. Waits until the view is attached, if the owner calls [attachChanged]. */
    fun start(onSeen: () -> Unit) {
        stop()
        this.onSeen = onSeen
        SellwildAppState.shared.add(appState)
        attachChanged(view.isAttachedToWindow)
    }

    fun stop() {
        handler.removeCallbacks(check)
        onSeen = null
        passed = 0
    }

    /** The view was attached or detached: no checks while it is detached. */
    fun attachChanged(attached: Boolean) {
        handler.removeCallbacks(check)
        passed = 0
        if (attached && onSeen != null && !SellwildAppState.shared.isBackground) handler.post(check)
    }

    companion object {
        const val INTERVAL_MS = 500L

        /** Checks in a row that must pass: at 0, 0.5 and 1 second. */
        const val CHECKS_NEEDED = 3

        @Suppress("LongParameterList") // three sizes, as width and height
        fun isSeen(
            visibleWidth: Int,
            visibleHeight: Int,
            viewWidth: Int,
            viewHeight: Int,
            screenWidth: Int,
            screenHeight: Int,
        ): Boolean {
            val shown = visibleWidth.toLong() * visibleHeight
            if (shown <= 0) return false
            return shown * 2 >= minOf(viewWidth.toLong() * viewHeight, screenWidth.toLong() * screenHeight)
        }
    }
}
