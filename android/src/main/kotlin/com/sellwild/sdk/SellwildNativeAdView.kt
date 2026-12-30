// SellwildNativeAdView.kt — renders a Prebid native ad into a default template
// and wires impression / click tracking.
//
// Native, unlike banner/outstream, is not auto-rendered by the fork: Prebid
// fetches demand and hands back a PrebidNativeAd of raw assets (title, body,
// icon, main image, CTA, sponsoredBy). We lay them out here and call
// registerViewList(...) so the fork fires the impression / click trackers
// against our views.
//
// Hosted inside SellwildAdView when NATIVE_ENABLED resolves on a PREBID_ONLY
// placement — it reuses the same ad slot. The layout is a standard template:
// icon + title + sponsoredBy on top, main media in the middle, body + CTA at
// the bottom. Built programmatically to avoid an XML dependency.

package com.sellwild.sdk

import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import com.sellwild.prebid.NativeAdUnit
import com.sellwild.prebid.PrebidNativeAd
import com.sellwild.prebid.PrebidNativeAdEventListener
import com.sellwild.prebid.ResultCode
import com.sellwild.sdk.core.AdDecisions
import com.sellwild.sdk.core.Format
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.failures.SellwildLog

/** A won native ad: its assets, and the fork's impression and click tracking. */
internal interface NativeAdContent {
    val title: String?
    val description: String?
    val sponsoredBy: String?
    val callToAction: String?
    val iconUrl: String?
    val imageUrl: String?

    /** Registers [container] and its [clickables] with the fork's impression and click trackers. */
    fun register(container: View, clickables: List<View>, listener: PrebidNativeAdEventListener)
}

/**
 * The real [NativeAdContent] over the fork's PrebidNativeAd. Excluded from the coverage gate
 * (A10): only the fork's auction cache can create a PrebidNativeAd, and registerView starts
 * its trackers, which fire over the network.
 */
internal class PrebidNativeContent(private val ad: PrebidNativeAd) : NativeAdContent {
    override val title: String? get() = ad.title
    override val description: String? get() = ad.description
    override val sponsoredBy: String? get() = ad.sponsoredBy
    override val callToAction: String? get() = ad.callToAction
    override val iconUrl: String? get() = ad.iconUrl
    override val imageUrl: String? get() = ad.imageUrl

    override fun register(container: View, clickables: List<View>, listener: PrebidNativeAdEventListener) {
        ad.registerView(container, clickables, listener)
    }
}

