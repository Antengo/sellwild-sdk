// SellwildAdSizes.swift — multi-size banner support.
//
// A placement can request more than one banner size in a single auction/imp so
// demand falls back to a smaller size when the primary doesn't fill (e.g. no
// 300x250 → take 320x50). Sizes are remote-config driven, per-zone, so they're
// tuned from the CDN with no app release:
//   - Global:   BANNER_SIZES           (["300x250","320x50"] or [[300,250],[320,50]])
//   - Per-zone: BANNER_SIZES_BY_ZONE   ({ "<zoneId>": ["300x250","320x50"] })
//   - Tablets:  BANNER_SIZES_TABLET, same shape as BANNER_SIZES. On a tablet
//     (iPad) it replaces both keys above when set; otherwise the normal keys
//     apply. Lets bigger sizes (e.g. 300x600) go to iPads only, since a phone
//     would reserve the space.
//
// The primary size (the `AdSize` the host passes to SellwildAdView) is always
// included and always first; remote entries are additional. Applied to all
// three stacks (.both / .gamOnly / .prebidOnly).
//
// PARSING is pure and verifiable here. The per-stack APPLY helpers touch the
// GAM SDK (solid) and the shaded Prebid fork (verify-on-build) — this is the
// single place to confirm the fork's multi-size API, mirroring SellwildVideo /
// SellwildNative.

import Foundation
import UIKit
import GoogleMobileAds
import SellwildPrebidSDK

enum SellwildAdSizes {

    /// Ordered, de-duplicated size set for a placement: `primary` first, then any
    /// remote `BANNER_SIZES` / `BANNER_SIZES_BY_ZONE` entries (per-zone overrides
    /// global). On a tablet, `BANNER_SIZES_TABLET` wins when set. Returns
    /// `[primary]` when nothing is configured.
    static func resolve(remoteValues: [String: Any]?, zoneId: String?, primary: CGSize,
                        isTablet: Bool = false) -> [CGSize] {
        var seen = Set<String>()
        var out: [CGSize] = []
        func add(_ s: CGSize) {
            guard s.width > 0, s.height > 0 else { return }
            let key = "\(Int(s.width))x\(Int(s.height))"
            if seen.insert(key).inserted { out.append(s) }
        }
        add(primary)

        func value(_ key: String) -> Any? {
            guard let v = remoteValues?[key], !(v is NSNull) else { return nil }
            return v
        }
        let raw: Any?
        if isTablet, let tablet = value("BANNER_SIZES_TABLET") {
            raw = tablet
        } else if let zoneId,
                  let byZone = value("BANNER_SIZES_BY_ZONE") as? [String: Any],
                  let perZone = byZone[zoneId], !(perZone is NSNull) {
            raw = perZone
        } else {
            raw = value("BANNER_SIZES")
        }
        parseList(raw).forEach(add)
        return out
    }

    /// Whether this device gets the tablet size keys: an iPad, the same test
    /// that sends `devicetype` 5 to Prebid (`SellwildPrebidMobile.deviceType`).
    static var isTabletDevice: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    /// The smallest box that contains every size in the set — `max(width) ×
    /// max(height)`. Used to reserve a slot that fits the widest/tallest
    /// creative the auction may return, so a fallback never clips (including on
    /// the prebidOnly path, where the winning creative size isn't surfaced).
    static func boundingSize(_ sizes: [CGSize]) -> CGSize {
        CGSize(
            width: sizes.map { $0.width }.max() ?? 0,
            height: sizes.map { $0.height }.max() ?? 0
        )
    }

    /// The size to report for a rendered creative. The prebidOnly render
    /// callback reports the winning bid's `w`/`h`, which is 0×0 when a bidder
    /// omits them, so fall back to the placement's primary size (Android does
    /// the same). Without this a host that resizes its slot from
    /// `didRenderWithSize` collapses it to nothing.
    static func renderedSize(reported: CGSize, primary: CGSize) -> CGSize {
        reported.width > 0 && reported.height > 0 ? reported : primary
    }

    /// The size a feed ad row should give its slot after a render: the
    /// reported creative size, or the current slot size when the report is
    /// empty (0×0 or negative), so a bad report never collapses the row.
    /// `SellwildFeedView`'s ad rows call this from `didRenderWithSize`.
    static func feedSlotSize(rendered: CGSize, current: CGSize) -> CGSize {
        rendered.width > 0 && rendered.height > 0 ? rendered : current
    }

    // MARK: Apply (per stack)

    /// GAM multi-size: primary `adSize` + `validAdSizes` for the rest. Solid GMA
    /// API — this is what delivers fallback fill on the .both / .gamOnly paths.
    static func applyGAM(_ sizes: [CGSize], to banner: AdManagerBannerView) {
        guard let primary = sizes.first else { return }
        banner.adSize = adSizeFor(cgSize: primary)
        guard sizes.count > 1 else { return }
        // GMA 12.x renamed `NSValueFromGADAdSize(_:)` to `nsValue(for:)`.
        banner.validAdSizes = sizes.map { nsValue(for: adSizeFor(cgSize: $0)) }
    }

    /// Attach additional sizes to a transactional Prebid `BannerAdUnit` (the
    /// .both bid). Primary is set at construction; this adds the rest.
    ///
    /// Shaded fork exposes `addAdditionalSize(sizes: [CGSize])` on
    /// `BannerAdUnit` (Prebid Mobile 3.x).
    static func applyPrebid(_ sizes: [CGSize], to unit: BannerAdUnit) {
        let extras = Array(sizes.dropFirst())
        guard !extras.isEmpty else { return }
        unit.addAdditionalSize(sizes: extras)
    }

    /// Attach additional sizes to the rendering `BannerView` (.prebidOnly).
    ///
    /// The shaded rendering `BannerView` exposes `additionalSizes: [CGSize]?`
    /// as a settable property (see BannerView.swift). Primary is set at
    /// construction via `adSize:`; this appends the rest.
    static func applyRendering(_ sizes: [CGSize], to banner: SellwildPrebidSDK.BannerView) {
        let extras = Array(sizes.dropFirst())
        guard !extras.isEmpty else { return }
        banner.additionalSizes = extras
    }

    // MARK: Parsing (pure)

    private static func parseList(_ raw: Any?) -> [CGSize] {
        switch raw {
        case let arr as [Any]:
            return arr.compactMap(parseOne)
        case let s as String:
            // A JSON string (["300x250", ...]) or a single "300x250".
            if let data = s.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                return arr.compactMap(parseOne)
            }
            return [parseOne(s)].compactMap { $0 }
        default:
            return []
        }
    }

    private static func parseOne(_ e: Any) -> CGSize? {
        if let s = e as? String {
            let parts = s.lowercased().split(separator: "x").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2 else { return nil }
            return CGSize(width: parts[0], height: parts[1])
        }
        if let pair = e as? [Any], pair.count == 2 {
            let nums = pair.compactMap { v -> Double? in
                if let d = v as? Double { return d }
                if let i = v as? Int { return Double(i) }
                if let n = v as? NSNumber { return n.doubleValue }
                if let str = v as? String { return Double(str) }
                return nil
            }
            guard nums.count == 2 else { return nil }
            return CGSize(width: nums[0], height: nums[1])
        }
        return nil
    }
}
