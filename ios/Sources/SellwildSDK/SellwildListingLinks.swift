// SellwildListingLinks.swift — the URL a listing tap opens
// (spec/FEED-PARITY.md section 5). Pure: the web's
// src/core/customizations/urls.ts, with the dealer and shop rules from the
// app config's `linkRules` (`SellwildLinkRules`).
//
// 1. Its own url: a dealer link gets the partner code as the dealer's tag
//    parameter; a shop link goes through the shop's click tracker; any other
//    gets the Deals tag (BH_TAG) as `tag` when there is one.
// 2. A dealer data source listing's remote_url (a dealer link is tagged).
// 3. Else the sellwild.com product page, with the partner and the click tag
//    `sw=` (and the shop's product query for a shop data source listing).
// A link that is not http(s), or is relative, is refused: the product page
// instead. An https link to sellwild.com or www.sellwild.com carries the
// reader id as `sw_wuid`. With no dealer rule, data source 31 is the dealer
// data source and its links open as given, as before there were rules.

import Foundation

enum SellwildListingLinks {

    static let legacyUrl = "https://sellwild.com/product"

    /// The dealer data source when there is no dealer rule.
    static let dealerSource = "31"

    /// The link a tap opens, and the failure code when the listing's own
    /// link was refused or could not be tagged.
    struct Resolved: Equatable {
        var url: String
        var failure: SellwildFailure?
    }

    // MARK: Listing URL

    static func listingUrl(_ listing: SellwildListing, tag: SellwildFeedTag?, partnerCode: String,
                           bhTag: String?, rules: SellwildLinkRules = .none) -> Resolved {
        let resolved = ownLink(listing, partnerCode: partnerCode, bhTag: bhTag, rules: rules)
            ?? productPage(listing, tag: tag, partnerCode: partnerCode, shop: rules.shop)
        if isWebLink(resolved.url) { return resolved }
        let marketplace = productPage(listing, tag: tag, partnerCode: partnerCode, shop: rules.shop)
        return Resolved(url: marketplace.url, failure: SellwildFailure(
            code: .listingsItemUrlInvalid, component: .listings,
            message: "listing url refused: not an http(s) link"))
    }

    /// Whether a listing opens a link of its own: its url, or the remote_url
    /// of a dealer data source listing.
    static func hasOwnLink(_ listing: SellwildListing, rules: SellwildLinkRules) -> Bool {
        !(listing.url ?? "").isEmpty || remoteLink(listing, rules: rules) != nil
    }

    /// The listing's own link (its url, or a dealer data source listing's
    /// remote_url), or nil when it has none.
    private static func ownLink(_ listing: SellwildListing, partnerCode: String, bhTag: String?,
                                rules: SellwildLinkRules) -> Resolved? {
        if let url = listing.url, !url.isEmpty {
            if let dealer = rules.dealer, dealer.owns(url) {
                return Resolved(url: dealerTaggedUrl(url, partnerCode: partnerCode, dealer: dealer))
            }
            if let shop = rules.shop, shop.owns(url) { return Resolved(url: shopClickUrl(url, shop: shop)) }
            guard let bh = bhTag, !bh.isEmpty else { return Resolved(url: url) }
            guard let tagged = setQueryParam(url, name: "tag", value: bh) else {
                return Resolved(url: url, failure: SellwildFailure(
                    code: .listingsItemUrlInvalid, component: .listings,
                    message: "listing url cannot be tagged: not an absolute url"))
            }
            return Resolved(url: tagged)
        }
        guard let remote = remoteLink(listing, rules: rules) else { return nil }
        guard let dealer = rules.dealer, dealer.owns(remote) else { return Resolved(url: remote) }
        return Resolved(url: dealerTaggedUrl(remote, partnerCode: partnerCode, dealer: dealer))
    }

    /// A dealer data source listing's remote_url, when it has one.
    /// The dealer rule names that data source; with none it is `dealerSource`,
    /// whether or not there is a shop rule.
    private static func remoteLink(_ listing: SellwildListing, rules: SellwildLinkRules) -> String? {
        guard listing.dataSourceId == rules.dealer?.dataSource ?? dealerSource,
              let remote = listing.remoteUrl, !remote.isEmpty else { return nil }
        return remote
    }

    /// The listing's sellwild.com product page.
    private static func productPage(_ listing: SellwildListing, tag: SellwildFeedTag?, partnerCode: String,
                                    shop: SellwildLinkRules.Shop?) -> Resolved {
        let p = percentEncode(partnerCode, keeping: queryValueAllowed)
        let query = shop.flatMap { listing.dataSourceId == $0.dataSource ? $0.productQuery : nil } ?? ""
        let swTag = (tag ?? SellwildFeedTag()).clickTag
        return Resolved(url: "\(legacyUrl)/\(listing.id)?p=\(p)&utm_source=\(p)&sw=\(swTag)\(query)")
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

    // MARK: Rewrites

    /// A dealer link with the partner code as the dealer's tag parameter
    /// (replacing any). A code that is not `[a-z0-9_-]{1,40}` after
    /// trimming and lower-casing leaves it alone.
    static func dealerTaggedUrl(_ url: String, partnerCode: String, dealer: SellwildLinkRules.Dealer) -> String {
        let code = partnerCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard SellwildJSValue.matches(code, "^[a-z0-9_-]{1,40}$") else { return url }
        return setQueryParam(url, name: dealer.tagParam, value: code) ?? url
    }

    /// The shop's click tracker followed by a shop link, URI-encoded, its
    /// `utm_*` parameters (any case) dropped first.
    static func shopClickUrl(_ url: String, shop: SellwildLinkRules.Shop) -> String {
        let product = removeQueryParams(url) { $0.lowercased().hasPrefix("utm_") } ?? url
        return shop.clickUrl + encodeURIComponent(product)
    }

    /// An https link to sellwild.com or www.sellwild.com with the reader id as
    /// `sw_wuid` (replacing any). Other hosts, other sellwild.com subdomains
    /// and an empty id give the URL as it is.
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

    private static let alphanumerics = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    private static let queryValueAllowed = Set((alphanumerics + "-_.~").utf8)
    private static let uriComponentAllowed = Set((alphanumerics + "-_.!~*'()").utf8)
    private static let formAllowed = Set((alphanumerics + "*-._ ").utf8)

    /// `s` as UTF-8 with every byte not in `allowed` written as `%XX`.
    private static func percentEncode(_ s: String, keeping allowed: Set<UInt8>) -> String {
        var out = ""
        for byte in s.utf8 {
            if allowed.contains(byte) {
                out.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// The web's `encodeURIComponent`.
    static func encodeURIComponent(_ s: String) -> String {
        percentEncode(s, keeping: uriComponentAllowed)
    }

    /// application/x-www-form-urlencoded, as URLSearchParams writes it.
    private static func formEncode(_ s: String) -> String {
        percentEncode(s, keeping: formAllowed).replacingOccurrences(of: " ", with: "+")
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
