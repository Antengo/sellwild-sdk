package com.sellwild.sdk.failures

import com.sellwild.sdk.SellwildEventQueue
import com.sellwild.sdk.resetRemoteObjectReportsForTests
import org.json.JSONArray
import org.json.JSONObject
import org.junit.rules.ExternalResource
import java.math.BigDecimal
import java.math.BigInteger
import java.util.concurrent.CopyOnWriteArrayList

/** The uid most golden vectors use. */
internal const val VECTOR_UID = "8F2C1C1E-1B7B-4E0E-9A57-6C3E7C3F4E11"

/** Records what logFailure pushes. [onPush] runs first, so a test can make the sink misbehave. */
internal class FakeFailureSink(override val uid: String = VECTOR_UID) : FailureSink {
    val pushed = CopyOnWriteArrayList<FailureEvent>()
    val flushes = CopyOnWriteArrayList<Boolean>()
    var onPush: ((FailureEvent) -> Unit)? = null

    override fun push(event: FailureEvent, flushNow: Boolean) {
        onPush?.invoke(event)
        pushed += event
        flushes += flushNow
    }
}

/**
 * Resets logFailure, its debug logger, the process-wide events queue, the config configure()
 * keeps in memory and the once-per-text memory of remote config issues
 * (config.remote_values.parse, and what reportedOncePer reported) around each test, because
 * all of them are process singletons. [lines] collects everything [SellwildLog] prints.
 *
 * It also enforces "log once" (FAILURES.md 9) on every test that uses it. A sink only sees
 * what the gate lets through, and the gate folds a second identical call into the first
 * (60 s dedupe), so a site that logs twice looks the same as one that logs once. The gate
 * state does count it: after the test, no dedupe key may have been suppressed or emitted
 * twice. A test that repeats a failure on purpose calls [expectRepeats].
 */
class FailuresRule : ExternalResource() {
    val lines = CopyOnWriteArrayList<String>()

    @Volatile
    private var repeatsExpected = false

    /** This test logs the same failure more than once on purpose (it tests the gate). */
    fun expectRepeats() {
        repeatsExpected = true
    }

    override fun before() {
        repeatsExpected = false
        reset()
        SellwildLog.printer = { lines += it }
    }

    override fun after() {
        try {
            if (!repeatsExpected) assertNoRepeatedFailures()
        } finally {
            reset()
        }
    }

    private fun reset() {
        SellwildFailures.resetForTests()
        SellwildEventQueue.resetSharedForTests()
        com.sellwild.sdk.SellwildLinkId.resetForTests()
        resetRemoteObjectReportsForTests()
        // configure() reuses a config downloaded in the last 5 minutes: each test downloads its own.
        com.sellwild.sdk.SellwildSDK.clearRemoteConfigCache()
        com.sellwild.sdk.timing.SellwildTiming.resetForTests()
        // Timing samples 10% of sessions by the queue's uid, so a test that attaches the real
        // queue would send one at random. Tests that check timing set their own sink, or null.
        com.sellwild.sdk.timing.SellwildTiming.push = {}
        com.sellwild.sdk.guards.SellwildGuards.resetForTests()
        // The guards' exit-reason scan runs inline, so a test sees what it logs.
        com.sellwild.sdk.guards.SellwildGuards.runner = { it.run() }
    }
}

/**
 * Fails when a failure reached the gate more than once since the last reset: a dedupe key
 * that was suppressed, or emitted again after the window.
 */
internal fun assertNoRepeatedFailures() {
    val repeated = SellwildFailures.gateState.keys.filter { it.suppressed > 0 || it.emits > 1 }
    if (repeated.isNotEmpty()) {
        throw AssertionError(
            "a failure was logged more than once (FAILURES.md 9): " +
                repeated.joinToString("; ") { "${it.key} emits=${it.emits} suppressed=${it.suppressed}" },
        )
    }
}

/**
 * How many logFailure calls for [code] reached the gate since the last reset, counted before
 * the dedupe: emitted plus suppressed, over every dedupe key of that code.
 */
internal fun gateCalls(code: String): Int =
    SellwildFailures.gateState.keys.filter { it.key.startsWith("$code|") }.sumOf { it.emits + it.suppressed }

/** org.json values as plain Kotlin: maps, lists, strings, booleans, Long or Double; JSON null is null. */
internal fun plain(v: Any?): Any? = when (v) {
    null, JSONObject.NULL -> null
    is JSONObject -> v.keys().asSequence().associateWith { plain(v.get(it)) }
    is JSONArray -> (0 until v.length()).map { plain(v.get(it)) }
    is Int, is Long, is Short, is Byte, is BigInteger -> (v as Number).toLong()
    is BigDecimal -> if (v.stripTrailingZeros().scale() <= 0) v.toLong() else v.toDouble()
    is Number -> v.toDouble()
    else -> v
}

/** A JSON value as the pure core takes it: JSON null (and a missing key) is null. */
internal fun JSONObject.value(key: String): Any? = opt(key)?.takeIf { it != JSONObject.NULL }

internal fun FailureEvent.toPlain(): Map<String, Any?> = mapOf(
    "event" to event,
    "action" to action,
    "label" to label,
    "attributes" to attributes,
    "uid" to uid,
    "createdTime" to createdTime,
)

internal fun FailureEvent.toJson(): JSONObject = JSONObject()
    .put("event", event)
    .put("action", action)
    .put("label", label)
    .put("attributes", JSONObject(attributes))
    .put("uid", uid)
    .put("createdTime", createdTime)

internal fun FailureState.toPlain(): Map<String, Any?> = mapOf(
    "sessionCount" to sessionCount.toLong(),
    "keys" to keys.map {
        mapOf(
            "key" to it.key,
            "lastEmitAt" to it.lastEmitAt,
            "suppressed" to it.suppressed.toLong(),
            "emits" to it.emits.toLong(),
        )
    },
)

internal fun stateOf(json: JSONObject?): FailureState {
    if (json == null) return FailureState()
    val keys = json.optJSONArray("keys") ?: JSONArray()
    return FailureState(
        sessionCount = json.optInt("sessionCount"),
        keys = (0 until keys.length()).map { i ->
            val k = keys.getJSONObject(i)
            FailureKey(k.getString("key"), k.optLong("lastEmitAt"), k.optInt("suppressed"), k.optInt("emits"))
        },
    )
}

internal fun inputOf(json: JSONObject) = FailureInput(
    code = json.value("code"),
    component = json.value("component"),
    severity = json.value("severity"),
    errName = json.value("errName"),
    errMessage = json.value("errMessage"),
    message = json.value("message"),
    stack = json.value("stack"),
    httpStatus = json.value("httpStatus"),
    url = json.value("url"),
    zoneId = json.value("zoneId"),
    // Raw org.json values: a BigInteger beyond Long must reach the core as itself.
    context = json.value("context"),
)

internal fun contextOf(json: JSONObject) = FailureContext(
    partnerCode = json.value("partnerCode"),
    client = json.value("client"),
    clientVersion = json.value("clientVersion"),
    wrapper = json.value("wrapper"),
    release = json.value("release"),
    appId = json.value("appId"),
    appVersion = json.value("appVersion"),
    os = json.value("os"),
    device = json.value("device"),
    slug = json.value("slug"),
    eventsEnabled = json.value("eventsEnabled"),
    failuresEnabled = json.value("failuresEnabled"),
    failuresSampleRate = json.value("failuresSampleRate"),
)
