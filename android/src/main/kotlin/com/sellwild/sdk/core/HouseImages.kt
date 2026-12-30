package com.sellwild.sdk.core

import java.net.URL

/** Pure decisions for house and native ad images. */
internal object HouseImages {

    /** Where an image comes from, or why it is refused. */
    sealed class Source {
        /** A `data:` URI: the base64 payload after the first comma. */
        class Inline(val base64: String) : Source()

        /** An http or https URL. */
        class Remote(val url: URL) : Source()

        /**
         * Not loadable. [url] is what logFailure may take a host from: null for a `data:`
         * URI, which has none.
         */
        class Refused(val reason: String, val url: String?) : Source()
    }

    /**
     * `data:` URIs decode inline; anything else must be http or https, so a `file://`
     * value from remote config or listing data cannot turn an image fetch into a
     * local-file read.
     */
    fun source(url: String): Source {
        if (url.startsWith("data:")) {
            val comma = url.indexOf(',')
            if (comma < 0) return Source.Refused("data URI without a comma", url = null)
            return Source.Inline(url.substring(comma + 1))
        }
        val remote = Fetch.httpUrl(url).getOrNull() ?: return Source.Refused("not an http(s) URL", url = url)
        return Source.Remote(remote)
    }

    /**
     * What to shrink a photo by when it is decoded, a power of 2 (BitmapFactory's inSampleSize):
     * the most that leaves it as big as it is drawn on both sides, and enough that Android can
     * draw it at all (it throws for a bitmap over 100 MB).
     */
    fun sampleSize(width: Int, height: Int, drawnWidth: Int, drawnHeight: Int): Int {
        var sample = 1
        fun halfIsEnough() =
            width / sample / 2 >= drawnWidth.coerceAtLeast(1) && height / sample / 2 >= drawnHeight.coerceAtLeast(1)
        fun tooBig() = (width / sample).toLong() * (height / sample) > MAX_PIXELS
        while (halfIsEnough() || tooBig()) sample *= 2
        return sample
    }

    /** 32 MB at 4 bytes a pixel. */
    private const val MAX_PIXELS = 8_000_000L

    /** djb2 over the URL's bytes: the stable (launch-independent) disk cache file name. */
    fun djb2(url: String): Long {
        var hash = 5381L
        for (b in url.toByteArray()) hash = hash * 33 + b
        return hash
    }
}
