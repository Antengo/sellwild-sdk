import Foundation

extension SellwildListing {

    /// The URL a listing card should open when tapped, for an app that passes
    /// no link rules:
    ///   1. `listing.url` (tagged with `bhTag`, when there is one)
    ///   2. data source 31's `remote_url`, as it is
    ///   3. `https://sellwild.com/product/{id}?p={partner}&utm_source={partner}&sw={tag}`
    /// A link that is not http(s), or is relative, gives the product page
    /// instead. Pass `config.linkRules` as well to get the link the feed
    /// itself opens.
    ///
    /// An https sellwild.com result also carries the SDK's stored reader
    /// id as `sw_wuid`, so sellwild.com can match this reader to their visit,
    /// unless the user refused tracking (`SellwildSession.shared.linkUid`).
    public func tapURL(partnerCode: String?, bhTag: String? = nil) -> String? {
        tapURL(partnerCode: partnerCode, bhTag: bhTag, readerId: SellwildSession.shared.linkUid)
    }

    /// The same with another `readerId` as `sw_wuid`; an empty one adds
    /// nothing.
    public func tapURL(partnerCode: String?, bhTag: String? = nil, readerId: String?) -> String? {
        tapURL(partnerCode: partnerCode, bhTag: bhTag, linkRules: .none, readerId: readerId)
    }

    /// The URL the feed opens for a listing, as the web widget's
    /// `getListingUrl()` builds it (spec/FEED-PARITY.md section 5, see
    /// `SellwildListingLinks`), with the dealer and shop rules in
    /// `linkRules` (pass `config.linkRules`):
    ///   1. `listing.url` (a dealer link tagged with the partner code, a shop
    ///      link through the shop's click tracker, any other tagged with
    ///      `bhTag`)
    ///   2. the dealer data source's `remote_url`
    ///   3. the sellwild.com product page
    /// With no dealer rule in them, data source 31's `remote_url` opens as it is.
    public func tapURL(
        partnerCode: String?,
        bhTag: String? = nil,
        linkRules: SellwildLinkRules,
        readerId: String? = SellwildSession.shared.linkUid
    ) -> String? {
        if !SellwildListingLinks.hasOwnLink(self, rules: linkRules), id.isEmpty { return nil }
        let partner = (partnerCode?.isEmpty == false) ? partnerCode!.lowercased() : "sellwild"
        let resolved = SellwildListingLinks.listingUrl(self, tag: nil, partnerCode: partner, bhTag: bhTag,
                                                       rules: linkRules)
        return SellwildListingLinks.withWidgetUid(resolved.url, uid: readerId ?? "")
    }
}
