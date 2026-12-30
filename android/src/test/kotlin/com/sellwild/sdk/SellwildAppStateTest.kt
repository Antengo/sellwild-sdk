package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Unit tests for [SellwildAppState]: when the app counts as in the background. */
class SellwildAppStateTest {
    private var pending: Runnable? = null
    private val events = mutableListOf<String>()
    private val state = SellwildAppState(
        { r, ms ->
            assertEquals(SellwildAppState.BACKGROUND_DELAY_MS, ms)
            pending = r
        },
        { r -> if (pending === r) pending = null },
    )
    private val listener = object : SellwildAppState.Listener {
        override fun onAppBackgrounded() { events += "background" }
        override fun onAppForegrounded() { events += "foreground" }
    }.also { state.add(it) }

    private fun delayPasses() {
        pending?.also { pending = null }?.run()
    }

    @Test
    fun `starts in the foreground, even before any activity is seen`() {
        assertFalse(state.isBackground)
    }

    @Test
    fun `leaving the app and coming back`() {
        state.onStarted(1)
        state.onStopped(1)
        assertFalse("not before the delay", state.isBackground)
        delayPasses()
        assertTrue(state.isBackground)
        state.onStarted(1)
        assertFalse(state.isBackground)
        assertEquals(listOf("background", "foreground"), events)
    }

    @Test
    fun `rotation is not the background`() {
        state.onStarted(1)
        state.onStopped(1)
        state.onStarted(2) // recreated within the delay
        delayPasses()
        assertFalse(state.isBackground)
        assertTrue(events.isEmpty())
    }

    @Test
    fun `moving between activities is not the background`() {
        state.onStarted(1)
        state.onStarted(2)
        state.onStopped(1)
        delayPasses()
        assertFalse(state.isBackground)
        state.onStopped(2)
        delayPasses()
        assertTrue(state.isBackground)
    }

    @Test
    fun `an activity started before we were watching still counts when it stops`() {
        state.onStopped(1)
        delayPasses()
        assertTrue(state.isBackground)
    }

    @Test
    fun `a removed listener hears nothing`() {
        state.remove(listener)
        state.onStarted(1)
        state.onStopped(1)
        delayPasses()
        assertTrue(events.isEmpty())
    }

    @Test
    fun `an activity that stops while the app is away does not send it away again`() {
        state.onStopped(1)
        delayPasses()
        state.onStopped(2)
        delayPasses()
        assertEquals(listOf("background"), events)
    }
}
