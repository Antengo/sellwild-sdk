import Foundation

extension SellwildListing {

    /// The URL a listing card should open when tapped, as the web widget's
    /// `getListingUrl()` builds it (spec/FEED-PARITY.md section 5, see
    /// `SellwildListingLinks`), with the dealer and shop rules in
    /// `linkRules` (pass `config.linkRules`):
    ///   1. `listing.url` (a dealer link tagged with the partner code, a shop
    ///      link through the shop's click tracker, any other tagged with
    ///      `bhTag`)
    ///   2. the dealer data source's `remote_url`
    ///   3. `https://sellwild.com/product/{id}?p={partner}&utm_source={partner}&sw={tag}`
    /// A link that is not http(s) gives the product page instead. With no
    /// rules, a listing's own url opens as given.
    ///
    /// Every https sellwild.com result also carries `readerId` as `sw_wuid`,
    /// so sellwild.com can match this reader to their visit. It defaults to
    /// the SDK's stored reader id, `SellwildSession.shared.uid`; an empty id
    /// adds nothing.
    public func tapURL(
        partnerCode: String?,
        bhTag: String? = nil,
        linkRules: SellwildLinkRules = .none,
        readerId: String? = SellwildSession.shared.uid
    ) -> String? {
        if !SellwildListingLinks.hasOwnLink(self, rules: linkRules), id.isEmpty { return nil }
        let partner = (partnerCode?.isEmpty == false) ? partnerCode!.lowercased() : "sellwild"
        let resolved = SellwildListingLinks.listingUrl(self, tag: nil, partnerCode: partner, bhTag: bhTag,
                                                       rules: linkRules)
        return SellwildListingLinks.withWidgetUid(resolved.url, uid: readerId ?? "")
    }
}
