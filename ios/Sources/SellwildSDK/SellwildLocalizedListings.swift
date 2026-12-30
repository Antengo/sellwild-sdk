// SellwildLocalizedListings.swift — geo-based secondary-listings on iOS.
//
// When enabled, the feed loads a SECOND listings cache keyed by the user's
// state and puts those listings into the primary feed at a configured
// frequency (every Nth place), each once, never in place of a feed listing
// (`SellwildStateSlices.insertShuffled`). This file holds config resolution,
// state resolution and URL templating. It performs no I/O — the feed loader
// (`SellwildFeedLoader`) fetches, and for the sports files reads their state
// slices first (`SellwildStateSlices`).
//
// State resolution order (highest first):
//   1. integration.forceState  (remote/CMS force — a known-Alabama site, etc.)
//   2. geo state (SellwildGeoStore.current?.state — seeded from partner geo or
//      the CloudFront viewer-country-region header off the primary fetch)
//   3. none → skip the localized cache entirely
//
// The cache payload is identical to the primary feed (`result.rs` of listings),
// so `SellwildAPIClient` reuses `SellwildListingsCore.parse`; a 404 on the templated
// URL (a state we have no data for) is a normal skip.
//
// Mirrors the platform-neutral reference `core/src/localized-listings.ts`.
// Touches NO Prebid fork API.

import Foundation

public enum SellwildLocalizedListings {

    /// A fully-resolved localized-listings integration (config validated).
    struct Integration {
        /// Optional label for the source, e.g. "sports".
        let source: String?
        /// Cache base URL (required).
        let baseUrl: String
        /// Filename template with a `{state}` token (required).
        let urlTemplate: String
        /// Dispersion percent (25 → every 4th slot).
        let frequency: Int
        /// Forced state (2-letter upper), or nil.
        let forceState: String?
        /// Numbered files per state to rotate through hourly (2 or more), or
        /// nil for the un-numbered file. Remote config only.
        var slices: Int?
    }

    /// Numbered files past this many are not asked for (spec section 4.2).
    static let maxSlices = 10_000

    /// Resolve the active integration: local `config.localizedListings` wins
    /// entirely, else the raw remote `LOCALIZED_LISTINGS` object (which may be a
    /// `[String: Any]` or a JSON `String`). Returns nil when disabled (explicit
    /// `enabled == false`) or missing a baseUrl / urlTemplate.
    ///
    /// A value that is set but unusable (not an object, JSON text that does
    /// not parse to one, or no baseUrl / urlTemplate) is reported as
    /// `localized.config.invalid`, once per launch for each reason (every
    /// feed load resolves it). Absent, '' (the CMS's "unset") and disabled
    /// are not failures.
    static func resolve(config: SellwildConfig) -> Integration? {
        if let local = config.localizedListings {
            if local.enabled == false { return nil } // explicit off; absent = on
            return make(
                source: local.source,
                baseUrl: local.baseUrl,
                urlTemplate: local.urlTemplate,
                frequency: local.frequency,
                forceState: local.forceState
            )
        }

        guard let raw = remoteObject(config.remoteValues?["LOCALIZED_LISTINGS"]) else { return nil }
        if (raw["enabled"] as? Bool) == false { return nil }
        var integration = make(
            source: nonEmpty(raw["source"]),
            baseUrl: nonEmpty(raw["baseUrl"]),
            urlTemplate: nonEmpty(raw["urlTemplate"]),
            // clampedInt: `Int(_:)` traps on "inf", "nan" and on a frequency
            // too large for an Int, which the schema allows.
            frequency: numeric(raw["frequency"]).flatMap(SellwildNumber.clampedInt),
            forceState: nonEmpty(raw["forceState"])
        )
        // clampedInt for the same reason as frequency.
        let slices = numeric(raw["slices"]).flatMap { SellwildNumber.clampedInt($0.rounded(.down)) } ?? 0
        if slices > 1 { integration?.slices = min(slices, maxSlices) }
        return integration
    }

