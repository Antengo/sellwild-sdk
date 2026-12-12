// SellwildPrebidGzip.swift
//
// Whether auction requests go to Prebid Server gzip-compressed.
//
// iOS auction bodies carry the host app's whole SKAdNetwork id list in
// imp.ext.skadn (about 6 KB for a typical app), so a request is ~7.5 KB.
// The Prebid fork can gzip the body and add `gzip=1` to the URL, which Prebid
// Server (Java) reads to decompress it. Only Sellwild's hosted Prebid Server
// is known to support that, so other endpoints get plain JSON.
//
// Toggle: MOBILE_PBS_GZIP (default true) — set false to send plain JSON.

import Foundation

enum SellwildPrebidGzip {

    /// Hosts known to decompress `gzip=1` request bodies.
    static let supportedHosts: Set<String> = ["prebid.sellwild.com"]

    static func isEnabled(endpoint: String?, remoteValues: [String: Any]?) -> Bool {
        guard let endpoint,
              let host = URL(string: endpoint)?.host?.lowercased(),
              supportedHosts.contains(host)
        else { return false }
        guard let raw = remoteValues?["MOBILE_PBS_GZIP"] else { return true }
        switch raw {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return !["0", "false", "no", "off"].contains(s.lowercased())
        default: return true
        }
    }
}
