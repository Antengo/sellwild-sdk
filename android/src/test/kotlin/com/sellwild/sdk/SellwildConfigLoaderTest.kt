package com.sellwild.sdk

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.atomic.AtomicInteger

/**
 * When `configure` downloads and when it reuses: [SellwildConfigLoader] with a
 * fake CDN, a fake clock and a temp directory. The iOS and JavaScript tests
 * check the same cases.
 */
class SellwildConfigLoaderTest {

    @get:Rule
    val tmp = TemporaryFolder()

    private fun titled(title: String) =
        SellwildSDK.Fetched("""{"TITLE":"$title"}""", gone = false, denied = false)

    private val failed = SellwildSDK.Fetched(null, gone = false, denied = false)
    private val gone = SellwildSDK.Fetched(null, gone = true, denied = false)

    /** A fake CDN and clock. Answers are used in order; the last one repeats. */
    private inner class Fake(vararg answers: SellwildSDK.Fetched, private val delayMs: Long = 0) {
        private val queue = answers.toMutableList()
        val calls = AtomicInteger()

        @Volatile
        var timeMs = 1_000_000L
        val loader = SellwildConfigLoader(nowMs = { timeMs }) { _, _, _, _ ->
            calls.incrementAndGet()
            val next = synchronized(queue) { if (queue.size > 1) queue.removeAt(0) else queue[0] }
            if (delayMs > 0) Thread.sleep(delayMs)
            next
        }

        suspend fun load(slug: String = "main", cachedFirst: Boolean = false): SellwildConfig =
            loader.load("acme", slug, 5000, cachedFirst, File(tmp.root, "sellwild"), "android")
    }

    private fun CoroutineScope.titleLater(fake: Fake) = async { fake.load().title }

    @Test
    fun `reuses within five minutes then waits for a new download`() = runBlocking {
        val fake = Fake(titled("one"), titled("two"))
        assertEquals("one", fake.load().title)
        fake.timeMs += 299_999
        assertEquals("one", fake.load().title)
        assertEquals(1, fake.calls.get())

        fake.timeMs += 1
        assertEquals("two", fake.load().title)
        assertEquals(2, fake.calls.get())
    }

    @Test
    fun `calls made together share one download`() = runBlocking {
        val fake = Fake(titled("one"), delayMs = 200)
        val titles = List(8) { titleLater(fake) }.awaitAll()
        assertEquals(List(8) { "one" }, titles)
        assertEquals(1, fake.calls.get())
    }

    @Test
    fun `another slug downloads its own`() = runBlocking {
        val fake = Fake(titled("one"), titled("two"))
        fake.load()
        assertEquals("two", fake.load(slug = "other").title)
    }

    @Test
    fun `a failure uses the saved copy and is not reused`() = runBlocking {
        val fake = Fake(titled("one"), failed, titled("two"))
        fake.load()
        fake.timeMs += 300_000
        assertEquals("one", fake.load().title)
        assertEquals("two", fake.load().title)
        assertEquals(3, fake.calls.get())
    }

    @Test
    fun `a removed config is not reused`() = runBlocking {
        val fake = Fake(titled("one"), gone, failed)
        fake.load()
        fake.timeMs += 300_000
        assertNull(fake.load().remoteJson)
        assertNull(fake.load().remoteJson)
    }

    @Test
    fun `clear makes the next call download`() = runBlocking {
        val fake = Fake(titled("one"), titled("two"))
        fake.load()
        fake.loader.clear()
        assertEquals("two", fake.load().title)
    }

    @Test
    fun `a download that was cleared while it ran is not kept`() = runBlocking {
        val fake = Fake(titled("one"), titled("two"), delayMs = 200)
        val first = async { fake.load() }
        while (fake.calls.get() == 0) delay(5)
        fake.loader.clear()

        assertEquals("its caller still gets it", "one", first.await().title)
        assertEquals("two", fake.load().title)
    }

    @Test
    fun `a download's time is handed out once, and a reused config has none`() = runBlocking {
        val timed = SellwildSDK.Fetched("""{"TITLE":"one"}""", gone = false, denied = false, fetchMs = 120)
        val fake = Fake(timed, failed)
        assertNull("nothing downloaded yet", fake.loader.takeFetchMs("acme", "main"))

        fake.load()
        assertEquals(120L, fake.loader.takeFetchMs("acme", "main"))
        fake.load()
        assertNull(fake.loader.takeFetchMs("acme", "main"))
        assertNull(fake.loader.takeFetchMs("acme", "other"))
    }

    @Test
    fun `cached first returns the saved copy then the background download`() = runBlocking {
        Fake(titled("one")).load()

        val relaunched = Fake(titled("two"), delayMs = 100)
        assertEquals("one", relaunched.load(cachedFirst = true).title)
        delay(1000)
        assertEquals("two", relaunched.load(cachedFirst = true).title)
        assertEquals(1, relaunched.calls.get())
    }
}
