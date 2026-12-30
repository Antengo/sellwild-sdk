package com.sellwild.sdk

import org.json.JSONObject

/**
 * A [SellwildFetcher] that answers from a table, each URL's answers in turn (the last
 * repeats). Unknown URLs are 404.
 */
internal class FakeFetcher(vararg routes: Pair<String, Any>) : SellwildFetcher {
    data class Call(val url: String, val timeoutMs: Long, val noCache: Boolean)

    private val answers = HashMap<String, MutableList<SellwildFetch>>()
    val calls = mutableListOf<Call>()
    var throwFor: Set<String> = emptySet()

    /** URLs whose fetch never answers: it waits until the load is cancelled. */
    var hangFor: Set<String> = emptySet()

    init {
        for ((url, a) in routes) set(url, a)
    }

    fun set(url: String, answer: Any) {
        answers[url] = when (answer) {
            is List<*> -> answer.map { asFetch(it!!) }.toMutableList()
            else -> mutableListOf(asFetch(answer))
        }
    }

    private fun asFetch(a: Any): SellwildFetch = when (a) {
        is SellwildFetch -> a
        is String -> SellwildFetch.Body(a)
        is Int -> SellwildFetch.Http(a)
        else -> error("bad answer $a")
    }

    override suspend fun fetch(url: String, timeoutMs: Long, noCache: Boolean): SellwildFetch {
        calls += Call(url, timeoutMs, noCache)
        check(url !in throwFor) { "boom" }
        if (url in hangFor) kotlinx.coroutines.awaitCancellation()
        val list = answers[url] ?: return SellwildFetch.Http(404)
        return if (list.size > 1) list.removeAt(0) else list[0]
    }

    fun asked(url: String) = calls.count { it.url == url }
}

/** The feed, its local files and a load over a [FakeFetcher], shared by the loader tests. */
internal object FeedLoaderFixture {

    const val uid = "2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10"
    const val feedUrl = "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub"
    const val manifest = "https://cache.sellwild.com/slices/pubs/examplepub.json"
    fun slice(id: String) = "https://cache.sellwild.com/slices/$id-avif"

    fun feed(vararg ids: String, rv: String? = null, extra: (String) -> String = { "" }): String {
        val rs = ids.joinToString(
            ","
        ) { """{"id":"$it","title":"Item $it","photos":[{"url":"https://img.example/$it.jpg"}]${extra(it)}}""" }
        val config = rv?.let { ""","config":{"rv":"$it"}""" }.orEmpty()
        return """{"result":{"rs":[$rs]$config}}"""
    }

    fun config(remote: JSONObject = JSONObject(), code: String = "examplepub") =
        SellwildConfig(
            partnerCode = code,
            listingsUrl = feedUrl,
            slug = "examplepub-app",
            remoteJson = remote.toString()
        )

    class Rig(
        val fetcher: FakeFetcher,
        val store: MapStore = MapStore(),
        val sink: ListSink = ListSink(),
        val readerId: String? = null,
        val state: String? = null,
        rng: Double = 0.0,
    ) {
        val delays = mutableListOf<Long>()
        val headers = mutableListOf<Map<String, String>>()
        val steps = SellwildSliceSteps(store)
        val loader = SellwildFeedLoader(
            fetcher = fetcher,
            steps = steps,
            readerId = readerId,
            geoState = { state },
            rng = { rng },
            nowMs = { 0L },
            delayMs = { delays += it },
            onPrimaryHeaders = { headers += it },
        )
    }

    fun ids(load: SellwildFeedLoad) = load.listings.map { it.id }

    fun slicesOn(count: Any? = null): JSONObject = JSONObject().put(
        "SLICES",
        true
    ).apply { if (count != null) put("SLICE_COUNT", count) }

    const val sportsBase = "https://cache.sellwild.com/"
    fun sportsRemote(template: String = SellwildLocalFeeds.SPORTS_TEMPLATE, extra: String = "") =
        JSONObject(
            """{"LOCALIZED_LISTINGS":{"baseUrl":"$sportsBase","urlTemplate":"$template","frequency":50$extra}}"""
        )

    val sportsManifest = "${sportsBase}sports-slices/states/tx.json"
    fun sportsSlice(id: String) = "${sportsBase}sports-slices/s/$id.json"

    val lanes = JSONObject("""{"LOCAL_CAR_LANES":[{"lane":"examplecars","percent":50}]}""")
    const val carManifest = "https://cache.sellwild.com/vehicles/examplecars/states/tx.json"
    fun carSlice(id: String) = "https://cache.sellwild.com/vehicles/examplecars/s/$id.json"
    fun carFile(n: Int) = "https://cache.sellwild.com/vehicles/examplecars/vehicles-img-data-sm-tx-$n.json"
    val place: (String) -> String = { ""","locationText":" Austin, TX """ + "\"" }
}
