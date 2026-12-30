package com.sellwild.sdk

import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/** The "seen for a second" watch of a surface: no time counts, and no timer runs, away from the screen. */
@RunWith(RobolectricTestRunner::class)
class SellwildSeenWatchTest {
    private lateinit var view: View
    private lateinit var watch: SellwildSeenWatch
    private var seen = 0

    @Before
    fun setUp() {
        SellwildAppState.resetForTesting()
        val activity = newActivity()
        view = View(activity)
        attach(activity, view, 320, 250, FrameLayout.LayoutParams(320, 250))
        watch = SellwildSeenWatch(view)
    }

    @After
    fun tearDown() {
        watch.stop()
        SellwildAppState.resetForTesting()
    }

    private fun toBackground() {
        SellwildAppState.shared.onStopped(ACTIVITY)
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
        assertTrue(SellwildAppState.shared.isBackground)
    }

    @Test
    fun `a view on screen for a second is seen, once`() {
        watch.start { seen++ }
        idleFor(999)
        assertEquals(0, seen)
        idleFor(1)
        assertEquals(1, seen)
        idleFor(5_000)
        assertEquals(1, seen)
    }

    @Test
    fun `the background stops the checks, and the second starts over`() {
        SellwildAppState.shared.onStarted(ACTIVITY)
        watch.start { seen++ }
        // The app counts as away 100 ms and more after its last screen stops.
        SellwildAppState.shared.onStopped(ACTIVITY)
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
        val before = seen
        assertTrue("no timer is left", shadowOf(Looper.getMainLooper()).isIdle && nothingPosted())
        idleFor(10_000)
        assertEquals(before, seen)

        SellwildAppState.shared.onStarted(ACTIVITY)
        idleFor(999)
        assertEquals(before, seen)
        idleFor(1)
        assertEquals(before + 1, seen)
    }

    @Test
    fun `a watch started in the background waits for the app to be back`() {
        toBackground()
        watch.start { seen++ }
        idleFor(5_000)
        assertEquals(0, seen)
        SellwildAppState.shared.onStarted(ACTIVITY)
        idleFor(1_000)
        assertEquals(1, seen)
    }

    private fun nothingPosted() = shadowOf(Looper.getMainLooper()).nextScheduledTaskTime.isZero

    private companion object {
        const val ACTIVITY = 7
    }
}
