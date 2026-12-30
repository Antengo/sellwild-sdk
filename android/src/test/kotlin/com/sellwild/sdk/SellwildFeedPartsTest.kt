package com.sellwild.sdk

import android.content.SharedPreferences
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.support.HttpStub
import com.sellwild.sdk.support.NetworkBlockRule
import com.sellwild.sdk.support.StubResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.lang.reflect.Proxy

/**
 * SharedPreferences over a map, as a dynamic proxy (the interface is all a JVM test has),
 * that can be made to throw on a read or on edit.
 */
internal class FakePrefs(
    val map: MutableMap<String, String?> = HashMap(),
    var failReads: Boolean = false,
    var failWrites: Boolean = false,
) {
    val prefs: SharedPreferences = proxy(SharedPreferences::class.java) { name, args ->
        when (name) {
            "getString" -> {
                check(!failReads) { "read" }
                map[args[0] as String] ?: args[1]
            }
            "edit" -> {
                check(!failWrites) { "write" }
                editor
            }
            else -> error("not faked: $name")
        }
    }

    private val editor: SharedPreferences.Editor = proxy(SharedPreferences.Editor::class.java) { name, args ->
        when (name) {
            "putString" -> {
                map[args[0] as String] = args[1] as String?
                editorSelf()
            }
            "apply" -> Unit
            else -> error("not faked: $name")
        }
    }

    private fun editorSelf(): SharedPreferences.Editor = editor

    private companion object {
        @Suppress("UNCHECKED_CAST")
        fun <T> proxy(type: Class<T>, answer: (String, List<Any?>) -> Any?): T =
            Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { _, method, args ->
                answer(method.name, args?.toList().orEmpty())
            } as T
    }
}

/** The feed's small parts past what the feed and loader tests reach. */
@Suppress("InjectDispatcher") // the fetches run in place, or on IO for the deadline test
class SellwildFeedPartsTest {

    @get:Rule
    val network = NetworkBlockRule()

    private val uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"

    // ── Exposure, session, slices ────────────────────────────────────────────

    @Test
    fun `a listing of a file never drawn counts nothing, and a URL with no code sends no pf_fc`() {
        val e = SellwildFeedExposure(SellwildFeedTag.base(""), "https://x.example/")
        e.noteLocalSeen(SellwildLocalKind.CARS, "never-drawn", "1")
        e.noteFeedSeen()
        val a = e.attributes()
        assertFalse(a.containsKey("pf_fc"))
        assertFalse(a.containsKey("pf_cs"))
        assertEquals("base", a["pf_fx"])
    }

    @Test
    fun `a session with no sink sends nothing, and a card's look reads its place`() {
        ListSink()
        val car = SellwildListing(id = "c", status = "1", title = "Car", locationText = "  ")
        val nowhere = SellwildListing(id = "n", status = "1", title = "Car")
        val tags = SellwildLocalTags().apply { tag(listOf(car, nowhere), SellwildLocalKind.CARS, "examplecars-tx") }
        val load = SellwildFeedLoad(
            listOf(car, nowhere),
            "https://x.example/",
            SellwildFeedTag.base(""),
            tags,
        )
        val config = SellwildConfig(partnerCode = "examplepub", remoteJson = ExampleLinkRules.remote())
        val session = SellwildFeedSession(load, config, SellwildSliceSteps(null), null, uid)
        session.cardDrawn(car)
        session.tap(car)
        session.finish()
        // A listing with no id sends no click.
        val sent = mutableListOf<String>()
        val withSink = SellwildFeedSession(load, config, SellwildSliceSteps(null), { e, _, _, _ -> sent += e }, uid)
        withSink.tap(SellwildListing(id = "", status = "1", title = "x", url = "https://example.com/x"))
        assertEquals(emptyList<String>(), sent)
        assertEquals(SellwildCardLook(false, null), session.look(car))
        assertEquals(SellwildCardLook(false, null), session.look(nowhere))
    }

    @Test
    fun `feed codes and cache bases of unusual URLs`() {
        assertEquals("", SellwildFeedSlices.cacheBase("no-slash"))
        assertEquals("", SellwildFeedSlices.feedCode("https://x.example/"))
        assertEquals("_main", SellwildFeedSlices.feedCode("https://x.example/listings-img-data-sm"))
    }

    // ── Slice steps and their storage ────────────────────────────────────────

    @Test
    fun `no store keeps no step, and a file with no id moves nothing`() {
        val noStore = SellwildSliceSteps(null)
        val n = noStore.pickNumberedFile("k", 10, uid, { null }, { 0.0 })
        assertTrue(n in 1..10)
        noStore.noteSeen("anything")
        val picked = noStore.pickSlices("k", listOf("s-a1", "s-b2"), uid, 1) { 0.0 }
        noStore.noteSeen(picked.single())
        val store = MapStore()
        val steps = SellwildSliceSteps(store)
        steps.pickNumberedFile("k", 10, uid, { null }, { 0.0 })
        steps.noteSeen("k")
        assertTrue(store.map.isEmpty())
    }

    @Test
    fun `the prefs store reads and writes SharedPreferences`() {
        val fake = FakePrefs()
        val store = SellwildPrefsStore(fake.prefs)
        assertNull(store.getString("a"))
        store.putString("a", "1")
        assertEquals("1", store.getString("a"))
    }

