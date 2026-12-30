package com.sellwild.sdk

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Unit tests for the last-good remote config cache ([SellwildConfigCache]) and
 * the "fetched body or cached body" decision behind `SellwildSDK.configure`
 * ([SellwildSDK.resolveConfig]). Pure JVM: the cache takes its directory as a
 * parameter, so these point it at a temp dir — no network, no Context.
 */
class SellwildConfigCacheTest {

    @get:Rule
    val tmp = TemporaryFolder()

    private val body =
        """{"CODE":"acme","SLUG":"acme-main","AD_STACK":"prebid",""" +
            """"MOBILE_ZID":["101","102"],"MOBILE_BANNER_ZID":"201"}"""

    private val otherBody =
        """{"CODE":"acme","SLUG":"acme-main","AD_STACK":"prebid",""" +
            """"MOBILE_ZID":["301"],"MOBILE_BANNER_ZID":"401"}"""

    /** A cache dir that does not exist yet — it must be created on demand. */
    private fun cacheDir(): File = File(tmp.root, "sellwild")

    // ── SellwildConfigCache ──────────────────────────────────────────────────

    @Test
    fun `write then read round trips the raw body`() {
        val dir = cacheDir()
        assertFalse(dir.exists())

        assertTrue(SellwildConfigCache.write(dir, "acme", "acme-main", body))

        assertTrue(dir.isDirectory)
        assertEquals(body, SellwildConfigCache.read(dir, "acme", "acme-main"))
        // Temp file was renamed into place — nothing else is left behind.
        assertEquals(
            listOf(SellwildConfigCache.fileName("acme", "acme-main")),
            dir.list()?.toList(),
        )
    }

    @Test
    fun `read returns null when nothing was cached`() {
        // Directory missing entirely.
        assertNull(SellwildConfigCache.read(cacheDir(), "acme", "acme-main"))

        // Directory present, different key.
        val dir = cacheDir()
        SellwildConfigCache.write(dir, "acme", "acme-main", body)
        assertNull(SellwildConfigCache.read(dir, "acme", "acme-other"))
        assertNull(SellwildConfigCache.read(dir, "other", "acme-main"))
        // A blank file is no cache.
        SellwildConfigCache.write(dir, "acme", "blank", "  ")
        assertNull(SellwildConfigCache.read(dir, "acme", "blank"))
    }

    @Test
    fun `write replaces the previous body`() {
        val dir = cacheDir()
        SellwildConfigCache.write(dir, "acme", "acme-main", body)

        assertTrue(SellwildConfigCache.write(dir, "acme", "acme-main", otherBody))

        assertEquals(otherBody, SellwildConfigCache.read(dir, "acme", "acme-main"))
        assertEquals(1, dir.list()?.size)
    }

    @Test
    fun `write and read swallow io errors`() {
        // The "directory" is a regular file, so nothing can be created in it.
        val notADir = tmp.newFile("not-a-dir")

        assertFalse(SellwildConfigCache.write(notADir, "acme", "acme-main", body))
        assertNull(SellwildConfigCache.read(notADir, "acme", "acme-main"))
    }

    @Test
    fun `sanitize replaces everything outside the safe set`() {
        assertEquals("acme-main_1", SellwildConfigCache.sanitize("acme-main_1"))
        assertEquals("ac_me___x_y", SellwildConfigCache.sanitize("ac/me..\\x y"))
        assertEquals(64, SellwildConfigCache.sanitize("x".repeat(200)).length)
    }

    @Test
    fun `fileName is a plain file name inside the cache dir`() {
        val safe = Regex("config-[A-Za-z0-9_-]+\\.json")

        assertTrue(safe.matches(SellwildConfigCache.fileName("acme", "acme-main")))
        assertTrue(
            SellwildConfigCache.fileName("acme", "acme-main").startsWith("config-acme-acme-main-")
        )

        val hostile = SellwildConfigCache.fileName("../../etc", "a b/c.json")
        assertTrue(hostile, safe.matches(hostile))
        val dir = cacheDir()
        assertEquals(dir, File(dir, hostile).parentFile)
    }

