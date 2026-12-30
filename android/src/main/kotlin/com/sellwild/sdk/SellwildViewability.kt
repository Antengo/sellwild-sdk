package com.sellwild.sdk

/**
 * The viewable rule for feed cards (spec/FEED-PARITY.md section 6): at least
 * half of a card on screen for one continuous second while the app is in
 * the foreground. Each card counts once per feed load. Pure: the view feeds
 * it each card's visible share on a timer and on scroll.
 */
internal class SellwildViewability(
    private val ratio: Double = VIEWABLE_RATIO,
    private val ms: Long = VIEWABLE_MS,
) {
    /** When each card that is in view now came into view. */
    private val since = HashMap<String, Long>()
    private val fired = HashSet<String>()

    /**
     * The cards that became viewable at [nowMs]. [visible] maps each card on
     * screen to the share of it that is visible (0..1); a card missing from
     * it is off screen. [foreground] false is a [pause].
     */
    fun update(nowMs: Long, visible: Map<String, Double>, foreground: Boolean): List<String> {
        if (!foreground) {
            pause()
            return emptyList()
        }
        since.keys.retainAll { (visible[it] ?: 0.0) >= ratio }
        val out = ArrayList<String>()
        for ((key, share) in visible) {
            if (share < ratio || key in fired) continue
            val start = since.getOrPut(key) { nowMs }
            if (nowMs - start >= ms) {
                fired.add(key)
                since.remove(key)
                out.add(key)
            }
        }
        return out
    }

    /** Nobody looks for now (the app is in the background): no card's second goes on. */
    fun pause() = since.clear()

    /** Whether any card is waiting out its second (the view keeps ticking while one is). */
    fun pending(): Boolean = since.isNotEmpty()

    /** A new feed load: every card may count again. */
    fun reset() {
        since.clear()
        fired.clear()
    }

    companion object {
        const val VIEWABLE_RATIO = 0.5
        const val VIEWABLE_MS = 1000L

        /** The visible share of a [width] x [height] card of which [visibleWidth] x [visibleHeight] is on screen. */
        fun share(width: Int, height: Int, visibleWidth: Int, visibleHeight: Int): Double {
            if (width <= 0 || height <= 0) return 0.0
            val area = width.toDouble() * height
            return (visibleWidth.coerceIn(0, width).toDouble() * visibleHeight.coerceIn(0, height)) / area
        }
    }
}
