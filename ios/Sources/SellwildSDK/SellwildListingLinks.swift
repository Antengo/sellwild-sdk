// SellwildListingLinks.swift — the URL a listing tap opens
// (spec/FEED-PARITY.md section 5). Pure: the web's
// src/core/customizations/urls.ts.
//
// 1. Its own url: a car dealer link gets the partner code as `tag`; a
//    sports shop link goes through the affiliate click tracker; any other
//    gets the Bargain Hunter tag (BH_TAG) as `tag` when there is one.
// 2. A data source 31 listing's remote_url (a dealer link is tagged).
// 3. Else the sellwild.com product page, with the partner and the click tag
//    `sw=` (and `tda=` for a data source 35 listing when the app has its own
//    affiliate site).
// A link that is not http(s) is refused: the product page instead. Every
// https sellwild.com link carries the reader id as `sw_wuid`.

import Foundation

enum SellwildListingLinks {

    static let legacyUrl = "https://sellwild.com/product"
    static let tradedoublerClickUrl = "https://clk.tradedoubler.com/click"
    static let tradedoublerProgram = "405617"
    static let tradedoublerDefaultSite = "3505126"
    static let lotlinxDataSource = "31"
    static let sportServerDataSource = "35"

    /// The link a tap opens, and the failure code when the listing's own
    /// link was refused or could not be tagged.
    struct Resolved: Equatable {
        var url: String
        var failure: SellwildFailure?
    }

    /// The affiliate setting (remote config TRADEDOUBLER: {siteId, disabled}
    /// or its JSON text).
    struct Tradedoubler: Equatable {
        var siteId: String?
        var disabled: Bool = false

        static func from(remote value: Any?) -> Tradedoubler {
            guard let obj = SellwildJSValue.parsedJSON(value) as? [String: Any] else { return Tradedoubler() }
            let site: String?
            switch obj["siteId"] {
            case let s as String: site = s
            case let n as NSNumber where !SellwildJSValue.isBool(n): site = n.stringValue
            default: site = nil
            }
            return Tradedoubler(siteId: site, disabled: SellwildJSValue.flag(obj["disabled"]))
        }

        /// The app's own site id (digits only, not disabled), or nil.
        var ownSite: String? {
            guard !disabled, let s = siteId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  SellwildJSValue.matches(s, "^\\d{1,12}$") else { return nil }
            return s
        }

        /// The site credited for a click-out: the app's, else Sellwild's.
        var site: String { ownSite ?? SellwildListingLinks.tradedoublerDefaultSite }
    }

    // MARK: Listing URL

    static func listingUrl(_ listing: SellwildListing, tag: SellwildFeedTag?, partnerCode: String,
                           bhTag: String?, tradedoubler: Tradedoubler = Tradedoubler()) -> Resolved {
        let resolved = ownLink(listing, partnerCode: partnerCode, bhTag: bhTag, tradedoubler: tradedoubler)
            ?? productPage(listing, tag: tag, partnerCode: partnerCode, tradedoubler: tradedoubler)
        if isWebLink(resolved.url) { return resolved }
        let marketplace = productPage(listing, tag: tag, partnerCode: partnerCode, tradedoubler: tradedoubler)
        return Resolved(url: marketplace.url, failure: SellwildFailure(
            code: .listingsItemUrlInvalid, component: .listings,
            message: "listing url refused: not an http(s) link"))
    }

    /// The listing's own link (its url, or a data source 31 dealer link), or
    /// nil when it has none.
    private static func ownLink(_ listing: SellwildListing, partnerCode: String, bhTag: String?,
                                tradedoubler: Tradedoubler) -> Resolved? {
        if let url = listing.url, !url.isEmpty {
            if isLotlinxUrl(url) { return Resolved(url: lotlinxTaggedUrl(url, partnerCode: partnerCode)) }
            if isSportServerUrl(url) { return Resolved(url: tradedoublerClickUrl(url, site: tradedoubler.site)) }
            guard let bh = bhTag, !bh.isEmpty else { return Resolved(url: url) }
            guard let tagged = setQueryParam(url, name: "tag", value: bh) else {
                return Resolved(url: url, failure: SellwildFailure(
                    code: .listingsItemUrlInvalid, component: .listings,
                    message: "listing url cannot be tagged: not an absolute url"))
            }
            return Resolved(url: tagged)
        }
        if listing.dataSourceId == lotlinxDataSource, let remote = listing.remoteUrl, !remote.isEmpty {
            return Resolved(url: isLotlinxUrl(remote) ? lotlinxTaggedUrl(remote, partnerCode: partnerCode) : remote)
        }
        return nil
    }

