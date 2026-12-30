package com.sellwild.sdk

import com.sellwild.sdk.failures.FailuresRule
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * What [SellwildBackgroundHold] tells its view and when, on a recording slot. The view's own
 * side is SellwildAdViewBackgroundTest's.
 */
@RunWith(RobolectricTestRunner::class)
class SellwildBackgroundHoldTest {

    @get:Rule
    val failures = FailuresRule()

    private val calls = mutableListOf<String>()

    private inner class RecordingSlot : SellwildBackgroundHold.Slot {
        override fun load() {
            calls += "load"
        }

        override fun resume() {
            calls += "resume"
        }

        override fun askAgain(reason: SellwildAdRequestReason) {
            calls += "ask:${reason.key}"
        }

        override fun stopAsking() {
            calls += "stop"
        }

        override fun refill() {
            calls += "refill"
        }

        override fun appReturned(asksByItself: Boolean) {
            calls += "returned:$asksByItself"
        }

        override fun cancelFirstWait(): Boolean = false
    }

    private val hold = SellwildBackgroundHold({ true }, RecordingSlot())

    @Before
    fun watch() {
        SellwildAppState.resetForTesting()
        SellwildAppState.shared.add(hold)
    }

    @After
    fun forget() = SellwildAppState.resetForTesting()

    private fun leaveAndReturn(whileAway: () -> Unit = {}) {
        SellwildAppState.shared.onStopped(1)
        idleFor(SellwildAppState.BACKGROUND_DELAY_MS)
        whileAway()
        SellwildAppState.shared.onStarted(1)
    }

    @Test
    fun `the view hears the return before a held request is made, and that it need not ask itself`() {
        leaveAndReturn { hold.refresh(SellwildAdRequestReason.NEW_ROW) }

        assertEquals(listOf("stop", "returned:false", "refill"), calls)
    }

    @Test
    fun `with nothing held a running slot asks for itself, and a paused one does not`() {
        leaveAndReturn()
        hold.pause()
        leaveAndReturn()

        assertEquals(listOf("returned:true", "returned:false"), calls)
    }

    @Test
    fun `in front a refresh asks at once, with its reason`() {
        hold.refresh(SellwildAdRequestReason.REFRESH)

        assertEquals(listOf("ask:refresh"), calls)
    }
}