    private static func make(source: String?, baseUrl: String?, urlTemplate: String?,
                             frequency: Int?, forceState: String?) -> Integration? {
        guard let base = nonEmpty(baseUrl), let tmpl = nonEmpty(urlTemplate) else {
            reportInvalid("localized listings need baseUrl and urlTemplate; the feature is off")
            return nil
        }
        return Integration(
            source: nonEmpty(source),
            baseUrl: base,
            urlTemplate: tmpl,
            frequency: frequency ?? 0,
            forceState: normState(forceState)
        )
    }

    /// Forced state wins, then the resolved geo state, else nil.
    static func resolveState(_ integration: Integration, geoState: String?) -> String? {
        return integration.forceState ?? normState(geoState)
    }

    /// Normalize to a 2-letter uppercase state/region code, or nil. A
    /// CloudFront viewer-country-region can be "GA" or a longer subdivision;
    /// take the trailing 2-letter token when present, else the raw upper value.
    static func normState(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let code = trimmed.uppercased()
        if code.range(of: "^[A-Z]{2}$", options: .regularExpression) != nil { return code }
        if let m = code.range(of: "[A-Z]{2}$", options: .regularExpression) { return String(code[m]) }
        return code
    }

    /// Build the cache URL by filling `{state}` (case-insensitive, lowercased)
    /// into the template and joining to `baseUrl` with exactly one slash. A
    /// result that is not a URL is reported (`localized.url.invalid`), once
    /// per launch for each URL it could not build.
    static func buildCacheURL(_ integration: Integration, state: String) -> URL? {
        let path = integration.urlTemplate.replacingOccurrences(
            of: "{state}", with: state.lowercased(), options: [.caseInsensitive]
        )
        let base = integration.baseUrl
        let joined: String
        if base.hasSuffix("/") && path.hasPrefix("/") {
            joined = base + String(path.dropFirst())
        } else if !base.hasSuffix("/") && !path.hasPrefix("/") {
            joined = base + "/" + path
        } else {
            joined = base + path
        }
        guard let url = URL(string: joined) else {
            if SellwildReportOnce.first(.localizedUrlInvalid, "\(integration.baseUrl)|\(path)") {
                SellwildFailures.log(code: .localizedUrlInvalid, component: .localized, severity: .warn,
                                     message: "localized cache URL could not be built from baseUrl and urlTemplate")
            }
            return nil
        }
        return url
    }

    /// Slots between localized listings for a given percent. 25 → 4 (every 4th
    /// slot). 0/absent → 0 (disabled); >= 100 → 1 (every slot).
    static func everyN(frequencyPercent: Int) -> Int {
        SellwildStateSlices.everyNth(Double(frequencyPercent))
    }

    // MARK: Remote parsing

    /// The remote `LOCALIZED_LISTINGS` value may arrive as a JSON object or as a
    /// JSON string; coerce both into `[String: Any]`, else nil. Absent, JSON
    /// null and '' are "unset"; anything else that is not an object is
    /// reported.
    private static func remoteObject(_ value: Any?) -> [String: Any]? {
        switch value {
        case nil, is NSNull:
            return nil
        case let dict as [String: Any]:
            return dict
        case let text as String:
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            do {
                if let obj = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { return obj }
                reportInvalid("LOCALIZED_LISTINGS text is not a JSON object")
            } catch {
                let message = "LOCALIZED_LISTINGS text is not valid JSON"
                if SellwildReportOnce.first(.localizedConfigInvalid, message) {
                    SellwildFailures.log(code: .localizedConfigInvalid, component: .localized, severity: .warn, error: error,
                                         message: message)
                }
            }
            return nil
        default:
            reportInvalid("LOCALIZED_LISTINGS is not an object")
            return nil
        }
    }

    private static func reportInvalid(_ message: String) {
        guard SellwildReportOnce.first(.localizedConfigInvalid, message) else { return }
        SellwildFailures.log(code: .localizedConfigInvalid, component: .localized, severity: .warn, message: message)
    }

    // MARK: Coercion helpers

    /// A number, or numeric text. A JSON number is an NSNumber: `as Double`
    /// reads it unless it is an integer a Double cannot hold exactly, then
    /// `as Int`, and one too large for an Int is read through NSNumber.
    private static func numeric(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
