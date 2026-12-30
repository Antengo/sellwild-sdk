package com.sellwild.sdk

import com.sellwild.sdk.factories.AppConfigFactory
import com.sellwild.sdk.factories.jsonArrayOf
import com.sellwild.sdk.failures.FailuresRule
import com.sellwild.sdk.failures.FakeFailureSink
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.failures.SellwildLog
import com.sellwild.sdk.failures.gateCalls
import com.sellwild.sdk.support.FixtureLoader
import com.sellwild.sdk.support.HttpStub
import com.sellwild.sdk.support.NetworkBlockRule
import com.sellwild.sdk.support.StubResponse
import kotlinx.coroutines.runBlocking
import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import java.io.IOException
import java.net.SocketTimeoutException
import java.util.Optional
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * configure() sets the failure context (partner before the fetch, remote flags after) and
 * reports a failed config fetch once, as config.fetch.*, then falls back to defaults.
 * [HttpStub] answers the CDN in-process; nothing leaves the JVM.
 */
class SellwildSDKConfigureTest {

    @get:Rule
    val network = NetworkBlockRule()

    @get:Rule
    val failures = FailuresRule()

    private val sink = FakeFailureSink()
    private val configUrl = "https://widget.sellwild.com/app/acme/acme-main.json"

    @Before
    fun attachSink() {
        SellwildFailures.bind(sink)
    }

    private fun configure(
        response: StubResponse?,
        reuse: Boolean = false,
        overrides: ((SellwildConfig) -> SellwildConfig)? = null,
    ): SellwildConfig = HttpStub.install { url -> response.takeIf { url.toString() == configUrl } }.use {
        if (!reuse) SellwildSDK.clearRemoteConfigCache()
        runBlocking { SellwildSDK.configure("acme", "acme-main", overrides = overrides) }
    }

    @Test
    fun `a good config sets the partner and the raw remote flags, and logs nothing`() {
        val body = FixtureLoader.text("fixtures/app-config/valid/failures-text-values.json")

        val config = configure(StubResponse(200, body))

        assertEquals("fixture", config.partnerCode)
        assertEquals(body, config.remoteJson)
        assertTrue(sink.pushed.isEmpty())
        val context = SellwildFailures.context
        assertEquals("fixture", context.partnerCode)
        assertEquals("yes", context.eventsEnabled)
        assertEquals(1, context.failuresEnabled)
        assertEquals("0.5", context.failuresSampleRate)
        assertEquals(false, context.debug)
    }

    @Test
    fun `the config fetch is timed under the config's own TIMING values, and a slow one is reported`() {
        val pushed = mutableListOf<com.sellwild.sdk.timing.TimingEvent>()
        com.sellwild.sdk.timing.SellwildTiming.push = { pushed += it }
        var t = 0L
        com.sellwild.sdk.timing.SellwildTiming.monotonic = { t.also { t += 3_500 } }
        val body = AppConfigFactory.checked(mapOf("TIMING_SAMPLE_RATE" to 1)).toString()

        configure(StubResponse(200, body))

        assertEquals(listOf("config.fetch" to "3500"), pushed.map { it.action to it.attributes["ms"] })
        assertEquals(listOf(SellwildFailureCode.CONFIG_FETCH_SLOW), sink.pushed.map { it.action })
        assertEquals("acme-main", sink.pushed.single().attributes["slug"])
    }

    @Test
    fun `a failed config fetch is not timed`() {
        val pushed = mutableListOf<com.sellwild.sdk.timing.TimingEvent>()
        com.sellwild.sdk.timing.SellwildTiming.push = { pushed += it }

        configure(StubResponse(503, ""))

        assertEquals(emptyList<Any>(), pushed)
        assertEquals(listOf(SellwildFailureCode.CONFIG_FETCH_HTTP), sink.pushed.map { it.action })
        assertEquals("503", sink.pushed.single().attributes["ctx.status"])
    }

    @Test
    fun `absent or JSON null flags leave the context unset`() {
        val body = AppConfigFactory.offSchema(mapOf("FAILURES_ENABLED" to JSONObject.NULL)).toString()

        configure(StubResponse(200, body)) { it.copy(debug = true) }

        val context = SellwildFailures.context
        assertNull(context.eventsEnabled)
        assertNull(context.failuresEnabled)
        assertNull(context.failuresSampleRate)
        assertTrue("overrides run before the context is set", context.debug)
        assertTrue(SellwildLog.enabled)
    }

