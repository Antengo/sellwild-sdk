// SellwildBoltive.swift — Boltive ad-quality monitoring for rendered banners.
//
// Boltive watches the creative WKWebView inside a rendered banner and blanks a
// creative it flags as malicious/offensive, then calls us back. It runs AFTER
// render (it does not filter bids before the auction), so every render we
// skip is unmonitored. The policy below decides which renders get a monitor.
//
// Remote config (all default OFF / unlimited):
//   MOBILE_BOLTIVE_ENABLED          bool — master switch (default false)
//   MOBILE_BOLTIVE_ENABLED_IOS      bool or "on"/"off" — platform override; off
//                                   is a hard kill, on turns it on everywhere on
//                                   iOS. Blank (the CMS select's default) = unset
//   MOBILE_BOLTIVE_ENABLED_BY_ZONE  {zoneId: bool} — per-zone opt-in when the
//                                   global switch is off
//   MOBILE_BOLTIVE_CLIENT_ID        string — Boltive client id; empty ⇒ off
//   MOBILE_BOLTIVE_SAMPLE_RATE      0–1 — share of renders monitored (default 1)
//   MOBILE_BOLTIVE_MAX_PER_SESSION  int — monitored renders per app launch
//                                   (0/absent = unlimited)
//   MOBILE_BOLTIVE_MAX_PER_SLOT     int — monitored renders per ad view
//                                   (0/absent = unlimited)
//
// On a block, SellwildAdView hides the paid creative, shows the house backdrop,
// emits `adBlocked`, and re-auctions if the refresh cap has budget.

import UIKit
#if canImport(Boltive)
import Boltive
#endif

enum SellwildBoltive {

    /// Resolved settings for one placement. `nil` from `policy` means off.
    struct Policy: Equatable {
        let clientId: String
        let sampleRate: Double
        let maxPerSession: Int
        let maxPerSlot: Int
    }

    /// Which ad server rendered the creative; maps to Boltive's ad network.
    enum Network: Equatable {
        case gam
        case prebid
    }

    /// Whether Boltive is enabled for this placement. See the file header for
    /// the key precedence.
    static func isEnabled(remoteValues: [String: Any]?, zoneId: String?) -> Bool {
        if let platform = remoteValues?["MOBILE_BOLTIVE_ENABLED_IOS"], !isBlank(platform) {
            return truthy(platform)
        }
        if truthy(remoteValues?["MOBILE_BOLTIVE_ENABLED"]) { return true }
        if let zoneId,
           let byZone = remoteValues?["MOBILE_BOLTIVE_ENABLED_BY_ZONE"] as? [String: Any],
           let perZone = byZone[zoneId] {
            return truthy(perZone)
        }
        return false
    }

