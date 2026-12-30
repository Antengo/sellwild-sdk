import UIKit

// SellwildAdView's native path (.prebidOnly + NATIVE_ENABLED): Prebid fetches
// the demand and our own template draws the assets.
extension SellwildAdView {

    func loadPrebidNative() {
        guard let configId = zoneId, !configId.isEmpty else {
            reportZoneMissing(stack: "native", severity: .error, message: "native needs a zone id; no ad is loaded")
            delegate?.sellwildAdView?(self, didFailWithError: SellwildAdError.missingZoneIdForPrebidOnly)
            return
        }
        // Cold-start guard (mirrors loadPrebidOnly): native fetchDemand can race
        // Prebid init, and native is one-shot (no auto-refresh/retry) — a premature
        // no-fill strands the slot on house/blank for its lifetime. Wait briefly
        // for readiness, then load regardless once the wait budget is spent.
        guard proceedAfterColdStart(retry: { $0.loadPrebidNative() }) else { return }
        let native = ensureNativeAdView(configId: configId)
        noteAdRequest(.load)
        native.load()
    }

    private func ensureNativeAdView(configId: String) -> SellwildNativeAdView {
        // Tear down banner render paths if we previously rendered one.
        _ = removeGAMBanner()
        _ = removePrebidBanner()
        // Native assets render in our own views — nothing for Boltive to watch.
        boltive.stop()
        if let existing = nativeAdView { return existing }

        let cap = SellwildNative.maxHeight(
            remoteValues: config.remoteValues,
            zoneId: zoneId,
            fallback: adSize.cgSize.height
        )
        let v = SellwildNativeAdView(config: config, zoneId: configId, maxHeight: cap)
        v.translatesAutoresizingMaskIntoConstraints = false
        v.onLoaded = { [weak self] in self?.nativeDidLoad(height: cap) }
        v.onClick = { [weak self] in self?.nativeWasClicked() }
        // Native no-fill is not a failure (FAILURES.md 4.3); the native view
        // reports a failed auction or a bid it could not create, so nothing
        // is logged again here (log once).
        v.onFailed = { [weak self] error in self?.nativeDidFail(error) }
        nativeAdView = v
        // Pin top/leading/trailing, but bottom is `<=` so the native view can
        // render shorter than the slot (under its own height cap) without
        // fighting the cap constraint.
        addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: topAnchor),
            v.leadingAnchor.constraint(equalTo: leadingAnchor),
            v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor)
        ])
        return v
    }

    private func nativeDidLoad(height: CGFloat) {
        // Native filled — hide the house backdrop so it can't show through the
        // transparent native template (otherwise: two overlapping ads).
        houseView?.isHidden = true
        applyAudioGuard()
        delegate?.sellwildAdViewDidLoad?(self)
        // Native fills to the (capped) height; report it so the host slot
        // resizes to the template rather than clipping.
        delegate?.sellwildAdView?(self, didRenderWithSize: CGSize(width: adSize.cgSize.width, height: height))
        delegate?.sellwildAdView?(self, didReceiveImpressionForZoneId: zoneLabel)
        emitAdRender()
    }

    private func nativeWasClicked() {
        delegate?.sellwildAdViewDidRecordClick?(self)
        environment.events.sendEvent(SellwildSurfaceEvents.adClick(zoneId: zoneId))
    }

    private func nativeDidFail(_ error: Error) {
        delegate?.sellwildAdView?(self, didFailWithError: error)
        emitAdError(error.localizedDescription)
        // Native no-fill — the house backdrop (installed in load()) is still
        // showing, so record it as a house impression, matching the banner
        // no-fill callbacks. No-op unless the house view is actually visible.
        recordHouseImpressionIfShowing()
    }
}
