package com.sellwild.sdk.failures

import android.content.Context
import com.sellwild.sdk.SellwildSDK
import com.sellwild.sdk.support.ContractSchemas
import io.mockk.every
import io.mockk.mockk
import org.json.JSONException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** The logFailure shell (FAILURES.md 3.4): context, hold-until-attached, echo, reentrancy, never throws. */
class SellwildFailuresTest {

    @get:Rule
    val failures = FailuresRule()

    private var now = 1_790_000_000_000L
    private val sink = FakeFailureSink()

    private fun attached(): FakeFailureSink {
        SellwildFailures.clock = { now }
        SellwildFailures.bind(sink)
        return sink
    }

    @Test
    fun `log sends one event with the android context and the sink uid`() {
        attached()
        SellwildFailures.setContext { it.copy(partnerCode = "acme") }

        SellwildFailures.log(
            code = SellwildFailureCode.LISTINGS_FETCH_HTTP,
            component = SellwildFailureComponent.LISTINGS,
            message = "HTTP 503",
            httpStatus = 503,
            url = "https://cache.sellwild.com/listings-img-data-sm?v=2",
            zoneId = "43",
        )

        val event = sink.pushed.single()
        assertEquals("clientFailure", event.event)
        assertEquals("listings.fetch.http", event.action)
        assertEquals("listings", event.label)
        assertEquals(VECTOR_UID, event.uid)
        assertEquals(now, event.createdTime)
        assertEquals(
            linkedMapOf(
                "code" to "acme",
                "client" to "android",
                "clientVersion" to SellwildSDK.SDK_VERSION,
                "severity" to "error",
                "fv" to "2",
                "msg" to "HTTP 503",
                "httpStatus" to "503",
                "host" to "cache.sellwild.com",
                "zoneId" to "43",
                "seq" to "1",
                "repeat" to "1",
            ),
            event.attributes,
        )
        assertEquals(listOf(true), sink.flushes)
        assertEquals(1, SellwildFailures.gateState.sessionCount)
        ContractSchemas.assertValid("client-failure-event", event.toJson())
    }

