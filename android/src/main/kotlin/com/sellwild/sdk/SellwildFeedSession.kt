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
) {
    /** The load as it is on screen: its first draw, then with the local files in ([mixIn]). */
    var load: SellwildFeedLoad = load
        private set

    /** The tag of the load's first draw: its feed-file cards keep it. */
    private val firstTag = load.tag

    val exposure = SellwildFeedExposure(load.tag, load.feedUrl).also { it.noteReads(load) }

    /** The app config's link rules (spec 5): read once per load. */
    val linkRules = SellwildLinkRules.of(config.remoteJson)
    private var feedViewSent = false

    /**
     * The same load with its slices, sports and cars in (spec 8.3). What was counted so far
     * stays, so the load still has one feedView. A slice is credited from its first card the
     * reader sees or taps ([tagFor]): it may have none on screen, or none at all.
     */
    fun mixIn(whole: SellwildFeedLoad) {
        load = whole
        exposure.noteReads(whole)
    }

    /**
     * The feed [listing]'s card belongs to, which its click and link name (iOS `tag(of:)`): a
     * slice's card the slices, a feed-file card the first draw. A local card has no feed of its
     * own: the one seen so far.
     */
    private fun tagFor(listing: SellwildListing): SellwildFeedTag? = when {
        load.localTagOf(listing) != null -> exposure.tag
        load.sliceOf(listing) != null -> load.tag
        else -> firstTag
    }

    /** A card drew [listing]: its local file is counted. */
    fun cardDrawn(listing: SellwildListing) {
        load.localTagOf(listing)?.let { exposure.noteLocalDrawn(it.kind, it.file) }
    }

    /**
     * A card of [listing] became viewable: the feed is seen, a local card counts, and its
     * slice moves the reader on.
     */
    fun cardViewable(listing: SellwildListing) {
        // In-memory counts; the step store reports its own storage failures.
        exposure.noteFeedSeen()
        if (load.sliceOf(listing) != null) exposure.tag = tagFor(listing)
        load.localTagOf(listing)?.let { exposure.noteLocalSeen(it.kind, it.file, listing.id) }
        load.stepFileOf(listing)?.let { steps.noteSeen(it) }
    }

    /** The URL a tap on [listing] opens: the web's listing link, with the reader id on sellwild.com links. */
    fun urlFor(listing: SellwildListing): String = resolve(listing).url

    private fun resolve(listing: SellwildListing): SellwildListingLinks.Resolved {
        val r = SellwildListingLinks.listingUrl(
            SellwildListingLinks.inputOf(listing),
            tagFor(listing),
            config.partnerCode,
            config.bhTag,
            linkRules,
        )
        return r.copy(url = SellwildListingLinks.withWidgetUid(r.url, uid))
    }

    /**
     * A tap on [listing]: reports a refused link, counts the click (a local
     * card's for its file, any other for the feed) and sends `click` or the
     * dealer rule's click event. Returns the URL to open.
     */
    fun tap(listing: SellwildListing): String {
        // Pure string work over parsed values: it does not throw.
        val r = resolve(listing)
        val tag = tagFor(listing)
        if (load.sliceOf(listing) != null) exposure.tag = tag
        for ((code, msg) in r.failures) logFeedWarning(code, SellwildFailureComponent.LISTINGS, msg)
        val offsite = SellwildListingLinks.isOffsite(r.url)
        val local = load.localTagOf(listing)
        if (local != null) exposure.noteLocalClick(local.kind, local.file, offsite) else exposure.noteFeedClick(offsite)
        sink?.send(SellwildFeedEvents.click(listing, config.slug, config.partnerCode, tag, linkRules))
        return r.url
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
        val feedView = SellwildFeedEvents.feedView(exposure, config.partnerCode) ?: return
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

private fun SellwildFeedExposure.noteReads(load: SellwildFeedLoad) {
    for ((kind, why) in load.sliceReads) noteSliceRead(kind, why)
}

// The sink is the SDK's events queue, which only enqueues: nothing here throws
// (FAILURES.md 1: no silent catch).
private fun SellwildEventSink.send(e: SellwildFeedEvent?) {
    if (e != null) send(e.event, null, e.label, e.attributes)
}
