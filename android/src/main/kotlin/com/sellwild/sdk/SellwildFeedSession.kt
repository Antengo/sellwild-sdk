package com.sellwild.sdk

import com.sellwild.sdk.failures.SellwildFailureComponent

/**
 * How a card draws a listing: a local car (and a slice card beside the cars) shows its
 * place, no seller line, a one-line title.
 */
internal data class SellwildCardLook(val carLook: Boolean, val place: String?)

/**
 * One successful feed load as the view uses it: what each card counts, the
 * URL a tap opens and the events it sends (spec/FEED-PARITY.md sections 5,
 * 6 and 7). Keeps the view thin; no Android classes, so it is unit-tested.
 * Never throws to its caller.
 */
internal class SellwildFeedSession(
    load: SellwildFeedLoad,
    private val config: SellwildConfig,
    private val steps: SellwildSliceSteps,
    private val sink: SellwildEventSink?,
    private val uid: String?,
    /** The reader id as links may carry it. */
    private val linkId: (String?) -> String? = SellwildLinkId::of,
) {
    /** The load as it is on screen: its first cards, then with the local files among them ([mixIn]). */
    var load: SellwildFeedLoad = load
        private set

    private val partnerCode = config.feedPartnerCode

    val exposure = SellwildFeedExposure(load.tag, load.feedUrl, load.sliceReads)

    /** The app config's link rules (spec 5): read once per load. */
    val linkRules = SellwildLinkRules.of(config.remoteJson)
    private var feedViewSent = false

    /** The same load with its sports and cars in (spec 8.3). What was counted so far stays: it has one feedView. */
    fun mixIn(whole: SellwildFeedLoad) {
        load = whole
    }

    /** A card drew [listing]: its local file is counted. */
    fun cardDrawn(listing: SellwildListing) {
        load.localTagOf(listing)?.let { exposure.noteLocalDrawn(it.kind, it.file) }
    }

    /**
     * A card of [listing] became viewable: the feed is seen, a local card counts, and its
     * slice moves the reader on. A house card's listing ([inHouseCard]) is not one of pf_ids.
     */
    fun cardViewable(listing: SellwildListing, inHouseCard: Boolean = false) {
        // In-memory counts; the step store reports its own storage failures.
        cardDrawn(listing)
        exposure.noteFeedSeen()
        if (!inHouseCard) exposure.noteListingSeen(listing.id)
        load.localTagOf(listing)?.let { exposure.noteLocalSeen(it.kind, it.file, listing.id) }
        load.stepFileOf(listing)?.let { steps.noteSeen(it) }
    }

    /** The URL a tap on [listing] opens: the web's listing link, with [linkId] on sellwild.com links. */
    fun urlFor(listing: SellwildListing): String = resolve(listing).url

    private fun resolve(listing: SellwildListing): SellwildListingLinks.Resolved {
        val r = SellwildListingLinks.listingUrl(
            SellwildListingLinks.inputOf(listing),
            load.tag,
            partnerCode,
            config.bhTag,
            linkRules,
        )
        return r.copy(url = SellwildListingLinks.withWidgetUid(r.url, linkId(uid)))
    }

    /**
     * A tap on [listing], whoever handles it: reports a refused link, counts the click (a
     * local card's for its file, any other for the feed) and sends `click` or the dealer
     * rule's click event. Returns the URL to open, or null for a listing with nothing to open.
     */
    fun tap(listing: SellwildListing): String? {
        // Pure string work over parsed values: it does not throw.
        val r = resolve(listing)
        cardDrawn(listing)
        for ((code, msg) in r.failures) logFeedWarning(code, SellwildFailureComponent.LISTINGS, msg)
        val offsite = SellwildListingLinks.isOffsite(r.url)
        val local = load.localTagOf(listing)
        if (local != null) exposure.noteLocalClick(local.kind, local.file, offsite) else exposure.noteFeedClick(offsite)
        sink?.send(SellwildFeedEvents.click(listing, config.slug, partnerCode, load.tag, linkRules))
        return r.url.takeIf { listing.canOpen(linkRules) }
    }

    /**
     * The app went to the background, or the feed left the screen: sends the `feedView` if the
     * reader has seen or tapped anything. Else it waits, also when there is a pf_cr or pf_lr to
     * say: a reader who comes back can still count, and there is one feedView per load.
     */
    fun leave() {
        if (exposure.hasCounts) finish()
    }

    /** The load is over (a new one replaces it, or the feed is destroyed): sends its `feedView`, once. */
    @Synchronized fun finish() {
        if (feedViewSent) return
        val feedView = SellwildFeedEvents.feedView(exposure, partnerCode) ?: return
        feedViewSent = true
        sink?.send(feedView)
    }

    /** How a card draws [listing]. */
    fun look(listing: SellwildListing): SellwildCardLook {
        val place = listing.locationText?.let { it.trim().ifEmpty { null } }
        val car = load.localTagOf(listing)?.kind == SellwildLocalKind.CARS && place != null
        val carLook = car || (load.hasCarLanes && load.sliceOf(listing) != null)
        return SellwildCardLook(carLook, if (carLook) place else null)
    }
}

// The sink is the SDK's events queue, which only enqueues: nothing here throws
// (FAILURES.md 1: no silent catch).
private fun SellwildEventSink.send(e: SellwildFeedEvent?) {
    if (e != null) send(e.event, null, e.label, e.attributes)
}