    @Test
    fun `a missing config (S3 403) is logged as config fetch http with the partner`() {
        val xml = FixtureLoader.text("samples/app-config/acme_acme-main.403.xml")

        val config = configure(StubResponse(403, xml))

        assertEquals(SellwildConfig(partnerCode = "acme"), config)
        val event = sink.pushed.single()
        assertEquals(SellwildFailureCode.CONFIG_FETCH_HTTP, event.action)
        assertEquals("remoteConfig", event.label)
        assertEquals("acme", event.attributes["code"])
        assertEquals("403", event.attributes["httpStatus"])
        assertEquals("HTTP 403", event.attributes["msg"])
        assertEquals("widget.sellwild.com", event.attributes["host"])
        assertEquals("error", event.attributes["severity"])
        assertNull(SellwildFailures.context.eventsEnabled)
    }

    @Test
    fun `values apply had to drop or coerce are logged once, naming the keys`() {
        val body = AppConfigFactory.offSchema(mapOf("MOBILE_BANNER_ZID" to jsonArrayOf(), "AD_REFRESH_MAX" to "five")).toString()

        val config = configure(StubResponse(200, body))

        assertNull(config.mobileBannerZid)
        assertEquals(0, config.adRefreshMax)
        val event = sink.pushed.single()
        assertEquals(SellwildFailureCode.CONFIG_FIELD_INVALID, event.action)
        assertEquals("remoteConfig", event.label)
        assertEquals("warn", event.attributes["severity"])
        assertEquals("ignored or coerced: MOBILE_BANNER_ZID, AD_REFRESH_MAX", event.attributes["msg"])
        assertEquals("the partner configure() was called with", "acme", event.attributes["code"])
        assertEquals("logFailure calls, counted before the gate", 1, gateCalls(SellwildFailureCode.CONFIG_FIELD_INVALID))
        assertEquals("the fetched config's partner, for every later failure", "minimal", SellwildFailures.context.partnerCode)
    }

    @Test
    fun `a config that turns failures or events off, or samples at 0, sends no report about its own fields`() {
        val killSwitches = listOf(
            mapOf("FAILURES_ENABLED" to false),
            mapOf("EVENTS_ENABLED" to false),
            mapOf("FAILURES_SAMPLE_RATE" to 0),
        )

        killSwitches.forEach { flags ->
            configure(StubResponse(200, AppConfigFactory.offSchema(flags + ("MOBILE_BANNER_ZID" to jsonArrayOf())).toString()))
        }

        // Core's configure() does the same (core/src/config.ts applyRuntimeFlags): the flags
        // first, then the config's issues (FAILURES.md 10.1: off drops every clientFailure).
        assertEquals(emptyList<String>(), sink.pushed.map { it.action })
    }

    @Test
    fun `a config reused from memory is not downloaded, timed or reported again`() {
        val pushed = mutableListOf<com.sellwild.sdk.timing.TimingEvent>()
        com.sellwild.sdk.timing.SellwildTiming.push = { pushed += it }
        val body = AppConfigFactory.offSchema(mapOf("TIMING_SAMPLE_RATE" to 1, "AD_REFRESH_MAX" to "five")).toString()

        val first = configure(StubResponse(200, body))
        // Nothing answers now, so a download would be a blocked network attempt.
        val again = configure(null, reuse = true)

        assertEquals(first, again)
        assertEquals(1, pushed.count { it.action == "config.fetch" })
        assertEquals(1, gateCalls(SellwildFailureCode.CONFIG_FIELD_INVALID))

        val fresh = configure(StubResponse(200, AppConfigFactory.checked(mapOf("TIMING_SAMPLE_RATE" to 1)).toString()))
        assertEquals("cleared: downloaded again", 0, fresh.adRefreshMax)
    }

    /** What the bridge's callback got, on whatever thread it came. */
    private fun bridgeJson(response: StubResponse): String? {
        val answers = LinkedBlockingQueue<Optional<String>>()
        val bridgeUrl = SellwildSDK.configUrl("acme", "acme-acme")
        HttpStub.install { url -> response.takeIf { url.toString() == bridgeUrl } }.use {
            SellwildSDK.remoteConfigJson("acme", "acme-acme", 5_000, useCachedConfigFirst = false) { json ->
                answers += Optional.ofNullable(json)
            }
            val answer = answers.poll(10, TimeUnit.SECONDS)
            return checkNotNull(answer) { "remoteConfigJson never answered" }.orElse(null)
        }
    }

