import AppTrackingTransparency
import Foundation

extension SellwildSession {

    /// `uid` for a link to sellwild.com, which carries it as `sw_wuid` so
    /// sellwild.com can match the visit. Nil when the user refused tracking:
    /// in Apple's prompt, by the device's own limits, or in the app's consent
    /// tool. Read again for each link.
    public var linkUid: String? {
        SellwildLinkID.isAllowed(tracking: SellwildLinkID.trackingStatus(), defaults: .standard) ? uid : nil
    }
}

/// Whether sellwild.com links may carry the install ID (spec/FEED-PARITY.md
/// section 5, rule 6).
enum SellwildLinkID {

    /// Apple's answer for this app. Tests replace it.
    static var trackingStatus: () -> ATTrackingManager.AuthorizationStatus = {
        ATTrackingManager.trackingAuthorizationStatus
    }

    static func isAllowed(tracking: ATTrackingManager.AuthorizationStatus, defaults: UserDefaults) -> Bool {
        // An app that never asked has no refusal: `.notDetermined` is one.
        guard tracking != .denied, tracking != .restricted else { return false }
        // The rule for the advertising ID in ad requests: purpose 1 (keep and
        // read data on the device) allowed, or not answered where GDPR does
        // not apply. The IAB's keys, as the consent tool writes them.
        switch defaults.string(forKey: "IABTCF_PurposeConsents")?.first {
        case "1": return true
        case nil: return defaults.string(forKey: "IABTCF_gdprApplies") != "1"
        default: return false
        }
    }
}
