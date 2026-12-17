import XCTest
@testable import SellwildSDK

/// `SellwildLinkRules`: the dealer and shop rules read from the remote app
/// config's `linkRules` (spec/FEED-PARITY.md section 5). A bad value turns a
/// rule off and is never reported.
final class SellwildLinkRulesTests: XCTestCase {

    private var capture: FailureCapture!

    override func setUp() {
        super.setUp()
        SellwildFailures.resetForTests()
        capture = FailureCapture()
        capture.install()
    }

    override func tearDown() {
        SellwildFailures.resetForTests()
        super.tearDown()
    }

    /// Nothing was reported: a bad rule is not a failure.
    private func noReports(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(capture.calls, 0, "no failure reported", file: file, line: line)
    }

    private func with(dealer: [String: Any?] = [:], shop: [String: Any?] = [:]) -> SellwildLinkRules {
        var d = exampleLinkRulesJSON["dealer"] as? [String: Any] ?? [:]
        var s = exampleLinkRulesJSON["shop"] as? [String: Any] ?? [:]
        dealer.forEach { d[$0.key] = $0.value }
        shop.forEach { s[$0.key] = $0.value }
        return SellwildLinkRules.parse(["dealer": d, "shop": s])
    }

    func testParsesBothRules() throws {
        let rules = exampleLinkRules
        XCTAssertEqual(rules.dealer?.hosts, ["dealer.example"])
        XCTAssertEqual(rules.dealer?.dataSource, "31")
        XCTAssertEqual(rules.dealer?.tagParam, "tag")
        XCTAssertEqual(rules.dealer?.clickEvent, "clickDealer")
        XCTAssertEqual(rules.shop?.hosts, ["shop.example"])
        XCTAssertEqual(rules.shop?.dataSource, "35")
        XCTAssertEqual(rules.shop?.clickUrl, "https://clicks.example/click?p=100001&a=2000002&url=")
        XCTAssertEqual(rules.shop?.productQuery, "&tda=2000002")
        noReports()
    }

    func testTheConfigValue() throws {
        let text = try XCTUnwrap(String(bytes: try JSONSerialization.data(withJSONObject: exampleLinkRulesJSON),
                                             encoding: .utf8))
        XCTAssertEqual(SellwildLinkRules.parse(text), .none, "an object, not its JSON text")
        XCTAssertEqual(makeConfig(remote: ["linkRules": exampleLinkRulesJSON]).linkRules, exampleLinkRules)
        XCTAssertEqual(makeConfig(remote: ["LINKRULES": exampleLinkRulesJSON]).linkRules, .none,
                       "the key is lower-case only")
        XCTAssertEqual(SellwildConfig(partnerCode: "examplepub").linkRules, .none, "no remote config")
        noReports()
    }

    func testMissingOrMalformedIsNoRule() {
        XCTAssertEqual(SellwildLinkRules.parse(nil), .none)
        XCTAssertEqual(SellwildLinkRules.parse("not json"), .none)
        XCTAssertEqual(SellwildLinkRules.parse([1, 2]), .none)
        XCTAssertEqual(SellwildLinkRules.parse(["dealer": "x", "shop": NSNull()]), .none)
        let onlyShop = SellwildLinkRules.parse(["shop": exampleLinkRulesJSON["shop"] as Any])
        XCTAssertNil(onlyShop.dealer)
        XCTAssertNotNil(onlyShop.shop)
        noReports()
    }

    func testAPartialRuleIsOff() {
        for key in ["hosts", "dataSource", "tagParam", "clickEvent"] {
            XCTAssertNil(with(dealer: [key: nil]).dealer, "dealer without \(key)")
            XCTAssertNil(with(dealer: [key: "  "]).dealer, "dealer with a blank \(key)")
        }
        for key in ["hosts", "dataSource", "clickUrl", "productQuery"] {
            XCTAssertNil(with(shop: [key: nil]).shop, "shop without \(key)")
        }
        XCTAssertNil(with(shop: ["clickUrl": "javascript:alert(1)"]).shop, "the click tracker must be http(s)")
        XCTAssertNil(with(shop: ["productQuery": 5]).shop)
        XCTAssertEqual(with(shop: ["productQuery": ""]).shop?.productQuery, "", "an empty product query is fine")
        XCTAssertNotNil(with(shop: ["clickUrl": " https://clicks.example/c?url= "]).dealer, "the other rule stays")
        XCTAssertEqual(with(shop: ["clickUrl": " https://clicks.example/c?url= "]).shop?.clickUrl,
                       "https://clicks.example/c?url=", "trimmed")
        noReports()
    }

    func testHostsMustAllBeHostNames() {
        XCTAssertEqual(with(dealer: ["hosts": [" Dealer.Example ", "a.b-c.example"]]).dealer?.hosts,
                       ["dealer.example", "a.b-c.example"], "trimmed and lower-cased")
        for bad: Any in ["", 5, "bad host", "x/y", "dealer.example:80", ".dealer.example"] {
            XCTAssertNil(with(dealer: ["hosts": ["dealer.example", bad]]).dealer, "one bad entry: \(bad)")
        }
        XCTAssertNil(with(dealer: ["hosts": []]).dealer)
        XCTAssertNil(with(dealer: ["hosts": "dealer.example"]).dealer, "a list, not text")
    }

    func testDataSourceIsText() {
        XCTAssertEqual(with(dealer: ["dataSource": " 31 "]).dealer?.dataSource, "31")
        XCTAssertNil(with(dealer: ["dataSource": 31]).dealer, "a number is not text")
        XCTAssertNil(with(shop: ["dataSource": 35]).shop)
        XCTAssertNil(with(dealer: ["dataSource": true]).dealer)
    }

    func testTheClickTrackerStartsWithAnHttpLink() {
        XCTAssertNotNil(with(shop: ["clickUrl": "HTTP://clicks.example?url="]).shop)
        for bad in ["https://", "https:///path", "https://?url=", "clicks.example/c?url=", "https:// x"] {
            XCTAssertNil(with(shop: ["clickUrl": bad]).shop, bad)
        }
    }

    func testHostMatching() throws {
        let dealer = try XCTUnwrap(with(dealer: ["hosts": ["dealer.example", "cars.example"]]).dealer)
        for url in ["https://dealer.example", "http://dealer.example/x", "https://www.dealer.example?a=1",
                    "https://a.b.DEALER.example#f", "https://cars.example/1", "HTTPS://Dealer.Example/"] {
            XCTAssertTrue(dealer.owns(url), url)
        }
        for url in ["https://dealer.example:8080/x", "https://user@dealer.example/x", "https://dealerXexample/",
                    "https://dealer.example.evil.example/", "https://notdealer.example/", "ftp://dealer.example/",
                    "//dealer.example/x", "dealer.example", "https://dealer-other.example/car/1"] {
            XCTAssertFalse(dealer.owns(url), url)
        }
        let shop = try XCTUnwrap(exampleLinkRules.shop)
        XCTAssertTrue(shop.owns("https://shop.shop.example/i"))
        XCTAssertFalse(shop.owns("https://dealer.example/i"))
    }
}