    @Test
    fun `the React Native bridge gets the raw JSON, and its core reports the fields`() {
        val body = AppConfigFactory.offSchema(mapOf("AD_REFRESH_MAX" to "five")).toString()

        assertEquals(body, bridgeJson(StubResponse(200, body)))

        assertEquals(emptyList<String>(), sink.pushed.map { it.action })
        assertEquals("acme-acme", SellwildFailures.context.slug)
    }

    @Test
    fun `the React Native bridge's config download is timed under the config's own flags`() {
        val pushed = mutableListOf<com.sellwild.sdk.timing.TimingEvent>()
        com.sellwild.sdk.timing.SellwildTiming.push = { pushed += it }
        var t = 0L
        com.sellwild.sdk.timing.SellwildTiming.monotonic = { t.also { t += 3_500 } }
        val flags = mapOf("TIMING_SAMPLE_RATE" to 1, "FAILURES_SAMPLE_RATE" to 1)

        bridgeJson(StubResponse(200, AppConfigFactory.checked(flags).toString()))

        assertEquals(listOf("config.fetch" to "3500"), pushed.map { it.action to it.attributes["ms"] })
        assertEquals(listOf(SellwildFailureCode.CONFIG_FETCH_SLOW), sink.pushed.map { it.action })
        assertEquals(1, SellwildFailures.context.failuresSampleRate)
    }

    @Test
    fun `the React Native bridge gets null when there is no config, reported once under its partner`() {
        assertNull(bridgeJson(StubResponse(404)))

        val event = sink.pushed.single()
        assertEquals(SellwildFailureCode.CONFIG_FETCH_HTTP, event.action)
        assertEquals("acme", event.attributes["code"])
    }

    @Test
    fun `a status below 200 is not a config either`() {
        val config = configure(StubResponse(199, AppConfigFactory.checked().toString()))

        assertNull(config.remoteJson)
        assertEquals("199", sink.pushed.single().attributes["httpStatus"])
    }

    @Test
    fun `a body that is not JSON is logged as config fetch parse`() {
        val config = configure(StubResponse(200, FixtureLoader.text("samples/app-config/acme_acme-main.403.xml")))

        assertNull(config.remoteJson)
        val event = sink.pushed.single()
        assertEquals(SellwildFailureCode.CONFIG_FETCH_PARSE, event.action)
        assertEquals("JSONException", event.attributes["errName"])
    }

    @Test
    fun `a network failure is logged as config fetch network`() {
        network.expectAttempts()

        val config = configure(null)

        assertEquals(listOf(configUrl), network.attempts)
        assertNull(config.remoteJson)
        val event = sink.pushed.single()
        assertEquals(SellwildFailureCode.CONFIG_FETCH_NETWORK, event.action)
        assertEquals("NetworkBlockedException", event.attributes["errName"])
        assertEquals("widget.sellwild.com", event.attributes["host"])
    }

    @Test
    fun `a failure before any queue exists is held with the configure partner`() {
        SellwildFailures.bind(null)

        configure(StubResponse(404))
        SellwildFailures.setContext { it.copy(partnerCode = "someone-else") }
        assertTrue(sink.pushed.isEmpty())
        SellwildFailures.bind(sink)

        val event = sink.pushed.single()
        assertEquals("acme", event.attributes["code"])
        assertEquals("404", event.attributes["httpStatus"])
    }

    @Test
    fun `a second configure clears the last remote flags before its fetch`() {
        val killed = AppConfigFactory.withFailureFlags(false, 0, eventsEnabled = false).toString()
        configure(StubResponse(200, killed))
        assertEquals(false, SellwildFailures.context.failuresEnabled)

        configure(StubResponse(403))

        val event = sink.pushed.single()
        assertEquals(SellwildFailureCode.CONFIG_FETCH_HTTP, event.action)
        assertEquals("acme", event.attributes["code"])
    }

    // ── The last run's switches ──────────────────────────────────────────────

    /** Runs [work] with an app whose files dir holds [saved] as the last good config of [slug]. */
    private fun withSaved(saved: JSONObject, slug: String = "acme-main", work: () -> Unit) =
        withSaved(saved.toString(), slug, work)

