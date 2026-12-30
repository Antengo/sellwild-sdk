package com.sellwild.sdk

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.sellwild.sdk.SellwildLinkId.AdTracking
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.support.NetworkBlockRule
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** The install ID stays off sellwild.com links for a person who refused tracking (spec section 5, rule 6). */
@RunWith(RobolectricTestRunner::class)
class SellwildLinkIdTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val consent = context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE)

    @After
    fun forget() {
        consent.edit().clear().commit()
    }

    private fun phoneSays(setting: AdTracking) {
        SellwildLinkId.adTrackingSource = { setting }
        SellwildLinkId.ask(context)
    }

    @Test
    fun `each case of the shared table`() {
        val spec = File(System.getProperty("sellwild.feedVectors") ?: "../spec/feed-vectors.json").parentFile
        val cases = JSONObject(File(spec, "link-id.json").readText()).getJSONArray("cases")
        for (case in (0 until cases.length()).map(cases::getJSONObject)) {
            consent.edit().clear().apply {
                if (!case.isNull("gdprApplies")) putInt("IABTCF_gdprApplies", case.getInt("gdprApplies"))
                if (!case.isNull("purposeConsents")) {
                    putString("IABTCF_PurposeConsents", case.getString("purposeConsents"))
                }
            }.commit()
            phoneSays(AdTracking.valueOf(case.getString("adTracking").uppercase()))
            assertEquals("$case", if (case.getBoolean("linked")) "u-1" else null, SellwildLinkId.of("u-1"))
        }
    }

    @Test
    fun `a link asked for before the phone answered, or with no id, has none`() {
        assertNull(SellwildLinkId.of("u-1"))
        assertFalse("no app yet to ask with", SellwildLinkId.ask(null))
        phoneSays(AdTracking.OK)
        assertNull(SellwildLinkId.of(null))
    }

    @Test
    fun `a no in the consent form counts for the next link`() {
        phoneSays(AdTracking.OK)
        assertEquals("u-1", SellwildLinkId.of("u-1"))
        consent.edit().putString("IABTCF_PurposeConsents", "0").commit()
        assertNull(SellwildLinkId.of("u-1"))
    }

    @Test
    fun `the phone is asked when the SDK starts, and again when the reader comes back to the app`() {
        var setting = AdTracking.OK
        SellwildLinkId.adTrackingSource = { setting }
        val queue = SellwildEventQueue.shared(context)
        fun becomes(id: String?) {
            val end = System.currentTimeMillis() + 10_000
            while (SellwildLinkId.of("u-1") != id && System.currentTimeMillis() < end) Thread.sleep(5)
            assertEquals(id, SellwildLinkId.of("u-1"))
        }
        becomes("u-1")
        setting = AdTracking.REFUSED
        queue.appStateListener.onAppForegrounded()
        becomes(null)
        assertTrue(failures.lines.none { it.contains("u-1") })
    }

    @Test
    fun `the React Native bridge is told whether links may carry the install ID`() {
        for (setting in listOf(AdTracking.OK, AdTracking.REFUSED)) {
            SellwildLinkId.adTrackingSource = { setting }
            val answers = LinkedBlockingQueue<Boolean>()
            SellwildSDK.mayLinkInstallId(context) { answers += it }
            assertEquals(setting == AdTracking.OK, answers.poll(10, TimeUnit.SECONDS))
        }
    }
}
