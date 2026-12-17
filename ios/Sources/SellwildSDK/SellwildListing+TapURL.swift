import Foundation

extension SellwildListing {

    /// The URL a listing card should open when tapped, as the web widget's
    /// `getListingUrl()` builds it (spec/FEED-PARITY.md section 5, see
    /// `SellwildListingLinks`):
    ///   1. `listing.url` (a car dealer link tagged with the partner code, a
    ///      sports shop link through the affiliate click tracker, any other
    ///      tagged with `bhTag`)
    ///   2. `dataSourceId == "31"` + `remote_url`
    ///   3. `https://sellwild.com/product/{id}?p={partner}&utm_source={partner}&sw={tag}`
    /// A link that is not http(s) gives the product page instead.
    ///
    /// Every https sellwild.com result also carries `readerId` as `sw_wuid`,
    /// so sellwild.com can match this reader to their visit. It defaults to
    /// the SDK's stored reader id, `SellwildSession.shared.uid`; an empty id
    /// adds nothing.
    public func tapURL(
        partnerCode: String?,
        bhTag: String? = nil,
        readerId: String? = SellwildSession.shared.uid
    ) -> String? {
        if (url ?? "").isEmpty, (remoteUrl ?? "").isEmpty || dataSourceId != "31", id.isEmpty { return nil }
        let partner = (partnerCode?.isEmpty == false) ? partnerCode!.lowercased() : "sellwild"
        let resolved = SellwildListingLinks.listingUrl(self, tag: nil, partnerCode: partner, bhTag: bhTag)
        return SellwildListingLinks.withWidgetUid(resolved.url, uid: readerId ?? "")
    }
}