    /// The listing's sellwild.com product page.
    private static func productPage(_ listing: SellwildListing, tag: SellwildFeedTag?, partnerCode: String,
                                    tradedoubler: Tradedoubler) -> Resolved {
        let p = partnerCode.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? partnerCode
        let tda = listing.dataSourceId == sportServerDataSource ? tradedoubler.ownSite.map { "&tda=\($0)" } ?? "" : ""
        let swTag = (tag ?? SellwildFeedTag()).clickTag
        return Resolved(url: "\(legacyUrl)/\(listing.id)?p=\(p)&utm_source=\(p)&sw=\(swTag)\(tda)")
    }

    // MARK: Checks

    /// Whether a link may be opened: an absolute http(s) URL. The scheme is
    /// read as a URL parser reads it (leading spaces and controls dropped,
    /// tabs and newlines removed), so ` JavaScript:` is caught too.
    static func isWebLink(_ url: String) -> Bool {
        var cleaned = String(url.unicodeScalars.drop(while: { $0.value <= 0x20 }))
        cleaned.removeAll { $0 == "\t" || $0 == "\n" || $0 == "\r" }
        return SellwildJSValue.matches(cleaned, "^https?://[^/?#\\s]+.*", caseInsensitive: true)
    }

    /// An http(s) link on lotlinx.com or a subdomain.
    static func isLotlinxUrl(_ url: String) -> Bool {
        SellwildJSValue.found(url, "^https?://([a-z0-9-]+\\.)*lotlinx\\.com(?=[/?#]|$)", caseInsensitive: true)
    }

    /// An http(s) link on sportserver.com or a subdomain.
    static func isSportServerUrl(_ url: String) -> Bool {
        SellwildJSValue.found(url, "^https?://([a-z0-9-]+\\.)*sportserver\\.com(?=[/?#]|$)", caseInsensitive: true)
    }

    // MARK: Rewrites

    /// A dealer link with the partner code as `tag` (replacing any). A code
    /// that is not `[a-z0-9_-]{1,40}` after lower-casing leaves it alone.
    static func lotlinxTaggedUrl(_ url: String, partnerCode: String) -> String {
        let code = partnerCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard SellwildJSValue.matches(code, "^[a-z0-9_-]{1,40}$") else { return url }
        return setQueryParam(url, name: "tag", value: code) ?? url
    }

    /// The affiliate click tracker deep-linking to a sports shop product, its
    /// `utm_*` parameters dropped first.
    static func tradedoublerClickUrl(_ url: String, site: String) -> String {
        let product = removeQueryParams(url) { $0.lowercased().hasPrefix("utm_") } ?? url
        return "\(tradedoublerClickUrl)?p=\(tradedoublerProgram)&a=\(site)&url=\(encodeURIComponent(product))"
    }

    /// An https sellwild.com link with the reader id as `sw_wuid` (replacing
    /// any). Other hosts, and an empty id, give the URL as it is.
    static func withWidgetUid(_ url: String, uid: String) -> String {
        guard !uid.isEmpty,
              SellwildJSValue.found(url, "^https://(www\\.)?sellwild\\.com(?=[/?#]|$)", caseInsensitive: true)
        else { return url }
        let hash = url.firstIndex(of: "#")
        let head = hash.map { String(url[..<$0]) } ?? url
        let fragment = hash.map { String(url[$0...]) } ?? ""
        let q = head.firstIndex(of: "?")
        var params = q.map { head[head.index(after: $0)...].split(separator: "&").map(String.init) } ?? []
        params.removeAll { $0.isEmpty || $0 == "sw_wuid" || $0.hasPrefix("sw_wuid=") }
        params.append("sw_wuid=\(encodeURIComponent(uid))")
        let base = q.map { String(head[..<$0]) } ?? head
        return "\(base)?\(params.joined(separator: "&"))\(fragment)"
    }