class SellwildNativeAdView(
    context: Context,
    private val config: SellwildConfig,
    private val zoneId: String,
    private val maxHeightDp: Int,
) : FrameLayout(context) {

    // Forwarded to the hosting SellwildAdView's listener.
    var onLoaded: (() -> Unit)? = null
    var onImpression: (() -> Unit)? = null
    var onClick: (() -> Unit)? = null
    var onFailed: ((String) -> Unit)? = null

    // Strong reference: the fork's native ad must outlive fetchDemand or its
    // trackers / click handling are torn down.
    private var nativeAd: NativeAdContent? = null
    private var nativeAdUnit: NativeAdUnit? = null

    private val iconView: ImageView
    private val titleView: TextView
    private val sponsoredView: TextView
    private val mediaView: ImageView
    private val bodyView: TextView
    private val ctaButton: Button

    private val mainHandler = Handler(Looper.getMainLooper())
    private var destroyed = false

    init {
        iconView = ImageView(context).apply {
            scaleType = ImageView.ScaleType.FIT_CENTER
        }
        titleView = TextView(context).apply {
            textSize = 15f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            maxLines = 2
        }
        sponsoredView = TextView(context).apply {
            textSize = 11f
            setTextColor(Color.GRAY)
        }
        mediaView = ImageView(context).apply {
            scaleType = ImageView.ScaleType.CENTER_CROP
            setBackgroundColor(Color.parseColor("#EEEEEE"))
        }
        bodyView = TextView(context).apply {
            textSize = 13f
            maxLines = 3
        }
        ctaButton = Button(context).apply {
            isAllCaps = false
            setOnClickListener { onClick?.invoke() }
        }

        // Header: icon + (title / sponsored)
        val titleStack = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            addView(titleView)
            addView(sponsoredView)
        }
        val header = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(iconView, LinearLayout.LayoutParams(px(ICON_DP), px(ICON_DP)).apply { rightMargin = px(8) })
            addView(titleStack, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        }

        // Footer: body (grows) + CTA (hugs trailing)
        val footer = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(bodyView, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply { rightMargin = px(8) })
            addView(ctaButton, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        }

        // Fixed-height root = the hard cap; the media (height 0 + weight 1)
        // absorbs the leftover space, while header/footer stay WRAP_CONTENT so
        // title / sponsoredBy / body / CTA are never squeezed out.
        val root = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(px(8), px(8), px(8), px(8))
            addView(header, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
            addView(mediaView, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f).apply { topMargin = px(8); bottomMargin = px(8) })
            addView(footer, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        }
        addView(root, LayoutParams(LayoutParams.MATCH_PARENT, px(maxHeightDp)))
    }

    // MARK: Load

    /** Request native demand and, on a win, bind + register the assets. */
    fun load() {
        // Native may use a dedicated placement id (NATIVE_ZID*); resolve it with
        // the mobile-mirroring precedence, falling back to this slot's zoneId.
        val unit = SellwildNative.makeRequest(SellwildNative.resolveConfigId(config.remoteJson, zoneId))
        nativeAdUnit = unit
        // Pass a Bundle as the ad object so the fork writes the winning cache
        // id into `BUNDLE_KEY_CACHE_ID` (Util.saveCacheId Bundle path). We
        // then hand that id to `PrebidNativeAd.create(cacheId)`.
        val adBundle = Bundle()
        val network = SellwildPrebidMobile.network
        network.fetchNativeDemand(unit, adBundle) { resultCode ->
            onDemand(resultCode, adBundle.getString(NativeAdUnit.BUNDLE_KEY_CACHE_ID), network)
        }
    }

    /**
     * The native auction finished (on the fork's callback thread). No bids is a no-fill:
     * onFailed only, adError covers it. Any other failed result is reported once here
     * (ad.prebid_auction.invalid), and a win whose ad cannot be created as
     * ad.native_create.invalid.
     */
    private fun onDemand(resultCode: ResultCode, cacheId: String?, network: SellwildAdNetwork) {
        if (resultCode != ResultCode.SUCCESS) {
            SellwildLog.debug { "[native] no fill — zone $zoneId, result $resultCode" }
            SellwildPrebidMobile.reportAuction(resultCode, SellwildFailureComponent.NATIVE, zoneId)
            onFailed?.invoke("Native demand request returned no fill ($resultCode).")
            return
        }
        val ad = cacheId?.let { network.nativeAd(it) }
        if (ad == null) {
            SellwildFailures.log(
                code = SellwildFailureCode.AD_NATIVE_CREATE_INVALID,
                component = SellwildFailureComponent.NATIVE,
                severity = SellwildFailureSeverity.ERROR,
                message = if (cacheId == null) "native win without a cache id" else "native ad could not be created from the cache",
                zoneId = zoneId,
            )
            onFailed?.invoke("Native demand won but no PrebidNativeAd could be created.")
            return
        }
        mainHandler.post { bind(ad) }
    }

    // MARK: Bind

    private fun bind(ad: NativeAdContent) {
        nativeAd = ad

        titleView.text = ad.title
        bodyView.text = ad.description
        sponsoredView.text = Format.sponsored(ad.sponsoredBy)
        ctaButton.text = Format.callToAction(ad.callToAction)

        loadImage(ad.iconUrl, iconView, px(ICON_DP), px(ICON_DP))
        // At most the screen's width and the template's height.
        loadImage(ad.imageUrl, mediaView, resources.displayMetrics.widthPixels, px(maxHeightDp))

        // Register for impression / click tracking. Shaded fork uses
        // `registerView(container, clickableViews, listener)`.
        ad.register(this, listOf(ctaButton, titleView, mediaView), object : PrebidNativeAdEventListener {
            override fun onAdClicked() { onClick?.invoke() }
            override fun onAdImpression() { onImpression?.invoke() }

            // Expiry before an impression is lifecycle, not a failure: trace only.
            override fun onAdExpired() {
                SellwildLog.debug { "[native] ad expired — zone $zoneId" }
            }
        })

        onLoaded?.invoke()
    }

    // MARK: Image loading (dependency-free)

    private fun loadImage(urlString: String?, target: ImageView, widthPx: Int, heightPx: Int) {
        val url = urlString?.takeIf { it.isNotEmpty() } ?: return
        // Delegate to the vetted loader: http/https only (SellwildSafeUrl.imageUrl
        // rejects a bidder-supplied file:// asset URL — no local-file read) +
        // MAX_IMAGE_BYTES cap, decoding at the drawn size + disk/memory
        // cache, and it reports a failed image once. Guard the late main-thread
        // callback so a bitmap can't land on a destroyed view.
        SellwildHouseAd.loadImage(context, url, widthPx, heightPx) { bmp ->
            if (!destroyed && bmp != null) target.setImageBitmap(bmp)
        }
    }

    private fun px(dp: Int): Int = AdDecisions.px(dp, resources.displayMetrics.density)

    fun destroy() {
        // Native ad units are one-shot (no auto-refresh to stop); just release.
        // `destroyed` gates any late image callback from touching a dead view.
        destroyed = true
        nativeAd = null
        nativeAdUnit = null
    }

    private companion object {
        const val ICON_DP = 40
    }
}