    /// The monitoring policy for this placement, or `nil` when Boltive is off
    /// (disabled, or no client id).
    static func policy(remoteValues: [String: Any]?, zoneId: String?) -> Policy? {
        guard isEnabled(remoteValues: remoteValues, zoneId: zoneId) else { return nil }
        guard let clientId = (remoteValues?["MOBILE_BOLTIVE_CLIENT_ID"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !clientId.isEmpty else { return nil }
        let rate = number(remoteValues?["MOBILE_BOLTIVE_SAMPLE_RATE"]) ?? 1
        return Policy(
            clientId: clientId,
            sampleRate: min(max(rate, 0), 1),
            maxPerSession: cap(remoteValues?["MOBILE_BOLTIVE_MAX_PER_SESSION"]),
            maxPerSlot: cap(remoteValues?["MOBILE_BOLTIVE_MAX_PER_SLOT"])
        )
    }

    /// Whether this render gets a monitor. Caps are checked before the sample
    /// roll; `roll` is in [0, 1).
    static func shouldMonitor(policy: Policy, slotCount: Int, sessionCount: Int, roll: Double) -> Bool {
        if policy.maxPerSlot > 0, slotCount >= policy.maxPerSlot { return false }
        if policy.maxPerSession > 0, sessionCount >= policy.maxPerSession { return false }
        return roll < policy.sampleRate
    }

    /// Monitored renders this app launch (main thread only).
    static var sessionCount = 0

    private static func truthy(_ v: Any?) -> Bool {
        switch v {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["1", "true", "yes", "on"].contains(s.lowercased())
        default: return false
        }
    }

    private static func isBlank(_ v: Any) -> Bool {
        (v as? String)?.trimmingCharacters(in: .whitespaces).isEmpty ?? false
    }

    /// A cap from a remote value; 0 (no cap) when it is unset or not a number.
    private static func cap(_ v: Any?) -> Int {
        max(number(v).flatMap(SellwildNumber.clampedInt) ?? 0, 0)
    }

    /// A finite number, or one as text.
    private static func number(_ v: Any?) -> Double? {
        let n: Double?
        switch v {
        case let number as NSNumber: n = number.doubleValue
        case let s as String: n = Double(s)
        default: n = nil
        }
        return n.flatMap { $0.isFinite ? $0 : nil }
    }
}

/// One Boltive monitor for one render. The live one wraps Boltive's
/// `BoltiveMonitor`, which stops monitoring when it is released.
protocol SellwildBoltiveSession: AnyObject {
    /// `BoltiveMonitor.capture`: watch the creative inside `bannerView`;
    /// `adBlocked` runs (on any thread) when Boltive blanks it.
    func capture(bannerView: UIView, tag: SellwildBoltiveController.Tag, adBlocked: @escaping (UIView) -> Void)
}

#if canImport(Boltive)
/// The real monitor: one call each into Boltive.
final class SellwildLiveBoltiveSession: SellwildBoltiveSession {
    private let monitor: BoltiveMonitor

    init(clientId: String, network: SellwildBoltive.Network) {
        let adNetwork: BoltiveAdNetwork = network == .gam
            ? .GoogleAdManager
            : .customAdNetwork(adNetworkName: "Prebid")
        monitor = BoltiveMonitor(configuration: BoltiveConfiguration(clientId: clientId, adNetwork: adNetwork))
    }

    func capture(bannerView: UIView, tag: SellwildBoltiveController.Tag, adBlocked: @escaping (UIView) -> Void) {
        let details = BoltiveTagDetails(
            adUnitId: tag.adUnitId,
            advertiserId: tag.advertiserId,
            campaignId: tag.campaignId,
            creativeId: tag.creativeId,
            sspRefreshCode: tag.sspRefreshCode
        )
        monitor.capture(bannerView: bannerView, tagDetails: details, adBlocked: adBlocked)
    }
}
#endif

/// Per-ad-view Boltive monitor. Created once per `SellwildAdView`; holds at most
/// one live monitor. Each monitored render gets a fresh monitor and the
/// previous one is dropped first: a monitor keeps watching the creative WebView
/// it captured, which a refresh tears down. A render that isn't monitored drops
/// it too, so a sampled-out render costs nothing. Main thread only.
final class SellwildBoltiveController {

    /// Details Boltive attaches to a block report.
    struct Tag {
        var adUnitId: String?
        var advertiserId: String?
        var creativeId: String?
        var campaignId: String?
        var sspRefreshCode: String?
    }

    /// Makes the monitor for one render, or nil where Boltive is not linked
    /// (macOS). Tests replace it.
    static var makeSession: (_ clientId: String, _ network: SellwildBoltive.Network) -> SellwildBoltiveSession? =
        liveSession

    static let liveSession: (String, SellwildBoltive.Network) -> SellwildBoltiveSession? = { clientId, network in
        #if canImport(Boltive)
        return SellwildLiveBoltiveSession(clientId: clientId, network: network)
        #else
        return nil
        #endif
    }

    /// Monitored renders for this ad view.
    private(set) var slotCount = 0

    /// Monitors created by this controller (for tests).
    private(set) var monitorsCreated = 0

    private var monitor: SellwildBoltiveSession?

    /// Decide whether to monitor this render and, if so, capture `bannerView`.
    /// `onBlocked` runs on the main thread with `bannerView` when it's blocked.
    /// Returns whether a monitor was attached.
    @discardableResult
    // swiftlint:disable:next function_parameter_count
    func renderDidSucceed( // Boltive's own inputs plus the test seams roll and onBlocked (1.8.1 API).
        bannerView: UIView,
        network: SellwildBoltive.Network,
        remoteValues: [String: Any]?,
        zoneId: String?,
        tag: Tag,
        roll: Double = Double.random(in: 0..<1),
        onBlocked: @escaping (UIView) -> Void
    ) -> Bool {
        // End the previous render's monitor before deciding on this one.
        stop()
        guard let policy = SellwildBoltive.policy(remoteValues: remoteValues, zoneId: zoneId),
              SellwildBoltive.shouldMonitor(
                policy: policy,
                slotCount: slotCount,
                sessionCount: SellwildBoltive.sessionCount,
                roll: roll
              ),
              let session = Self.makeSession(policy.clientId, network) else {
            return false
        }
        monitor = session
        monitorsCreated += 1
        // Report the view we captured, not whatever subview Boltive hands back,
        // so the ad view can match it against its current banner.
        session.capture(bannerView: bannerView, tag: tag) { [weak bannerView] _ in
            let deliver = { if let bannerView { onBlocked(bannerView) } }
            if Thread.isMainThread {
                deliver()
            } else {
                DispatchQueue.main.async(execute: deliver)
            }
        }
        slotCount += 1
        SellwildBoltive.sessionCount += 1
        let launchCount = SellwildBoltive.sessionCount
        SellwildLog.debug("[SellwildBoltive] zone \(zoneId ?? "?"), \(network), slot #\(slotCount), #\(launchCount)")
        return true
    }

    /// Drop the live monitor (if any). Boltive stops monitoring on deinit.
    func stop() {
        monitor = nil
    }
}