    /// Whether a link leaves sellwild.com (pf_fo / pf_co / pf_lo).
    static func isOffsite(_ url: String) -> Bool {
        guard let host = URL(string: url)?.host, isWebLink(url) else { return false }
        return host.range(of: "(^|\\.)sellwild\\.com$", options: [.regularExpression, .caseInsensitive]) == nil
    }

    // MARK: Query strings, as the web's URLSearchParams writes them

    private static let queryValueAllowed: CharacterSet = {
        CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
    }()

    /// The web's `encodeURIComponent`.
    static func encodeURIComponent(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        allowed.insert(charactersIn: "-_.!~*'()")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// application/x-www-form-urlencoded, as URLSearchParams writes it.
    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        allowed.insert(charactersIn: "*-._ ")
        let encoded = s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
        return encoded.replacingOccurrences(of: " ", with: "+")
    }

    private static func formDecode(_ s: Substring) -> String {
        let spaced = s.replacingOccurrences(of: "+", with: " ")
        return spaced.removingPercentEncoding ?? spaced
    }

    /// An absolute URL in parts: `scheme://authority`, path, query (nil when
    /// there is no `?`) and fragment (with its `#`). Nil when not absolute.
    private struct Parts {
        var origin: String
        var path: String
        var query: String?
        var fragment: String
    }

    private static func parts(_ url: String) -> Parts? {
        guard let r = url.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#\\s]+", options: .regularExpression) else {
            return nil
        }
        let origin = String(url[r]).lowercased()
        var rest = String(url[r.upperBound...])
        var fragment = ""
        if let h = rest.firstIndex(of: "#") {
            fragment = String(rest[h...])
            rest = String(rest[..<h])
        }
        var query: String?
        if let q = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: q)...])
            rest = String(rest[..<q])
        }
        // A URL parser gives an http(s) URL with no path the path "/".
        let path = rest.isEmpty && (origin.hasPrefix("http://") || origin.hasPrefix("https://")) ? "/" : rest
        return Parts(origin: origin, path: path, query: query, fragment: fragment)
    }

    private static func pairs(_ query: String?) -> [(String, String)] {
        (query ?? "").split(separator: "&").filter { !$0.isEmpty }.map { pair in
            if let eq = pair.firstIndex(of: "=") {
                return (formDecode(pair[..<eq]), formDecode(pair[pair.index(after: eq)...]))
            }
            return (formDecode(pair), "")
        }
    }

    private static func write(_ p: Parts, _ list: [(String, String)]) -> String {
        let query = list.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
        return p.origin + p.path + (query.isEmpty ? "" : "?" + query) + p.fragment
    }

    /// `url` with `name` set to `value` (URLSearchParams.set: the first one
    /// replaced in place, the rest dropped; else added at the end). Nil when
    /// `url` is not absolute.
    static func setQueryParam(_ url: String, name: String, value: String) -> String? {
        guard let p = parts(url) else { return nil }
        var list = pairs(p.query)
        if let i = list.firstIndex(where: { $0.0 == name }) {
            list[i].1 = value
            var seen = false
            list = list.filter { item in
                guard item.0 == name else { return true }
                if seen { return false }
                seen = true
                return true
            }
        } else {
            list.append((name, value))
        }
        return write(p, list)
    }

    /// `url` without the query parameters `drop` matches. The query is
    /// rewritten only when one is dropped. Nil when `url` is not absolute.
    static func removeQueryParams(_ url: String, drop: (String) -> Bool) -> String? {
        guard let p = parts(url) else { return nil }
        let list = pairs(p.query)
        let kept = list.filter { !drop($0.0) }
        if kept.count == list.count {
            return p.origin + p.path + (p.query.map { "?" + $0 } ?? "") + p.fragment
        }
        return write(p, kept)
    }
}
