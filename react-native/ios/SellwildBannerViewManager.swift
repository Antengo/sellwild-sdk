import Foundation
import React
import SellwildSDK
import UIKit

/// Bridges the JS `<SellwildBanner>` component to the native
/// `SellwildAdView` (Prebid Mobile + AdManagerBannerView). Mirrors the
/// Android `SellwildBannerViewManager` shape.
///
/// Props (set from JS):
///   - config: object — the resolved SellwildConfig (from configure()).
///       Only the fields the native ad path reads are required.
///   - size: string — "320x50", "300x250", "728x90", "300x600", "160x600".
///   - zoneId: string — Sellwild zone tag, e.g. "43".
///
/// Events emitted to JS:
///   - onAdLoaded
///   - onAdImpression { zoneId }
///   - onAdClicked
///   - onAdFailed { message }
@objc(SellwildBannerViewManager)
public final class SellwildBannerViewManager: RCTViewManager {

    public override static func requiresMainQueueSetup() -> Bool { true }

    public override func view() -> UIView! {
        return SellwildBannerHostView()
    }
}

/// The actual UIView that hosts a `SellwildAdView`. We can't construct
/// `SellwildAdView` until all three required props (config / size /
/// zoneId) have arrived, so we cache them and apply once on
/// `didSetProps:`.
final class SellwildBannerHostView: UIView, SellwildAdViewDelegate {

    // MARK: RN-set props

    @objc var config: NSDictionary? { didSet { needsApply = true } }
    @objc var size: NSString? { didSet { needsApply = true } }
    @objc var zoneId: NSString? { didSet { needsApply = true } }
    /// Resolved ad stack ('both' | 'gamOnly' | 'prebidOnly'), computed in JS.
    /// Applied as the native override so RN is driven deterministically by JS.
    @objc var adStack: NSString? { didSet { needsApply = true } }

    // MARK: RN events

    @objc var onAdLoaded: RCTDirectEventBlock?
    @objc var onAdImpression: RCTDirectEventBlock?
    /// A house ad backfilled an empty slot (no-fill). Not a paid impression.
    @objc var onHouseAdImpression: RCTDirectEventBlock?
    @objc var onAdClicked: RCTDirectEventBlock?
    @objc var onAdFailed: RCTDirectEventBlock?
    /// Emitted with the rendered creative size so JS can resize the slot.
    @objc var onAdResize: RCTDirectEventBlock?
    /// Boltive blocked the rendered creative (MOBILE_BOLTIVE_ENABLED only).
    @objc var onAdBlocked: RCTDirectEventBlock?

    // MARK: Internals

    private var adView: SellwildAdView?
    private var lastAppliedKey: String?
    /// Last applied `config` map, compared by value (`isEqual:` ⇒
    /// `isEqualToDictionary:`, deep). NOT `NSDictionary.hash` — that is
    /// just the entry count, so a partnerCode / slug / geo / remote change
    /// with the same key count would be silently ignored.
    private var lastAppliedConfig: NSDictionary?
    private var needsApply: Bool = false

