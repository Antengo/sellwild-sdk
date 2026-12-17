package com.sellwild.sdk

/** How a card draws a listing: a local car (and a slice card beside the cars) shows its place, no seller line, a one-line title. */
internal data class SellwildCardLook(val carLook: Boolean, val place: String?)

/**
 * One successful feed load as the view uses it: what each card counts, the
 * URL a tap opens and the events it sends (spec/FEED-PARITY.md sections 5,
 * 6 and 7). Keeps the view thin; no Android classes, so it is unit-tested.
 * Never throws to its caller.
 */
internal class SellwildFeedSession(
    val load: SellwildFeedLoad,
    private val config: SellwildConfig,
    private val steps: SellwildSliceSteps,
    private val reporter: SellwildFailureReporter,
    private val sink: SellwildEventSink?,
    private val uid: String?,
) {
    val exposure = SellwildFeedExposure(load.tag, load.feedUrl).also { e ->
        for ((kind, why) in load.sliceReads) e.noteSliceRead(kind, why)
    }

    private val tracker = SellwildJs.remoteValue(config.remoteJson, "TRADEDOUBLER")
    private var viewSent = false
    private var feedViewSent = false

    private fun send(e: SellwildFeedEvent?, action: String? = null) {
        if (e == null) return
        try {
            sink?.send(e.event, action, e.label, e.attributes)
        } catch (_: Throwable) {
            // Analytics never take the feed down.
        }
    }

    /** A card drew [listing]: its local file is counted, and the load's first card sends `view`. */
    @Synchronized fun cardDrawn(listing: SellwildListing) {
        load.localTagOf(listing)?.let { exposure.noteLocalDrawn(it.kind, it.file) }
        if (!viewSent) {
            viewSent = true
            send(SellwildFeedEvents.view(config.partnerCode))
        }
    }

    /** A card of [listing] became viewable: the feed is seen, a local card counts, and its slice moves the reader on. */
    fun cardViewable(listing: SellwildListing) {
        try {
            exposure.noteFeedSeen()
            load.localTagOf(listing)?.let { exposure.noteLocalSeen(it.kind, it.file, listing.id) }
            load.stepFileOf(listing)?.let { steps.noteSeen(it) }
        } catch (_: Throwable) {
            // Counting never takes the feed down.
        }
    }

    /** The URL a tap on [listing] opens: the web's listing link, with the reader id on sellwild.com links. */
    fun urlFor(listing: SellwildListing): String = resolve(listing).url

    private fun resolve(listing: SellwildListing): SellwildListingLinks.Resolved {
        val r = SellwildListingLinks.listingUrl(
            SellwildListingLinks.inputOf(listing), load.tag, config.partnerCode, config.bhTag, tracker,
        )
        return r.copy(url = SellwildListingLinks.withWidgetUid(r.url, uid))
    }

    /**
     * A tap on [listing]: reports a refused link, counts the click (a local
     * card's for its file, any other for the feed) and sends `click` or
     * `clickLotlinx`. Returns the URL to open.
     */
    fun tap(listing: SellwildListing): String {
        val r = try {
            resolve(listing)
        } catch (_: Throwable) {
            SellwildListingLinks.Resolved(SellwildListingLinks.withWidgetUid("${SellwildListingLinks.PRODUCT_URL}/${listing.id}", uid))
        }
        for ((code, msg) in r.failures) reporter.report(code, "listings", "warn", msg)
        try {
            val offsite = SellwildListingLinks.isOffsite(r.url)
            val local = load.localTagOf(listing)
            if (local != null) exposure.noteLocalClick(local.kind, local.file, offsite) else exposure.noteFeedClick(offsite)
            send(SellwildFeedEvents.click(listing, config.slug, config.partnerCode, load.tag))
        } catch (_: Throwable) {
            // Counting never blocks the tap.
        }
        return r.url
    }

    /** Sends the load's `feedView` once (the app went to the background, or the feed left the screen). */
    @Synchronized fun finish() {
        if (feedViewSent) return
        feedViewSent = true
        send(SellwildFeedEvents.feedView(exposure, config.partnerCode))
    }

    /** How a card draws [listing]. */
    fun look(listing: SellwildListing): SellwildCardLook {
        val place = listing.locationText?.trim()?.ifEmpty { null }
        val car = load.localTagOf(listing)?.kind == SellwildLocalKind.CARS && place != null
        val carLook = car || (load.hasCarLanes && load.sliceOf(listing) != null)
        return SellwildCardLook(carLook, if (carLook) place else null)
    }
}
