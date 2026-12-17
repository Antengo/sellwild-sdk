import XCTest
@testable import SellwildSDK

/// `SellwildListing.tapURL`: where a listing tap goes (spec/FEED-PARITY.md
/// section 5, `SellwildListingLinks`), and the reader id (`sw_wuid`) a
/// sellwild.com link carries, so sellwild.com can match an app reader to
/// their visit.
final class SellwildTapURLTests: XCTestCase {

    /// A lower-case v4 UUID, the shape of the `_sw_uid` the SDK stores.
    private let reader = "3f2b8c1e-7d4a-4b6e-9a1c-5e8f0d2c4b7a"
    private let product = "https://sellwild.com/product/105140231"
    /// The click tag of a tap outside a feed load (`SellwildFeedTag()`).
    private var swTag: String { SellwildFeedTag().clickTag }

    private func listing(_ overrides: [String: Any] = [:]) throws -> SellwildListing {
        try ListingFactory.decoded(ListingFactory.make(overrides))
    }

    func testTapURL() throws {
        let direct = try listing(["url": "https://shop.invalid/p?tag=old&x=1"])
        XCTAssertEqual(direct.tapURL(partnerCode: "p", bhTag: "bh-1", readerId: reader),
                       "https://shop.invalid/p?tag=bh-1&x=1", "the tag is replaced in place")
        XCTAssertEqual(direct.tapURL(partnerCode: "p", readerId: reader), "https://shop.invalid/p?tag=old&x=1")
        XCTAssertEqual(direct.tapURL(partnerCode: "p", bhTag: "", readerId: reader),
                       "https://shop.invalid/p?tag=old&x=1")
        let bare = try listing(["url": "https://shop.invalid/p"])
        XCTAssertEqual(bare.tapURL(partnerCode: "p", bhTag: "bh", readerId: reader), "https://shop.invalid/p?tag=bh")

        // A dealer data source listing with no url of its own: its dealer link, tagged with the partner code.
        let dealer = try listing(["dataSourceId": "31", "url": "", "remote_url": "https://www.dealer.example?ad=1"])
        XCTAssertEqual(dealer.tapURL(partnerCode: "p", linkRules: exampleLinkRules, readerId: reader),
                       "https://www.dealer.example/?ad=1&tag=p")
        XCTAssertEqual(dealer.tapURL(partnerCode: "p", readerId: reader),
                       "\(product)?p=p&utm_source=p&sw=\(swTag)&sw_wuid=\(reader)", "no dealer rule: the product page")
        let noId = try listing(["id": "", "dataSourceId": "31", "url": "", "remote_url": "https://www.dealer.example"])
        XCTAssertNil(noId.tapURL(partnerCode: "p", readerId: reader), "no id and no link it may open")
        XCTAssertEqual(noId.tapURL(partnerCode: "p", linkRules: exampleLinkRules, readerId: reader),
                       "https://www.dealer.example/?tag=p")

        let canonical = try listing(["dataSourceId": "7", "url": ""])
        XCTAssertEqual(canonical.tapURL(partnerCode: "ExamplePub", readerId: reader),
                       "\(product)?p=examplepub&utm_source=examplepub&sw=\(swTag)&sw_wuid=\(reader)")
        XCTAssertEqual(canonical.tapURL(partnerCode: nil, readerId: reader),
                       "\(product)?p=sellwild&utm_source=sellwild&sw=\(swTag)&sw_wuid=\(reader)")
        XCTAssertEqual(canonical.tapURL(partnerCode: "", readerId: reader),
                       "\(product)?p=sellwild&utm_source=sellwild&sw=\(swTag)&sw_wuid=\(reader)")
        XCTAssertNil(try listing(["id": "", "dataSourceId": "7"]).tapURL(partnerCode: "p", readerId: reader))
    }

    func testTapURLCarriesTheReaderIdOnlyToSellwild() throws {
        let www = try listing(["url": "https://www.sellwild.com/product/7?x=1"])
        XCTAssertEqual(www.tapURL(partnerCode: "p", bhTag: "bh", readerId: reader),
                       "https://www.sellwild.com/product/7?x=1&tag=bh&sw_wuid=\(reader)",
                       "a www.sellwild.com direct url gets it, the tag still set")

        let old = try listing(["url": "https://sellwild.com/product/7?a=1&sw_wuid=old&b=2#photos"])
        XCTAssertEqual(old.tapURL(partnerCode: "p", readerId: reader),
                       "https://sellwild.com/product/7?a=1&b=2&sw_wuid=\(reader)#photos",
                       "an old sw_wuid is replaced and the fragment kept")

        let other = try listing(["url": "https://o.bttn.io/19BIp9F5cLj?tag=x"])
        XCTAssertEqual(other.tapURL(partnerCode: "p", readerId: reader), "https://o.bttn.io/19BIp9F5cLj?tag=x")

        let canonical = try listing(["dataSourceId": "7", "url": ""])
        let plain = "\(product)?p=p&utm_source=p&sw=\(swTag)"
        XCTAssertEqual(canonical.tapURL(partnerCode: "p", readerId: ""), plain)
        XCTAssertEqual(canonical.tapURL(partnerCode: "p", readerId: nil), plain)
    }

    func testTapURLReaderIdDefaultsToTheStoredSessionId() throws {
        let uid = SellwildSession.shared.uid
        XCTAssertNotNil(UUID(uuidString: uid), "the stored id is a UUID")
        XCTAssertEqual(try listing(["dataSourceId": "7", "url": ""]).tapURL(partnerCode: "p"),
                       "\(product)?p=p&utm_source=p&sw=\(swTag)&sw_wuid=\(uid)")
    }

    func testWidgetUidAddsTheIdToSellwildLinksOnly() {
        let changed: [(String, String)] = [
            ("https://sellwild.com/product/1?p=a", "https://sellwild.com/product/1?p=a&sw_wuid=\(reader)"),
            ("https://www.sellwild.com/product/1", "https://www.sellwild.com/product/1?sw_wuid=\(reader)"),
            ("https://SellWild.com", "https://SellWild.com?sw_wuid=\(reader)"),
            ("https://sellwild.com/#top", "https://sellwild.com/?sw_wuid=\(reader)#top"),
            ("https://sellwild.com/p?sw_wuid=old&a=1%202&&b&sw_wuidx=y&sw_wuid#f?x=1",
             "https://sellwild.com/p?a=1%202&b&sw_wuidx=y&sw_wuid=\(reader)#f?x=1")
        ]
        for (url, expected) in changed {
            XCTAssertEqual(SellwildListingLinks.withWidgetUid(url, uid: reader), expected, url)
        }
        XCTAssertEqual(SellwildListingLinks.withWidgetUid("https://sellwild.com/p", uid: "a/b&c"),
                       "https://sellwild.com/p?sw_wuid=a%2Fb%26c", "the id is url-encoded")

        let unchanged = [
            "https://o.bttn.io/19BIp9F5cLj?tag=sw-bh",
            "https://www.dealer.example?ad=1&pubId=300003",
            "https://browse.sellwild.com/x",
            "https://sellwild.com.evil.example/x",
            "https://sellwild.community/x",
            "http://sellwild.com/product/1",
            "/product/1",
            ""
        ]
        for url in unchanged {
            XCTAssertEqual(SellwildListingLinks.withWidgetUid(url, uid: reader), url)
        }
        XCTAssertEqual(SellwildListingLinks.withWidgetUid("https://sellwild.com/1", uid: ""), "https://sellwild.com/1")
    }
}