    override init(frame: CGRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not used") }

    // RN calls didSetProps once per JS render after all @objc setters
    // have run, which lets us batch setup() + load() into a single
    // native call instead of firing one per prop change.
    override func didSetProps(_ changedProps: [String]) {
        guard needsApply else { return }
        needsApply = false
        applyIfReady()
    }

    private func applyIfReady() {
        guard
            let cfgMap = config,
            let sizeStr = size as String?,
            let zid = zoneId as String?,
            let adSize = AdSize(rawValue: sizeStr)
        else { return }

        // Skip if the props identity hasn't changed since last apply —
        // refresh of the rendered ad is driven by the SDK's internal
        // timer, not by JS re-renders.
        let stackStr = (adStack as String?) ?? ""
        let key = Self.placementKey(size: sizeStr, zoneId: zid, adStack: stackStr, config: cfgMap)
        let samePlacement = lastAppliedKey == key
        if samePlacement, lastAppliedConfig?.isEqual(cfgMap) == true { return }
        lastAppliedKey = key
        lastAppliedConfig = cfgMap.copy() as? NSDictionary

        let sellwildConfig = Self.configFromMap(cfgMap)

        // Same placement (partner, slug, zone, size, ad stack) and only other
        // settings changed, such as the reader's location arriving: keep the
        // view and the ad it shows. The new settings apply from its next
        // request. Rebuilding here threw the ad away and ran a new auction.
        if samePlacement, let existing = adView {
            existing.config = sellwildConfig
            SellwildPrebidMobile.bootstrap(with: sellwildConfig)
            return
        }

        // Tear down any previous ad view; SellwildAdView itself does not
        // support adUnitId reassignment after load.
        adView?.removeFromSuperview()

        let view = SellwildAdView(config: sellwildConfig, adSize: adSize, zoneId: zid)
        view.adStackOverride = (adStack as String?).flatMap { SellwildAdStack.parse($0) }
        view.delegate = self
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        // Fill the RN-sized host rather than hard-pinning to the primary size —
        // the host's dimensions are driven by JS style, which the JS component
        // updates from the onAdResize event so the slot tracks the actual
        // rendered creative (multi-size fallback, video, capped native).
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        adView = view
        view.load()
    }

    // MARK: SellwildAdViewDelegate

    func sellwildAdViewDidLoad(_ adView: SellwildAdView) {
        onAdLoaded?([:])
    }

    func sellwildAdView(_ adView: SellwildAdView, didReceiveImpressionForZoneId zoneId: String) {
        onAdImpression?(["zoneId": zoneId])
    }

    func sellwildAdView(_ adView: SellwildAdView, didRecordHouseImpressionForZoneId zoneId: String) {
        onHouseAdImpression?(["zoneId": zoneId])
    }

    func sellwildAdViewDidRecordClick(_ adView: SellwildAdView) {
        onAdClicked?([:])
    }

    func sellwildAdView(_ adView: SellwildAdView, didFailWithError error: Error) {
        onAdFailed?(["message": error.localizedDescription])
    }

    func sellwildAdView(_ adView: SellwildAdView, didBlockAdForZoneId zoneId: String) {
        onAdBlocked?(["zoneId": zoneId])
    }

    func sellwildAdView(_ adView: SellwildAdView, didRenderWithSize size: CGSize) {
        onAdResize?(["width": size.width, "height": size.height])
    }

    /// What makes this banner a different placement, so the ad view has to be
    /// built again: partner, slug, zone, size and ad stack.
    static func placementKey(size: String, zoneId: String, adStack: String, config: NSDictionary) -> String {
        let partner = (config["partnerCode"] as? String) ?? ""
        let slug = (config["slug"] as? String)
            ?? ((config["remote"] as? [String: Any])?["SLUG"] as? String)
            ?? ""
        return "\(size)|\(zoneId)|\(adStack)|\(partner)|\(slug)"
    }

    // MARK: Config marshalling

    /// Build a minimal SellwildConfig from a JS dictionary. Only the
    /// fields the native banner path actually reads are mapped; the
    /// rest get the data class defaults. The raw CDN JSON (if present
    /// under `remote`) is preserved as `remoteJSON` for passthrough.
    static func configFromMap(_ map: NSDictionary) -> SellwildConfig {
        let partnerCode = (map["partnerCode"] as? String) ?? ""

        var cfg = SellwildConfig(partnerCode: partnerCode)

        if let v = map["appBundleId"] as? String { cfg.appBundleId = v }
        if let v = map["appStoreUrl"] as? String { cfg.appStoreUrl = v }
        if let geoMap = map["geo"] as? [String: Any] { cfg.geo = SellwildGeo(bridged: geoMap) }
        if let v = map["gamTag"] as? String { cfg.gamTag = v }
        if let v = map["debug"] as? Bool { cfg.debug = v }
        if let v = map["pbsDebug"] as? Bool { cfg.pbsDebug = v }
        if let v = map["adRefreshMax"] as? Int { cfg.adRefreshMax = v }
        if let v = map["adRefreshMaxMobile"] as? Int { cfg.adRefreshMaxMobile = v }

        // JS bridge passes ms; iOS API is seconds (TimeInterval).
        if let v = map["adRefreshIntervalMs"] as? NSNumber {
            cfg.adRefreshInterval = v.doubleValue / 1000.0
        }

        // Settings the JS payload has no field for are read from the raw CDN
        // payload with the SDK's own decoder, as the feed bridge does. Without
        // them the banner used the built-in defaults whatever the remote
        // config said.
        if let remote = map["remote"] as? [String: Any] {
            let fromRemote = SellwildSDK.apply(remote, to: SellwildConfig(partnerCode: partnerCode))
            cfg.maxFailedAuctions = fromRemote.maxFailedAuctions
            cfg.iabCats = fromRemote.iabCats
        }

        if let prebid = map["prebidServer"] as? NSDictionary,
           let accountId = prebid["accountId"] as? String,
           let endpoint = prebid["endpoint"] as? String {
            let bidders = (prebid["bidders"] as? [String]) ?? []
            let timeout = (prebid["timeout"] as? Int) ?? 1500
            cfg.prebidServer = PrebidServerConfig(
                accountId: accountId,
                endpoint: endpoint,
                bidders: bidders,
                timeout: timeout,
                syncEndpoint: prebid["syncEndpoint"] as? String
            )
        }

        if let gc = map["growthCode"] as? NSDictionary {
            cfg.growthCode = SellwildGrowthCodeConfig(
                enabled: gc["enabled"] as? Bool,
                partnerId: gc["partnerId"] as? String,
                endpoint: gc["endpoint"] as? String,
                syncUrl: gc["syncUrl"] as? String,
                sendMaid: gc["sendMaid"] as? Bool,
                ttlHours: gc["ttlHours"] as? Int
            )
        }

        if let ll = map["localizedListings"] as? NSDictionary {
            cfg.localizedListings = SellwildLocalizedListingsConfig(
                enabled: ll["enabled"] as? Bool,
                source: ll["source"] as? String,
                baseUrl: ll["baseUrl"] as? String,
                urlTemplate: ll["urlTemplate"] as? String,
                frequency: ll["frequency"] as? Int,
                forceState: ll["forceState"] as? String
            )
        }

        if let remote = map["remote"] as? NSDictionary,
           let data = try? JSONSerialization.data(withJSONObject: remote, options: []) {
            cfg.remoteJSON = data
        }

        return cfg
    }
}