    @Test
    fun `fileName keeps keys that sanitize alike apart`() {
        assertNotEquals(
            SellwildConfigCache.fileName("a-b", "c"),
            SellwildConfigCache.fileName("a", "b-c"),
        )
        assertNotEquals(
            SellwildConfigCache.fileName("a/b", "c"),
            SellwildConfigCache.fileName("a_b", "c"),
        )
        // Stable for the same key.
        assertEquals(
            SellwildConfigCache.fileName("acme", "acme-main"),
            SellwildConfigCache.fileName("acme", "acme-main"),
        )
    }

    // ── SellwildSDK.resolveConfig ────────────────────────────────────────────

    @Test
    fun `resolveConfig applies a fresh body and caches it`() {
        val dir = cacheDir()

        val config = SellwildSDK.resolveConfig("acme", "acme-main", body, dir)

        assertEquals(body, config.remoteJson)
        assertEquals("acme-main", config.slug)
        assertEquals(listOf("101", "102"), config.mobileZids)
        assertEquals("201", config.mobileBannerZid)
        assertEquals(body, SellwildConfigCache.read(dir, "acme", "acme-main"))
    }

    @Test
    fun `resolveConfig falls back to the cached body when the fetch failed`() {
        val dir = cacheDir()
        val fresh = SellwildSDK.resolveConfig("acme", "acme-main", body, dir)

        // fetchedBody == null: network error, timeout or non-2xx.
        val offline = SellwildSDK.resolveConfig("acme", "acme-main", null, dir)

        // Applied exactly as the fresh one was.
        assertEquals(fresh, offline)
        assertEquals(body, offline.remoteJson)
        assertEquals(listOf("101", "102"), offline.mobileZids)
        assertEquals(
            SellwildAdStack.PREBID_ONLY,
            SellwildAdStack.resolve(offline.remoteJson, "101"),
        )
    }

    @Test
    fun `resolveConfig returns defaults when the fetch failed and nothing is cached`() {
        val config = SellwildSDK.resolveConfig("acme", "acme-main", null, cacheDir())

        assertEquals(SellwildConfig(partnerCode = "acme"), config)
        assertNull(config.remoteJson)
        assertTrue(config.mobileZids.isEmpty())
        // Unknown stack → no GAM request.
        assertEquals(
            SellwildAdStack.PREBID_ONLY,
            SellwildAdStack.resolve(config.remoteJson, null),
        )
    }

    @Test
    fun `resolveConfig does not use another slug's cache`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("acme", "acme-main", body, dir)

        val config = SellwildSDK.resolveConfig("acme", "acme-other", null, dir)