    // ── The reader id in storage ─────────────────────────────────────────────

    @Test
    fun `a stored reader id is kept, and an upper-case one written back lower-case`() {
        val fake = FakePrefs(hashMapOf("_sw_uid" to uid.uppercase()))
        val provider = PrefsUid(fake.prefs)
        assertEquals(uid, provider())
        assertEquals(uid, provider.stored)
        assertEquals(uid, fake.map["_sw_uid"])
        val queue = SellwildEventQueue(provider, { _, _ -> 200 }, { 0L }, Dispatchers.Unconfined)
        assertEquals(uid, queue.storedUid)
    }

    @Test
    fun `storage that cannot be read or written gives an id for this run only, reported`() {
        val sink = ListSink()
        val unreadable = PrefsUid(FakePrefs(failReads = true).prefs)
        assertTrue(unreadable().isNotEmpty())
        assertNull(unreadable.stored)
        val unwritable = PrefsUid(FakePrefs(failWrites = true).prefs)
        assertTrue(unwritable().isNotEmpty())
        assertNull(unwritable.stored)
        assertEquals(1, sink.failures(SellwildFailureCode.STORAGE_READ_EXCEPTION).size)
        assertEquals(1, sink.failures(SellwildFailureCode.STORAGE_WRITE_EXCEPTION).size)
        // A queue over storage that holds no id keeps none for the slices.
        val queue = SellwildEventQueue(unreadable, { _, _ -> 200 }, { 0L }, Dispatchers.Unconfined)
        assertNull(queue.storedUid)
    }

    @Test
    fun `only a 5xx is retried`() {
        assertTrue(SellwildAPIClient.isRetryableStatus(500))
        assertTrue(SellwildAPIClient.isRetryableStatus(599))
        assertFalse(SellwildAPIClient.isRetryableStatus(499))
        assertFalse(SellwildAPIClient.isRetryableStatus(600))
    }

    // ── The real fetcher, against the in-process stub ────────────────────────

    private fun fetch(response: StubResponse, timeoutMs: Long = 2000): SellwildFetch =
        HttpStub.install { response }.use {
            runBlocking {
                SellwildHttpFetcher.on(
                    Dispatchers.Unconfined
                ).fetch("https://cache.example/f.json", timeoutMs, true)
            }
        }

    @Test
    fun `the fetcher gives a body with the geo headers, or the status`() {
        val body = fetch(StubResponse(200, "{}", mapOf("CloudFront-Viewer-Country" to "US")))
        assertEquals(SellwildFetch.Body("{}", mapOf("cloudfront-viewer-country" to "US")), body)
        assertEquals(SellwildFetch.Http(199), fetch(StubResponse(199)))
        assertEquals(SellwildFetch.Http(304), fetch(StubResponse(304)))
        assertEquals(SellwildFetch.Http(500), fetch(StubResponse(500, "down")))
    }

    @Test
    fun `a socket timeout is a timeout, and any other error a network miss`() {
        assertEquals(
            SellwildFetch.Timeout,
            HttpStub.install { throw java.net.SocketTimeoutException("slow") }.use { get() }
        )
        val broken = HttpStub.install { throw java.io.IOException("reset") }.use { get() }
        assertEquals("reset", (broken as SellwildFetch.Network).error?.message)
    }

    @Test
    fun `a body too big for memory (an Error) is a network miss, not a crash`() {
        val tooBig = HttpStub.install { throw OutOfMemoryError("Failed to allocate") }.use { get() }
        assertTrue((tooBig as SellwildFetch.Network).error is OutOfMemoryError)
    }

    private fun get(): SellwildFetch =
        runBlocking {
            SellwildHttpFetcher.on(
                Dispatchers.Unconfined
            ).fetch("https://cache.example/f.json", 2000, false)
        }

    @Test
    fun `a fetch past its deadline is a timeout, and its connection is dropped`() {
        HttpStub.install { StubResponse(hangs = true) }.use { stub ->
            val fetcher = SellwildHttpFetcher.on(Dispatchers.IO)
            val answer = runBlocking { fetcher.fetch("https://cache.example/slow.json", 20, false) }
            assertEquals(SellwildFetch.Timeout, answer)
            assertTrue(stub.awaitDropped())
        }
    }

    @Test
    fun `a fetch past its deadline before it could start opens no connection`() {
        val busy = HeldDispatcher()
        HttpStub.install { error("nothing may be asked for") }.use {
            val answer = runBlocking {
                SellwildHttpFetcher.on(busy).fetch("https://cache.example/late.json", 20, false)
            }
            assertEquals(SellwildFetch.Timeout, answer)
            busy.runAll()
        }
    }

    @Test
    fun `a fetch nobody waits for any more drops its connection`() {
        HttpStub.install { StubResponse(hangs = true) }.use { stub ->
            val fetcher = SellwildHttpFetcher.on(Dispatchers.IO)
            runBlocking { withTimeoutOrNull(20) { fetcher.fetch("https://cache.example/slow.json", 15_000, false) } }
            assertTrue(stub.awaitDropped())
        }
    }
}
