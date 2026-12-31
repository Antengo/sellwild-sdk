package com.sellwild.sdk

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test
import java.io.File

/** The feed on a phone that cannot draw AVIF, against spec/webp-files.json, which every platform's tests read. */
class SellwildWebpFilesTest {

    private val table = JSONObject(File(File(FeedVectors.path).parentFile, "webp-files.json").readText())

    private fun cases(name: String): List<Pair<String, String>> {
        val rows = table.getJSONArray(name)
        return (0 until rows.length()).map { rows.getJSONObject(it).run { getString("in") to getString("out") } }
    }

    private val cars = "https://cache.sellwild.com/vehicles/examplecars/s/examplecars-tx-1.json"
    private val feed = "https://cache.sellwild.com/listings-img-data-sm-avif"

    @Test
    fun `each file has its WebP copy, and any other address is as it was`() =
        cases("files").forEach { (url, webp) -> assertEquals(webp, SellwildWebpFiles.fileUrl(url)) }

    @Test
    fun `a car photo has its WebP copy, from the CDN`() =
        cases("carPhotos").forEach { (url, webp) ->
            assertEquals("""["$webp","$webp"]""", SellwildWebpFiles.carPhotos("""["$url","$url"]"""))
        }

    @Test
    fun `Android 11 asks for WebP files, with the same deadline and cache rule, and Android 12 does not`() {
        val asked = ArrayList<Triple<String, Long, Boolean>>()
        val inner = SellwildFetcher { url, timeoutMs, noCache ->
            asked += Triple(url, timeoutMs, noCache)
            SellwildFetch.Timeout
        }
        assertSame(SellwildFetch.Timeout, runBlocking { SellwildWebpFiles.fetcher(inner, 30).fetch(feed, 1000, true) })
        assertEquals(listOf(Triple("https://cache.sellwild.com/listings-img-data-sm", 1000L, true)), asked)
        assertSame(inner, SellwildWebpFiles.fetcher(inner, 31))
    }

    @Test
    fun `a car file's photos are swapped and its headers kept, and another file's text is as it came`() {
        val (photo, webp) = cases("carPhotos").first()
        val body = SellwildFetch.Body("""["$photo"]""", mapOf("a" to "b"))
        val fetcher = SellwildWebpFiles.fetcher({ _, _, _ -> body }, 30)
        assertEquals(body.copy(text = """["$webp"]"""), runBlocking { fetcher.fetch(cars, 1000, false) })
        assertSame(body, runBlocking { fetcher.fetch(feed, 1000, false) })
    }
}
