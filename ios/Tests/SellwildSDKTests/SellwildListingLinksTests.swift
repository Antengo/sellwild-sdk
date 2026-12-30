import XCTest
@testable import SellwildSDK

/// `SellwildListingLinks`: the branches of the link a tap opens
/// (spec/FEED-PARITY.md section 5) that the vectors do not reach, with and
/// without the app config's link rules.
final class SellwildListingLinksTests: XCTestCase {

    func testRefusedLinkOpensTheProductPageAndSaysWhy() throws {
        let listing = try makeListing("17", ["url": " JavaScript:alert(1)"])
        let out = SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "examplepub", bhTag: "bh-1")
        XCTAssertTrue(out.url.hasPrefix("https://sellwild.com/product/17?p=examplepub&utm_source=examplepub&sw="))
        XCTAssertEqual(out.failure?.code, .listingsItemUrlInvalid)
        let data = try makeListing("18", ["url": "data:text/html,x"])
        XCTAssertNotNil(SellwildListingLinks.listingUrl(data, tag: nil, partnerCode: "examplepub", bhTag: nil).failure)
    }

    func testRelativeLinkCannotBeTaggedAndIsRefused() throws {
        let listing = try makeListing("19", ["url": "/product/19"])
        let out = SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "examplepub", bhTag: "bh-1")
        XCTAssertTrue(out.url.hasPrefix("https://sellwild.com/product/19?"))
        XCTAssertEqual(out.failure?.code, .listingsItemUrlInvalid)
    }

    func testARelativeLinkIsRefusedWithoutATagToo() throws {
        for url in ["/product/19", "product/19", "//shop.example/19", "?id=19", "https:///x", "https:shop.example/x"] {
            let listing = try makeListing("19", ["url": url])
            let out = SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                      rules: exampleLinkRules)
            XCTAssertTrue(out.url.hasPrefix("https://sellwild.com/product/19?"), url)
            XCTAssertEqual(out.failure?.code, .listingsItemUrlInvalid, url)
        }
        let remote = try makeListing("20", ["dataSourceId": "31", "remote_url": "/x"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(remote, tag: nil, partnerCode: "examplepub", bhTag: nil)
            .failure?.code, .listingsItemUrlInvalid)
    }

    func testOwnUrlWithoutTagIsKept() throws {
        let listing = try makeListing("20", ["url": "https://shop.example/x?a=b c"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "examplepub", bhTag: "").url,
                       "https://shop.example/x?a=b c")
        XCTAssertNil(SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "examplepub", bhTag: nil).failure)
    }

    func testBhTagReplacesAndEncodesLikeTheWeb() throws {
        let listing = try makeListing("21", ["url": "https://Shop.Example?tag=old&q=a%20b&tag=two#top"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "examplepub", bhTag: "bh 2").url,
                       "https://shop.example/?tag=bh+2&q=a+b#top")
    }

    func testRemoteUrlOnlyForTheDealerDataSource() throws {
        let rules = exampleLinkRules
        let other = try makeListing("22", ["dataSourceId": "7", "remote_url": "https://dealer.example/x"])
        XCTAssertTrue(SellwildListingLinks.listingUrl(other, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                      rules: rules).url.hasPrefix("https://sellwild.com/product/22"))
        let dealer = try makeListing("23", ["dataSourceId": 31, "remote_url": "https://dealer.example/x"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(dealer, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                       rules: rules).url,
                       "https://dealer.example/x?tag=examplepub")
        XCTAssertEqual(SellwildListingLinks.listingUrl(dealer, tag: nil, partnerCode: "examplepub", bhTag: nil).url,
                       "https://dealer.example/x", "no rules at all: as it is, as before there were rules")
        let shopOnly = SellwildLinkRules(dealer: nil, shop: rules.shop)
        XCTAssertEqual(SellwildListingLinks.listingUrl(dealer, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                       rules: shopOnly).url,
                       "https://dealer.example/x", "a shop rule says nothing about the dealer's data source")
        XCTAssertTrue(SellwildListingLinks.hasOwnLink(dealer, rules: shopOnly))
        XCTAssertFalse(SellwildListingLinks.hasOwnLink(other, rules: shopOnly))
        let empty = try makeListing("26", ["dataSourceId": "31", "remote_url": ""])
        XCTAssertTrue(SellwildListingLinks.listingUrl(empty, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                      rules: rules).url.hasPrefix("https://sellwild.com/product/26"))
    }

    func testWithNoRulesLinksOpenAsGiven() throws {
        let dealer = try makeListing("27", ["url": "https://www.dealer.example/?ad=1"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(dealer, tag: nil, partnerCode: "examplepub", bhTag: nil).url,
                       "https://www.dealer.example/?ad=1")
        let shop = try makeListing("28", ["url": "https://www.shop.example/i?utm_source=x"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(shop, tag: nil, partnerCode: "examplepub", bhTag: nil).url,
                       "https://www.shop.example/i?utm_source=x")
        let product = try makeListing("29", ["dataSourceId": "35"])
        XCTAssertFalse(SellwildListingLinks.listingUrl(product, tag: nil, partnerCode: "examplepub", bhTag: nil)
            .url.contains("tda="))
    }

    func testShopProductQueryOnlyForTheShopDataSource() throws {
        let rules = exampleLinkRules
        let shop = try makeListing("24", ["dataSourceId": "35"])
        XCTAssertTrue(SellwildListingLinks.listingUrl(shop, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                      rules: rules).url.hasSuffix("&tda=2000002"))
        let other = try makeListing("30", ["dataSourceId": "7"])
        XCTAssertFalse(SellwildListingLinks.listingUrl(other, tag: nil, partnerCode: "examplepub", bhTag: nil,
                                                       rules: rules).url.contains("tda="))
        let link = try makeListing("31", ["url": "https://shop.example/item/1?UTM_x=1&a=2"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(link, tag: nil, partnerCode: "examplepub", bhTag: "bh",
                                                       rules: rules).url,
                       "https://clicks.example/click?p=100001&a=2000002&url="
                           + "https%3A%2F%2Fshop.example%2Fitem%2F1%3Fa%3D2",
                       "a shop link takes no Deals tag")
    }

    func testDealerTagUsesTheRuleParam() throws {
        let rules = SellwildLinkRules.parse(["dealer": ["hosts": ["dealer.example"], "dataSource": "31",
                                                        "tagParam": "src", "clickEvent": "clickDealer"]])
        let listing = try makeListing("32", ["url": "https://dealer.example/car?src=old"])
        XCTAssertEqual(SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "ExamplePub", bhTag: "bh",
                                                       rules: rules).url,
                       "https://dealer.example/car?src=examplepub")
    }

    func testPartnerCodeIsEncodedInProductLink() throws {
        let listing = try makeListing("25")
        XCTAssertTrue(SellwildListingLinks.listingUrl(listing, tag: nil, partnerCode: "a b", bhTag: nil).url
            .contains("p=a%20b&"))
    }

    func testDealerTagKeepsAnUnparseableLink() throws {
        let dealer = try XCTUnwrap(exampleLinkRules.dealer)
        XCTAssertEqual(SellwildListingLinks.dealerTaggedUrl("not a url", partnerCode: "examplepub", dealer: dealer),
                       "not a url")
    }

    func testWidgetUidOnlyOnHttpsSellwild() {
        XCTAssertEqual(SellwildListingLinks.withWidgetUid("http://sellwild.com/p", uid: "u"), "http://sellwild.com/p")
        XCTAssertEqual(SellwildListingLinks.withWidgetUid("https://shop.sellwild.com/p", uid: "u"),
                       "https://shop.sellwild.com/p")
        for other in ["https://sellwild.com.example/p", "https://notsellwild.com/p",
                      "https://www.sellwild.com@x.example/p", "https://m.www.sellwild.com/p",
                      "https://shop.example/?u=https://sellwild.com/p"] {
            XCTAssertEqual(SellwildListingLinks.withWidgetUid(other, uid: "u"), other)
        }
        XCTAssertEqual(SellwildListingLinks.withWidgetUid("HTTPS://WWW.sellwild.com", uid: "u"),
                       "HTTPS://WWW.sellwild.com?sw_wuid=u")
        XCTAssertEqual(SellwildListingLinks.withWidgetUid("https://sellwild.com/p?sw_wuid&a=1", uid: "u"),
                       "https://sellwild.com/p?a=1&sw_wuid=u")
    }

    func testOffsite() {
        XCTAssertFalse(SellwildListingLinks.isOffsite("https://sellwild.com/product/1"))
        XCTAssertFalse(SellwildListingLinks.isOffsite("https://www.sellwild.com/product/1"))
        XCTAssertTrue(SellwildListingLinks.isOffsite("https://dealer.example/x"))
        XCTAssertFalse(SellwildListingLinks.isOffsite("javascript:x"))
    }

    func testQueryHelpers() {
        XCTAssertNil(SellwildListingLinks.setQueryParam("relative/x", name: "a", value: "b"))
        XCTAssertNil(SellwildListingLinks.removeQueryParams("relative/x", drop: { _ in true }))
        XCTAssertEqual(SellwildListingLinks.removeQueryParams("https://a.example/x?b=1#f", drop: { _ in false }),
                       "https://a.example/x?b=1#f")
        XCTAssertEqual(SellwildListingLinks.removeQueryParams("https://a.example/x?utm_a=1",
                                                              drop: { $0.hasPrefix("utm_") }),
                       "https://a.example/x")
        XCTAssertEqual(SellwildListingLinks.setQueryParam("https://a.example/x?flag&b=1", name: "c", value: "~*"),
                       "https://a.example/x?flag=&b=1&c=%7E*")
        XCTAssertEqual(SellwildListingLinks.encodeURIComponent("a b/é!'()*~"), "a%20b%2F%C3%A9!'()*~")
    }
}