    @Test
    fun `the gate keeps its state between calls`() {
        failures.expectRepeats()
        attached()

        repeat(3) { SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "HTTP 403") }
        now += FailuresCore.DEDUPE_WINDOW_MS
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "HTTP 403")
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")

        assertEquals(listOf("1", "2", "3"), sink.pushed.map { it.attributes["seq"] })
        assertEquals(listOf("1", "3", "1"), sink.pushed.map { it.attributes["repeat"] })
        assertEquals(listOf(true, false, false), sink.flushes)
    }

    @Test
    fun `an error gives errName, message and its frames without a header`() {
        attached()
        val error = IOException("boom at https://cache.sellwild.com/x?q=1").apply {
            stackTrace = arrayOf(
                StackTraceElement("com.sellwild.sdk.SellwildAPIClient", "fetchListings", "SellwildAPI.kt", 122),
                StackTraceElement("com.sellwild.sdk.SellwildFeedView", "load", "SellwildFeedView.kt", -1),
                StackTraceElement("java.lang.Thread", "run", null, -1),
                StackTraceElement("a.B", "c", "B.kt", 1),
                StackTraceElement("a.B", "d", "B.kt", 2),
                StackTraceElement("a.B", "sixth", "B.kt", 6),
            )
        }

        SellwildFailures.log(
            code = "listings.fetch.network",
            component = "listings",
            error = error,
            message = "fetch failed"
        )

        val attributes = sink.pushed.single().attributes
        assertEquals("IOException", attributes["errName"])
        assertEquals("fetch failed: boom at cache.sellwild.com", attributes["msg"])
        assertEquals(
            listOf(
                "com.sellwild.sdk.SellwildAPIClient.fetchListings(SellwildAPI.kt:122)",
                "com.sellwild.sdk.SellwildFeedView.load(SellwildFeedView.kt)",
                "java.lang.Thread.run(Unknown Source)",
                "a.B.c(B.kt:1)",
                "a.B.d(B.kt:2)",
                "a.B.sixth(B.kt:6)",
            ).joinToString("\n"),
            attributes["stack"],
        )
    }

    @Test
    fun `the stack follows the cause chain, names each cause without its message, and stops at 30 lines`() {
        attached()
        val root = java.net.SocketTimeoutException("connect to 10.1.2.3 timed out").apply {
            stackTrace = arrayOf(StackTraceElement("java.net.Socket", "connect", "Socket.java", 633))
        }
        val error = IOException("fetch failed", root).apply {
            stackTrace = arrayOf(
                StackTraceElement("com.sellwild.sdk.SellwildAPIClient", "fetchListings", "SellwildAPI.kt", 122),
            )
        }
        assertEquals(
            "com.sellwild.sdk.SellwildAPIClient.fetchListings(SellwildAPI.kt:122)\n" +
                "Caused by: SocketTimeoutException\n" +
                "java.net.Socket.connect(Socket.java:633)",
            SellwildFailures.stackOf(error),
        )

        val deep = IOException("deep").apply {
            stackTrace = Array(40) { StackTraceElement("a.B", "f$it", "B.kt", it) }
        }
        assertEquals(30, SellwildFailures.stackOf(deep).lines().size)

        // A cause cycle ends the chain instead of looping.
        val a = IllegalStateException("a")
        val b = IllegalArgumentException("b", a)
        a.initCause(b)
        a.stackTrace = arrayOf(StackTraceElement("a.A", "x", "A.kt", 1))
        b.stackTrace = arrayOf(StackTraceElement("b.B", "y", "B.kt", 2))
        assertEquals("a.A.x(A.kt:1)\nCaused by: IllegalArgumentException\nb.B.y(B.kt:2)", SellwildFailures.stackOf(a))
    }

    @Test
    fun `log sends the call-site context as ctx keys and the app context set once`() {
        attached()
        SellwildFailures.setContext {
            it.copy(
                appId = "com.example",
                appVersion = "2.0",
                os = "Android 15",
                device = "Pixel 8",
                slug = "acme-main"
            )
        }

        SellwildFailures.log(
            code = "listings.fetch.http",
            component = "listings",
            message = "HTTP 503",
            context = mapOf("file" to "listings-acme.json", "attempt" to 2, "Bad" to "x"),
        )

        val attributes = sink.pushed.single().attributes
        assertEquals("listings-acme.json", attributes["ctx.file"])
        assertEquals("2", attributes["ctx.attempt"])
        assertNull(attributes["ctx.Bad"])
        val app = listOf("appId", "appVersion", "os", "device", "slug").map { attributes[it] }
        assertEquals(listOf("com.example", "2.0", "Android 15", "Pixel 8", "acme-main"), app)
    }

    // Input cap (FAILURES.md 3.3 item 4): message and errMessage are cut to 1000 UTF-16
    // units and the stack to 2000 before the pure core.

    @Test
    fun `the core sees at most 1000 units of message and of error message`() {
        attached()
        // 998 digits sanitize to "<n>", so whatever follows them would be sent.
        val long = "1".repeat(998) + "ABCDEFG"

        SellwildFailures.log(
            code = "listings.fetch.http",
            component = "listings",
            error = IllegalStateException(long),
            message = long
        )

        val attributes = sink.pushed.single().attributes
        assertEquals("<n>AB", attributes["msg"])
        assertEquals("IllegalStateException", attributes["errName"])
    }

    @Test
    fun `the cut is exact, and a surrogate pair it splits becomes U+FFFD`() {
        attached()

        SellwildFailures.log(code = "listings.fetch.http", component = "listings", message = "1".repeat(996) + "WXYZ")
        SellwildFailures.log(code = "listings.fetch.http", component = "listings", message = "1".repeat(997) + "WXYZ")
        SellwildFailures.log(
            code = "listings.fetch.http",
            component = "listings",
            message = "1".repeat(999) + "\uD83D\uDE00tail"
        )

        assertEquals(listOf("<n>WXYZ", "<n>WXY", "<n>\uFFFD"), sink.pushed.map { it.attributes["msg"] })
    }

    @Test
    fun `the stack handed to the core is cut to exactly 16000 units`() {
        // 30 lines of 2000+ units each: far over the cap.
        val long = IOException("x").apply {
            stackTrace = Array(40) { StackTraceElement("x/".repeat(995), "m$it", "F.kt", 1) }
        }

        val input = SellwildFailures.toInput("listings.fetch.network", "listings", null, long, null, null, null, null)

        assertEquals(16000, (input.stack as String).length)
        assertEquals(SellwildFailures.stackOf(long).substring(0, 16000), input.stack)
    }

    @Test
    fun `a report never quotes the text org json could not read`() {
        // The words of Android's own org.json; the one these tests run on quotes nothing.
        val words = mapOf(
            "Unterminated object at character 9 of {\"name\": Ada at character 3 of x" to
                "Unterminated object at character 9",
            "Value <html>Ada of type java.lang.String cannot be converted to JSONObject" to
                "Value cannot be converted to JSONObject",
            "Names must be strings, but Ada is of type java.lang.Integer at character 5 of {5" to
                "Names must be strings",
            "No value for listings" to "No value for listings",
        )
        for ((said, sent) in words) {
            assertEquals(sent, errMessageOf(JSONException(said)))
        }
        assertNull(errMessageOf(JSONException(null as String?)))
        val other = "x at character 1 of y"
        assertEquals("other errors keep theirs", other, errMessageOf(IOException(other)))
    }

    private fun errMessageOf(error: Exception): Any? =
        SellwildFailures.toInput("listings.fetch.parse", "listings", null, error, null, null, null, null).errMessage

    @Test
    fun `capInput keeps short text and cuts long text to the first units`() {
        assertNull(SellwildFailures.capInput(null, 3))
        assertEquals("abc", SellwildFailures.capInput("abc", 3))
        assertEquals("abc", SellwildFailures.capInput("abcdef", 3))
        assertEquals("a\uD83D", SellwildFailures.capInput("a\uD83D\uDE00", 2))
    }

    @Test
    fun `an anonymous error class sends no errName`() {
        attached()

        SellwildFailures.log(
            code = "config.fetch.network",
            component = "remoteConfig",
            error = object : RuntimeException("x") {}
        )

        assertFalse(sink.pushed.single().attributes.containsKey("errName"))
    }

    @Test
    fun `calls before a sink is attached are held, then decided with their own time and context`() {
        SellwildFailures.clock = { now }
        SellwildFailures.setContext { it.copy(partnerCode = "early") }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", httpStatus = 403)
        SellwildFailures.setContext { it.copy(partnerCode = "late", failuresEnabled = false) }
        now += 5_000

        assertEquals(1, SellwildFailures.pendingCount)
        assertTrue(sink.pushed.isEmpty())

        SellwildFailures.bind(sink)

        val event = sink.pushed.single()
        assertEquals("early", event.attributes["code"])
        assertEquals(now - 5_000, event.createdTime)
        assertEquals(VECTOR_UID, event.uid)
        assertEquals(listOf(true), sink.flushes)
        assertEquals(0, SellwildFailures.pendingCount)
    }

    @Test
    fun `held calls are dropped when the events switch set since is off`() {
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", httpStatus = 403)
        SellwildFailures.setContext { it.copy(eventsEnabled = " OFF ") }

        SellwildFailures.bind(sink)

        assertTrue(sink.pushed.isEmpty())
        assertEquals(0, SellwildFailures.pendingCount)
        assertEquals(FailureState(), SellwildFailures.gateState)
        SellwildFailures.setContext { it.copy(eventsEnabled = 1) }
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")
        assertEquals("dropped, not held for later", listOf("config.fetch.parse"), sink.pushed.map { it.action })
    }

    @Test
    fun `the hold keeps one session of calls and drops the rest`() {
        SellwildFailures.setContext { it.copy(debug = true) }

        repeat(FailuresCore.SESSION_EMITS + 1) { i ->
            SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "call $i")
        }

        assertEquals(FailuresCore.SESSION_EMITS, SellwildFailures.pendingCount)
        assertEquals(
            "[Sellwild] failure config.fetch.http remoteConfig error held call 0",
            failures.lines.first(),
        )
        assertEquals(
            "[Sellwild] failure config.fetch.http remoteConfig error held_full call 20",
            failures.lines.last(),
        )
        SellwildFailures.bind(sink)
        assertEquals((0 until FailuresCore.SESSION_EMITS).map { "call $it" }, sink.pushed.map { it.attributes["msg"] })
    }

    @Test
    fun `binding the same sink again replays nothing twice, and a null sink holds calls again`() {
        attached()
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        SellwildFailures.bind(sink)
        assertEquals(1, sink.pushed.size)

        SellwildFailures.bind(null)
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")

        assertEquals(1, sink.pushed.size)
        assertEquals(1, SellwildFailures.pendingCount)
    }

    @Test
    fun `the debug echo prints one line per call, only when debug is on`() {
        failures.expectRepeats()
        attached()
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "quiet")
        assertTrue(failures.lines.isEmpty())

        SellwildFailures.setContext { it.copy(debug = true) }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "quiet")
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig", message = "jane@example.com")

        assertEquals(
            listOf(
                "[Sellwild] failure config.fetch.http remoteConfig error deduped quiet",
                "[Sellwild] failure config.fetch.parse remoteConfig error sent <email>",
            ),
            failures.lines,
        )
    }

    @Test
    fun `the local failures switch wins over the remote value`() {
        attached()
        SellwildFailures.setContext { it.copy(failuresEnabled = "true", failuresEnabledOverride = false) }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        assertTrue(sink.pushed.isEmpty())

        SellwildFailures.setContext { it.copy(failuresEnabled = "off", failuresEnabledOverride = true) }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        assertEquals(1, sink.pushed.size)
    }

    @Test
    fun `remote flags reach the gate raw`() {
        attached()
        SellwildFailures.setContext { it.copy(eventsEnabled = 0) }
        SellwildFailures.log(
            code = "config.fetch.http",
            component = "remoteConfig",
            severity = SellwildFailureSeverity.FATAL
        )
        SellwildFailures.setContext { it.copy(eventsEnabled = null, failuresSampleRate = "0") }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        assertTrue(sink.pushed.isEmpty())

        SellwildFailures.log(
            code = "config.fetch.http",
            component = "remoteConfig",
            severity = SellwildFailureSeverity.FATAL
        )
        assertEquals(listOf("fatal"), sink.pushed.map { it.attributes["severity"] })
    }

    @Test
    fun `setWrapper tags every later event`() {
        attached()
        SellwildFailures.setWrapper("react-native")

        SellwildFailures.log(code = "bridge.props.invalid", component = "bridge")

        assertEquals("react-native", SellwildFailures.context.wrapper)
        assertEquals("react-native", sink.pushed.single().attributes["wrapper"])
    }

    @Test
    fun `a nested call from inside log returns at once`() {
        attached()
        sink.onPush = { SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig") }

        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        sink.onPush = null
        SellwildFailures.log(code = "config.fetch.timeout", component = "remoteConfig")

        assertEquals(listOf("config.fetch.http", "config.fetch.timeout"), sink.pushed.map { it.action })
        assertEquals(0, SellwildFailures.internalErrorCount)
    }

    @Test
    fun `failures inside log are counted and echoed, never thrown`() {
        attached()
        SellwildFailures.setContext { it.copy(debug = true) }
        sink.onPush = { throw IllegalStateException("sink down") }

        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        SellwildFailures.clock = { throw ArithmeticException("clock down") }
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")

        assertEquals(2, SellwildFailures.internalErrorCount)
        assertEquals(
            listOf(
                "[Sellwild] failure internal java.lang.IllegalStateException",
                "[Sellwild] failure internal java.lang.ArithmeticException",
            ),
            failures.lines,
        )
    }

    @Test
    fun `a printer that throws is counted for the echo and for the internal echo, and nothing escapes`() {
        attached()
        SellwildFailures.setContext { it.copy(debug = true) }
        SellwildLog.printer = { throw IllegalStateException("printer down") }

        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")

        assertEquals(2, SellwildFailures.internalErrorCount)
        // The event went out before the echo failed.
        assertEquals(listOf("config.fetch.http"), sink.pushed.map { it.action })
    }

    @Test
    fun `setContext and bind never throw, and one failed replay does not stop the rest`() {
        SellwildFailures.setContext { throw IllegalArgumentException("bad update") }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")
        sink.onPush = { if (it.action == "config.fetch.http") throw IllegalStateException("sink down") }

        SellwildFailures.bind(sink)

        assertEquals(2, SellwildFailures.internalErrorCount)
        assertEquals(listOf("config.fetch.parse"), sink.pushed.map { it.action })
        assertNull(SellwildFailures.context.partnerCode)
    }

    @Test
    fun `held calls the gate drops are not sent`() {
        failures.expectRepeats()
        repeat(2) { SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "same") }

        SellwildFailures.bind(sink)

        assertEquals(1, sink.pushed.size)
        assertEquals(1, SellwildFailures.gateState.keys.single().suppressed)
    }

    @Test
    fun `a sink whose uid fails is not bound, and the held calls wait for the next one`() {
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        val broken = object : FailureSink {
            override val uid: String get() = throw IllegalStateException("prefs unreadable")
            override fun push(event: FailureEvent, flushNow: Boolean) = Unit
        }

        SellwildFailures.bind(broken)

        assertEquals(1, SellwildFailures.internalErrorCount)
        assertEquals(1, SellwildFailures.pendingCount)
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")
        assertEquals("still unbound: the next call is held too", 2, SellwildFailures.pendingCount)

        SellwildFailures.bind(sink)

        assertEquals(listOf("config.fetch.http", "config.fetch.parse"), sink.pushed.map { it.action })
        assertEquals(0, SellwildFailures.pendingCount)
    }

    @Test
    fun `the sink uid is read once, when it is bound`() {
        var reads = 0
        val counting = object : FailureSink {
            override val uid: String get() = VECTOR_UID.also { reads++ }
            override fun push(event: FailureEvent, flushNow: Boolean) = sink.push(event, flushNow)
        }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")

        SellwildFailures.bind(counting)
        SellwildFailures.log(code = "config.fetch.parse", component = "remoteConfig")
        SellwildFailures.log(code = "config.fetch.timeout", component = "remoteConfig")

        assertEquals(1, reads)
        assertEquals(listOf(VECTOR_UID, VECTOR_UID, VECTOR_UID), sink.pushed.map { it.uid })
    }

    @Test
    fun `attach with a Context that fails is counted, not thrown`() {
        val context = mockk<Context>()
        every { context.applicationContext } throws IllegalStateException("no app context")

        SellwildFailures.attach(context)

        // Once each for the app context, the queue and the guards.
        assertEquals(3, SellwildFailures.internalErrorCount)
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        assertEquals("still held: nothing was attached", 1, SellwildFailures.pendingCount)
    }

    @Test
    fun `concurrent calls on other threads are all reported`() {
        attached()
        val pool = Executors.newFixedThreadPool(8)
        val start = CountDownLatch(1)
        try {
            repeat(FailuresCore.SESSION_EMITS) { i ->
                pool.execute {
                    start.await()
                    SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig", message = "thread $i")
                }
            }
            start.countDown()
        } finally {
            pool.shutdown()
            assertTrue(pool.awaitTermination(10, TimeUnit.SECONDS))
        }

        assertEquals(FailuresCore.SESSION_EMITS, sink.pushed.size)
        assertEquals(
            (1..FailuresCore.SESSION_EMITS).map { "$it" }.toSet(),
            sink.pushed.map { it.attributes["seq"] }.toSet()
        )
    }

    @Test
    fun `resetForTests clears state, context, hold and counters`() {
        SellwildFailures.setContext { it.copy(partnerCode = "p", debug = true) }
        SellwildFailures.log(code = "config.fetch.http", component = "remoteConfig")
        SellwildFailures.setContext { throw IllegalStateException() }
        SellwildFailures.clock = { 1L }

        SellwildFailures.resetForTests()

        assertEquals(SellwildFailureContext(), SellwildFailures.context)
        assertEquals(0, SellwildFailures.pendingCount)
        assertEquals(0, SellwildFailures.internalErrorCount)
        assertEquals(FailureState(), SellwildFailures.gateState)
        assertFalse(SellwildLog.enabled)
        assertTrue(SellwildFailures.clock() > 1L)
    }
}
