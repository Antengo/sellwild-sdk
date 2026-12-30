package com.sellwild.sdk

import android.view.View
import android.widget.FrameLayout
import com.sellwild.sdk.core.AdDecisions

/**
 * The house ad behind one ad [slot]'s paid creative. It shows through only when the slot is
 * empty (a no-fill, or the transient PREBID_ONLY refresh gap). Main thread only.
 */
internal class SellwildHouseBackdrop(
    private val slot: FrameLayout,
    private val config: () -> SellwildConfig,
    private val zoneId: () -> String?,
) {
    private var view: SellwildHouseAdView? = null

    /** The listing the backdrop shows; null for the CMS house image. */
    var listingId: String? = null
        private set

    val isShowing: Boolean get() = view?.visibility == View.VISIBLE

    /**
     * Create (once) and populate the backdrop for this slot. Content precedence: CMS house
     * image, then the [fallback] listing the feed supplied (MREC only), then nothing. Called
     * on every load(): the content is refreshed but the view is reused.
     */
    fun install(size: AdSize, fallback: SellwildListing?) {
        val config = config()
        when (
            val content = AdDecisions.house(
                enabled = SellwildHouseAd.isEnabled(config.remoteJson),
                image = SellwildHouseAd.resolve(config.remoteJson, zoneId(), size.width, size.height),
                listing = fallback,
                widthDp = size.width,
                heightDp = size.height,
            )
        ) {
            is AdDecisions.House.Image -> shown(size).apply {
                onTap = { SellwildHouseAdLink.open(slot.context, zoneId(), content.image.clickUrl) }
                showImage(content.image)
                listingId = null
            }
            is AdDecisions.House.Listing -> shown(size).apply {
                onTap = { openListing(content.listing) }
                showListing(content.listing, config)
                listingId = content.listing.id
            }
            else -> setVisible(false) // AdDecisions.House.None
        }
    }

    fun setVisible(visible: Boolean) {
        view?.visibility = if (visible) View.VISIBLE else View.GONE
    }

    /** The backdrop for a slot of [size], created once behind any paid creative, made visible. */
    private fun shown(size: AdSize): SellwildHouseAdView {
        val house = view ?: SellwildHouseAdView(slot.context).also {
            view = it
            slot.addView(it, 0) // behind any paid creative
        }
        house.slotSize = size
        house.visibility = View.VISIBLE
        return house
    }

    /** A tap on the house ad's listing: one event, as for a feed card, then its page. */
    private fun openListing(listing: SellwildListing) {
        val config = config()
        val queue = SellwildEventQueue.shared(slot.context)
        val rules = SellwildLinkRules.of(config.remoteJson)
        queue.track(SellwildFeedEvents.click(listing, config.slug, config.partnerCode, tag = null, rules = rules))
        val url = listing.tapUrl(config.partnerCode, config.bhTag, queue.uid, rules)
        SellwildHouseAdLink.open(slot.context, zoneId(), url)
    }
}
