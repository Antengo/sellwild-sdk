package com.sellwild.sdk

import android.content.Context
import android.view.View
import android.view.ViewGroup
import com.sellwild.sdk.core.AdDecisions
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.prebid.api.rendering.BannerView as PrebidBannerView
import com.sellwild.prebid.api.rendering.VideoView as PrebidVideoView

/**
 * Defense-in-depth against outstream audio, run on EVERY prebidOnly render regardless of
 * whether the zone requested video (a video creative can win either way):
 *  1. Placement validation — [PrebidBannerView.getBidResponse]'s `isVideo()` (type-checks
 *     `ext.prebid.type`, falls back to sniffing the raw `adm` for VAST) tells us whether the
 *     winning bid is ACTUALLY video regardless of what `imp.video` we requested. On a
 *     mismatch (video won a zone that never enabled video — a bidder/stored-imp ignoring the
 *     request), report it via analytics for visibility.
 *  2. Direct player enforcement — unlike iOS, the shaded fork exposes no client-side mute
 *     CONFIG on the rendering path (no `VideoControlsConfiguration` equivalent); the only
 *     enforcement point is [PrebidVideoView.mute], found by walking the banner's own child
 *     hierarchy (mirrors [SellwildAdAudioGuard]'s WebView walk). The request-side
 *     `AutoPlaySoundOff` playback-method signal ([SellwildVideo.outstreamParameters]) is
 *     advisory only — bidders can ignore it — so this call is the actual enforcement, not
 *     the request.
 */
internal object SellwildVideoGuard {

    fun apply(context: Context, banner: PrebidBannerView, remoteJson: String?, zoneId: String?) {
        if (!wonByVideo(banner, zoneId)) return
        val expectedVideo = SellwildVideo.isEnabled(remoteJson, zoneId)
        val check = AdDecisions.videoCheck(expectedVideo) { SellwildVideo.soundEnabled(remoteJson, zoneId) }
        if (check.mismatch) {
            // The existing event stays (A6); the failure is reported too.
            SellwildEventQueue.shared(context).track("placementMismatch", label = zoneId.orEmpty())
            report(
                SellwildFailureCode.AD_PLACEMENT_INVALID,
                zoneId,
                message = "a video creative won a banner-only zone",
            )
        }
        videoViews(banner).forEach { it.mute(check.mute) }
    }

    private fun wonByVideo(banner: PrebidBannerView, zoneId: String?): Boolean =
        try {
            banner.bidResponse?.isVideo() == true
        } catch (e: Throwable) {
            // Treated as not video, so mute enforcement is skipped for this render. Throwable,
            // as before this was reported: a fork built without isVideo() throws
            // NoSuchMethodError, which must not crash the host.
            report(SellwildFailureCode.AD_BID_INSPECT_EXCEPTION, zoneId, error = e)
            false
        }

    private fun report(code: String, zoneId: String?, message: String? = null, error: Throwable? = null) =
        SellwildFailures.log(
            code = code,
            component = SellwildFailureComponent.BANNER,
            severity = SellwildFailureSeverity.WARN,
            error = error,
            message = message,
            zoneId = zoneId,
        )

    /** Depth-first collect every [PrebidVideoView] in the subtree rooted at [root]. */
    private fun videoViews(root: View): List<PrebidVideoView> = when (root) {
        is PrebidVideoView -> listOf(root)
        is ViewGroup -> (0 until root.childCount).flatMap { videoViews(root.getChildAt(it)) }
        else -> emptyList()
    }
}