    private fun withSaved(saved: String, slug: String = "acme-main", work: () -> Unit) {
        val files = java.nio.file.Files.createTempDirectory("sellwild-saved").toFile()
        val app = io.mockk.mockk<android.content.Context> { io.mockk.every { filesDir } returns files }
        SellwildConfigCache.write(SellwildConfigCache.directory(files), "acme", slug, saved)
        SellwildSDK.appContext = app
        io.mockk.mockkObject(SellwildPrebidMobile)
        io.mockk.mockkConstructor(android.os.Handler::class)
        io.mockk.every { anyConstructed<android.os.Handler>().post(any()) } returns true
        try {
            work()
        } finally {
            io.mockk.unmockkConstructor(android.os.Handler::class)
            io.mockk.unmockkObject(SellwildPrebidMobile)
            SellwildSDK.appContext = null
            files.deleteRecursively()
        }
    }

    @Test
    fun `a kill switch saved by the last run holds before this run's config is in`() {
        val killSwitches = listOf(
            AppConfigFactory.withFailureFlags(false, null),
            AppConfigFactory.withFailureFlags(null, 0),
            AppConfigFactory.withFailureFlags(null, null, eventsEnabled = false),
        )

        for (saved in killSwitches) {
            withSaved(saved) { configure(StubResponse(500, "")) }
        }

        assertEquals(emptyList<String>(), sink.pushed.map { it.action })
    }

    @Test
    fun `the React Native bridge's failed download is under the saved switches too`() {
        withSaved(AppConfigFactory.withFailureFlags(false, null), slug = "acme-acme") {
            assertEquals("the saved config stands in", true, bridgeJson(StubResponse(500)) != null)
        }

        assertEquals(emptyList<String>(), sink.pushed.map { it.action })
    }

    @Test
    fun `saved switches are this partner and slug's own`() {
        val off = AppConfigFactory.withFailureFlags(false, null)
        withSaved(off, slug = "acme-other") { configure(StubResponse(500, "")) }
        assertEquals(listOf(SellwildFailureCode.CONFIG_FETCH_HTTP), sink.pushed.map { it.action })
        assertNull(SellwildFailures.context.failuresEnabled)
    }

    @Test
    fun `a saved file that is not JSON has no switches, and the download's failure is reported`() {
        withSaved("""{"FAILURES_ENABLED":false""") { configure(StubResponse(500, "")) }
        assertTrue(sink.pushed.toString(), SellwildFailureCode.CONFIG_FETCH_HTTP in sink.pushed.map { it.action })
        assertNull(SellwildFailures.context.failuresEnabled)
    }

    @Test
    fun `an app that turned failure reports off stays off when the remote config turns them on`() {
        SellwildFailures.setContext { it.copy(failuresEnabledOverride = false) }

        configure(StubResponse(200, AppConfigFactory.withFailureFlags(true, 1).toString()))
        SellwildFailures.log(SellwildFailureCode.FEED_IMAGE_INVALID, "feed")
        configure(StubResponse(500, ""))

        assertEquals(emptyList<String>(), sink.pushed.map { it.action })
        assertEquals(false, SellwildFailures.context.failuresEnabledOverride)
    }

    @Test
    fun `thrown errors map to the registry reasons`() {
        assertEquals(SellwildFailureCode.CONFIG_FETCH_TIMEOUT, SellwildSDK.configFailureCode(SocketTimeoutException("read")))
        assertEquals(SellwildFailureCode.CONFIG_FETCH_PARSE, SellwildSDK.configFailureCode(JSONException("x")))
        assertEquals(SellwildFailureCode.CONFIG_FETCH_NETWORK, SellwildSDK.configFailureCode(IOException("reset")))
        assertEquals(SellwildFailureCode.CONFIG_FETCH_NETWORK, SellwildSDK.configFailureCode(SecurityException("INTERNET")))
        assertEquals(
            "past the network, what throws is applying the config",
            SellwildFailureCode.CONFIG_APPLY_EXCEPTION,
            SellwildSDK.configFailureCode(ClassCastException("x")),
        )
    }

    @Test
    fun `the config URL is built from partner and slug`() {
        assertEquals(configUrl, SellwildSDK.configUrl("acme", "acme-main"))
    }
}
