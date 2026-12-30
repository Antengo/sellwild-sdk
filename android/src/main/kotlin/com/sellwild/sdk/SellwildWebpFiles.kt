package com.sellwild.sdk

import android.os.Build

/**
 * The feed on a phone that cannot draw AVIF, Android 11 and older (spec/FEED-PARITY.md, Words 6):
 * each file is asked for as its WebP copy, and a car photo as its own.
 */
internal object SellwildWebpFiles {

    /** A listings feed or pub slice with AVIF photos; the WebP one has the same name without `-avif`. */
    private val AVIF_FEED = Regex("(/listings-img-data-sm|/slices/[^/?#]+?)-avif(?=[-.?#]|$)")

    /** A numbered or state file of cars or sports. */
    private val STATE_FILE = Regex("((?:sports|vehicles)-img-data-sm)-(?!webp-)")

    /** A car or sports slice. */
    private val STATE_SLICE =
        Regex("(/(?:sports-slices|vehicles/[^/?#]+)/s/(?![^/?#]*-webp\\.json)[^/?#]+)\\.json")

    /** A car photo as a file names it: on the bucket. */
    private val CAR_PHOTO =
        Regex("https://sellwild-sports-cache\\.s3\\.us-east-1\\.amazonaws\\.com/(vehicles/photos/[\\w-]+)\\.avif")

    /** The WebP copy of a listings file; any other address as it is. */
    fun fileUrl(url: String): String =
        url.replace(AVIF_FEED, "$1").replace(STATE_FILE, "$1-webp-").replace(STATE_SLICE, "$1-webp.json")

    /** [text], a car file, with each photo's WebP copy, read through the CDN. */
    fun carPhotos(text: String): String = text.replace(CAR_PHOTO, "https://cache.sellwild.com/$1.webp")

    /** [fetcher], for files with photos this Android version can draw. */
    fun fetcher(fetcher: SellwildFetcher, sdkInt: Int = Build.VERSION.SDK_INT): SellwildFetcher =
        if (sdkInt < Build.VERSION_CODES.S) webp(fetcher) else fetcher

    /** What fails is reported under the address the feed asked for. */
    private fun webp(fetcher: SellwildFetcher) = SellwildFetcher { url, timeoutMs, noCache ->
        val got = fetcher.fetch(fileUrl(url), timeoutMs, noCache)
        if (got is SellwildFetch.Body && "/vehicles/" in url) got.copy(text = carPhotos(got.text)) else got
    }
}
