// SellwildLinkRules.swift — the dealer and shop link rules
// (spec/FEED-PARITY.md section 5), read from the remote app config's
// lower-case `linkRules` object. The SDK holds no hosts or ids of its own:
// the web builds this object from its own rules.
//
// Parse rules (the same as core's link-rules.ts and Android's
// SellwildLinkRules.kt). `linkRules` is an object. `dealer` and `shop` are
// read on their own; each is off (nil) unless every field is there with the
// right type:
//   dealer: hosts, dataSource, tagParam, clickEvent
//   shop:   hosts, dataSource, clickUrl, productQuery
// 1. hosts: a non-empty list of host names (letters, digits, `-`, `.`),
//    trimmed and lower-cased. One entry that is not a host name turns the
//    rule off.
// 2. dataSource, tagParam and clickEvent: text, trimmed, not empty.
// 3. clickUrl: trimmed text that starts with an http(s) link.
//    productQuery: text, may be empty.
// A bad or missing value is never reported: it is the same as no rule, so
// links open as they are and taps send `click`.

import Foundation

/// The dealer and shop link rules from the remote app config's `linkRules`.
/// `SellwildConfig.linkRules` reads them; an empty value means no rule.
public struct SellwildLinkRules: Equatable {

    /// Car dealer links: tagged with the partner code, and their taps sent
    /// as `clickEvent`.
    public struct Dealer: Equatable {
        public let hosts: [String]
        /// The data source whose listings open their `remote_url`.
        public let dataSource: String
        /// The query parameter that carries the partner code.
        public let tagParam: String
        /// The event a tap on a `dataSource` listing sends instead of `click`.
        public let clickEvent: String
    }

    /// Shop links: opened through a click tracker.
    public struct Shop: Equatable {
        public let hosts: [String]
        /// The data source whose product pages get `productQuery`.
        public let dataSource: String
        /// The click tracker; the shop link follows it, URI-encoded.
        public let clickUrl: String
        /// Added to the sellwild.com product page of a `dataSource` listing.
        public let productQuery: String
    }

    public let dealer: Dealer?
    public let shop: Shop?

    /// No rules: links open as given and taps send `click`.
    public static let none = SellwildLinkRules(dealer: nil, shop: nil)

    /// The rules in a remote `linkRules` value (see the parse rules above).
    public static func parse(_ value: Any?) -> SellwildLinkRules {
        guard let obj = value as? [String: Any] else { return .none }
        return SellwildLinkRules(dealer: dealer(obj["dealer"]), shop: shop(obj["shop"]))
    }

    private static func dealer(_ value: Any?) -> Dealer? {
        guard let obj = value as? [String: Any], let hosts = hosts(obj["hosts"]),
              let dataSource = text(obj["dataSource"]), let tagParam = text(obj["tagParam"]),
              let clickEvent = text(obj["clickEvent"]) else { return nil }
        return Dealer(hosts: hosts, dataSource: dataSource, tagParam: tagParam, clickEvent: clickEvent)
    }

    private static func shop(_ value: Any?) -> Shop? {
        guard let obj = value as? [String: Any], let hosts = hosts(obj["hosts"]),
              let dataSource = text(obj["dataSource"]), let clickUrl = text(obj["clickUrl"]),
              SellwildJSValue.found(clickUrl.lowercased(), "^https?://[^/?#\\s]+"),
              let productQuery = obj["productQuery"] as? String else { return nil }
        return Shop(hosts: hosts, dataSource: dataSource, clickUrl: clickUrl, productQuery: productQuery)
    }

    /// The host names in a list; nil when it is empty or any entry is not one.
    private static func hosts(_ value: Any?) -> [String]? {
        let entries = value as? [Any] ?? []
        let names = entries.compactMap { entry -> String? in
            let name = (entry as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return SellwildJSValue.matches(name, "^[a-z0-9-]+(\\.[a-z0-9-]+)*$") ? name : nil
        }
        return names.isEmpty || names.count != entries.count ? nil : names
    }

    /// Non-empty text, trimmed.
    private static func text(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        return s
    }

    /// Whether `url` is an http(s) link on one of `hosts` or a subdomain of
    /// one, with no port or user info.
    static func isOnHosts(_ url: String, _ hosts: [String]) -> Bool {
        let names = hosts.map { $0.replacingOccurrences(of: ".", with: "\\.") }.joined(separator: "|")
        // Lower-cased first: hosts and schemes match in any case.
        return SellwildJSValue.found(url.lowercased(), "^https?://([a-z0-9-]+\\.)*(\(names))(?=[/?#]|$)")
    }
}

extension SellwildLinkRules.Dealer {
    /// Whether `url` is a dealer link.
    func owns(_ url: String) -> Bool { SellwildLinkRules.isOnHosts(url, hosts) }
}

extension SellwildLinkRules.Shop {
    /// Whether `url` is a shop link.
    func owns(_ url: String) -> Bool { SellwildLinkRules.isOnHosts(url, hosts) }
}

extension SellwildConfig {
    /// The link rules in the remote app config (`linkRules`); `.none` when
    /// there are none.
    public var linkRules: SellwildLinkRules { .parse(remoteValues?["linkRules"]) }
}