        assertEquals(SellwildConfig(partnerCode = "acme"), config)
    }

    @Test
    fun `resolveConfig treats a body that is not a JSON object as a failed fetch`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("acme", "acme-main", body, dir)

        for (bad in listOf("<html>502</html>", "[]", "")) {
            val config = SellwildSDK.resolveConfig("acme", "acme-main", bad, dir)
            assertEquals("body=$bad", body, config.remoteJson)
        }
        // The bad bodies never overwrote the last good one.
        assertEquals(body, SellwildConfigCache.read(dir, "acme", "acme-main"))

        // …and with no cache they yield defaults.
        val none = SellwildSDK.resolveConfig("acme", "acme-main", "<html>", File(tmp.root, "empty"))
        assertEquals(SellwildConfig(partnerCode = "acme"), none)
    }

    @Test
    fun `resolveConfig replaces the cache with a newer fresh body`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("acme", "acme-main", body, dir)
        SellwildSDK.resolveConfig("acme", "acme-main", otherBody, dir)

        val offline = SellwildSDK.resolveConfig("acme", "acme-main", null, dir)

        assertEquals(otherBody, offline.remoteJson)
        assertEquals(listOf("301"), offline.mobileZids)
    }

    @Test
    fun `resolveConfig ignores a corrupt cache file`() {
        val dir = cacheDir()
        SellwildConfigCache.write(dir, "acme", "acme-main", "{not json")

        val config = SellwildSDK.resolveConfig("acme", "acme-main", null, dir)

        assertEquals(SellwildConfig(partnerCode = "acme"), config)
    }

    @Test
    fun `resolveConfig works without a cache dir`() {
        // No application Context → caching is skipped, nothing throws.
        val fresh = SellwildSDK.resolveConfig("acme", "acme-main", body, null)
        assertEquals(body, fresh.remoteJson)

        val offline = SellwildSDK.resolveConfig("acme", "acme-main", null, null)
        assertEquals(SellwildConfig(partnerCode = "acme"), offline)
    }

    @Test
    fun `resolveConfig still applies the fresh body when the cache is unwritable`() {
        val notADir = tmp.newFile("not-a-dir")

        val config = SellwildSDK.resolveConfig("acme", "acme-main", body, notADir)

        assertEquals(body, config.remoteJson)
    }

    // ── Removed config (404 / 410, or repeated 403) ──────────────────────────

    // ── Saved config first (useCachedConfigFirst) ────────────────────────────

    @Test
    fun `savedConfig is null until a download succeeds`() {
        val dir = cacheDir()
        assertNull(SellwildSDK.savedConfig("example", "example-main", dir))
        assertNull(SellwildSDK.savedConfig("example", "example-main", null))
        SellwildSDK.resolveConfig("example", "example-main", null, dir)
        assertNull(SellwildSDK.savedConfig("example", "example-main", dir))
    }

    @Test
    fun `savedConfig is the last good download and follows the background one`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("example", "example-main", body, dir)

        assertEquals(body, SellwildSDK.savedConfig("example", "example-main", dir)?.remoteJson)
        assertNull(SellwildSDK.savedConfig("example", "example-other", dir))

        // The background download brings a new config: the next call gets it.
        val newer = """{"MOBILE_ZID":["202"]}"""
        SellwildSDK.resolveConfig("example", "example-main", newer, dir)
        assertEquals(newer, SellwildSDK.savedConfig("example", "example-main", dir)?.remoteJson)

        // And a removed one leaves nothing to return first.
        SellwildSDK.resolveConfig("example", "example-main", null, dir, gone = true)
        assertNull(SellwildSDK.savedConfig("example", "example-main", dir))
    }

    @Test
    fun `one 403 keeps the saved config`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("example", "example-main", body, dir)

        val denied = SellwildSDK.resolveConfig("example", "example-main", null, dir, denied = true)

        assertEquals(body, denied.remoteJson)
        assertEquals(body, SellwildConfigCache.read(dir, "example", "example-main"))
    }

    @Test
    fun `repeated 403s remove the saved config`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("example", "example-main", body, dir)

        var last = SellwildSDK.resolveConfig("example", "example-main", null, dir, denied = true)
        repeat(SellwildSDK.DENIED_ANSWERS_BEFORE_GONE - 1) {
            last = SellwildSDK.resolveConfig("example", "example-main", null, dir, denied = true)
        }

        assertEquals(SellwildConfig(partnerCode = "example"), last)
        assertNull(SellwildConfigCache.read(dir, "example", "example-main"))
    }

    @Test
    fun `a good answer restarts the 403 count`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("example", "example-main", body, dir)
        repeat(SellwildSDK.DENIED_ANSWERS_BEFORE_GONE - 1) {
            SellwildSDK.resolveConfig("example", "example-main", null, dir, denied = true)
        }
        SellwildSDK.resolveConfig("example", "example-main", body, dir)

        val denied = SellwildSDK.resolveConfig("example", "example-main", null, dir, denied = true)

        assertEquals(body, denied.remoteJson)
    }

    @Test
    fun `403 counts as removed only at the limit`() {
        assertFalse(SellwildSDK.deniedMeansGone(1))
        assertFalse(SellwildSDK.deniedMeansGone(SellwildSDK.DENIED_ANSWERS_BEFORE_GONE - 1))
        assertTrue(SellwildSDK.deniedMeansGone(SellwildSDK.DENIED_ANSWERS_BEFORE_GONE))
    }

    @Test
    fun `gone status codes cover a removed config`() {
        assertFalse(403 in SellwildSDK.GONE_STATUS_CODES)
        assertTrue(404 in SellwildSDK.GONE_STATUS_CODES)
        assertTrue(410 in SellwildSDK.GONE_STATUS_CODES)
        assertFalse(500 in SellwildSDK.GONE_STATUS_CODES)
        assertFalse(429 in SellwildSDK.GONE_STATUS_CODES)
    }

    @Test
    fun `resolveConfig discards the cache and returns defaults when the config is gone`() {
        val dir = cacheDir()
        SellwildSDK.resolveConfig("acme", "acme-main", body, dir)

        val gone = SellwildSDK.resolveConfig("acme", "acme-main", null, dir, gone = true)

        assertEquals(SellwildConfig(partnerCode = "acme"), gone)
        assertNull(SellwildConfigCache.read(dir, "acme", "acme-main"))
        // Nothing left to reuse on a later plain failure.
        val later = SellwildSDK.resolveConfig("acme", "acme-main", null, dir)
        assertEquals(SellwildConfig(partnerCode = "acme"), later)
    }

    @Test
    fun `delete removes only the named key and never throws`() {
        val dir = cacheDir()
        SellwildConfigCache.write(dir, "acme", "acme-main", body)
        SellwildConfigCache.write(dir, "acme", "acme-other", body)

        assertTrue(SellwildConfigCache.delete(dir, "acme", "acme-main"))

        assertNull(SellwildConfigCache.read(dir, "acme", "acme-main"))
        assertEquals(body, SellwildConfigCache.read(dir, "acme", "acme-other"))
        assertFalse(SellwildConfigCache.delete(File(tmp.root, "missing"), "acme", "acme-main"))
    }

    @Test
    fun `a cache file that cannot be read is reported and reads as no cache`() {
        val sink = ListSink()
        val dir = cacheDir()
        assertTrue(SellwildConfigCache.write(dir, "acme", "acme-main", body))
        val file = File(dir, SellwildConfigCache.fileName("acme", "acme-main"))
        file.setReadable(false)
        try {
            org.junit.Assume.assumeFalse("running as a user that reads any file", file.canRead())
            assertNull(SellwildConfigCache.read(dir, "acme", "acme-main"))
            assertEquals(1, sink.failures(com.sellwild.sdk.failures.SellwildFailureCode.STORAGE_READ_EXCEPTION).size)
        } finally {
            file.setReadable(true)
        }
    }

    @Test
    fun `a 403 count that cannot be saved is one 403, reported, so the saved config stays`() {
        val sink = ListSink()
        val notADir = tmp.newFile("no-dir")

        assertEquals(1, SellwildConfigCache.recordDenied(notADir, "acme", "acme-main"))

        assertEquals(1, sink.failures(com.sellwild.sdk.failures.SellwildFailureCode.STORAGE_WRITE_EXCEPTION).size)
    }

    @Test
    fun `a 403 count that is not a number starts over`() {
        val dir = cacheDir()
        assertEquals(1, SellwildConfigCache.recordDenied(dir, "acme", "acme-main"))
        val count = dir.listFiles()!!.single()
        assertEquals(2, SellwildConfigCache.recordDenied(dir, "acme", "acme-main"))

        count.writeText("many")
        assertEquals(1, SellwildConfigCache.recordDenied(dir, "acme", "acme-main"))
        count.writeText("-5")
        assertEquals(1, SellwildConfigCache.recordDenied(dir, "acme", "acme-main"))

        SellwildConfigCache.clearDenied(dir, "acme", "acme-main")
        assertEquals(0, dir.list()!!.size)
    }

    @Test
    fun `a target that cannot be replaced is not stored, and its temp file goes`() {
        val dir = cacheDir()
        val target = File(dir, SellwildConfigCache.fileName("acme", "acme-main"))
        target.mkdirs()
        File(target, "child").writeText("x")

        assertFalse(SellwildConfigCache.write(dir, "acme", "acme-main", body))
        assertEquals(listOf(target.name), dir.list()!!.toList())
    }
}
