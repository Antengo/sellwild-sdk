package com.sellwild.sdk

import android.view.View
import android.view.ViewTreeObserver
import com.sellwild.sdk.core.AdDecisions

/**
 * Lays [view] out itself while its host leaves it 0-sized inside a parent with real bounds
 * (React Native, or a custom wrapper that doesn't measure our children): it is then measured
 * and laid out to fill the parent. Converges: once sized, the guard is false, so it won't
 * re-fire. Default OFF; see `layoutSelfHeal` on the views that use it.
 */
internal class SellwildLayoutSelfHeal(private val view: View) {
    private var listener: ViewTreeObserver.OnGlobalLayoutListener? = null

    /** The view was attached. Watches its layout passes when [on]. */
    fun start(on: Boolean) {
        if (!on) return
        stop() // never two listeners
        val l = ViewTreeObserver.OnGlobalLayoutListener { healIfCollapsed() }
        listener = l
        view.viewTreeObserver.addOnGlobalLayoutListener(l)
    }

    fun stop() {
        listener?.let { view.viewTreeObserver.removeOnGlobalLayoutListener(it) }
        listener = null
    }

    private fun healIfCollapsed() {
        val p = view.parent as? View ?: return
        val (w, h) = AdDecisions.healedSize(view.width, view.height, p.width, p.height) ?: return
        view.measure(
            View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY),
        )
        view.layout(0, 0, w, h)
    }
}
