import XCTest
@testable import SellwildSDK

/// Every case of spec/feed-vectors.json, which the web widget's own
/// functions made: the SDK must give the same out for the same in.
final class SellwildFeedVectorsTests: XCTestCase {

    /// The vector sections this file checks. A new section in the file fails
    /// here until it is checked too.
    private static let covered: Set<String> = [
        "fnv1a32", "hashKey", "sliceStart", "stepSlices", "rotationSlice", "everyNth",
        "manifestSliceIds", "manifestSlices", "sliceCountOf", "urls", "localCarLanes",
        "normState", "feedTag", "feedCode", "dealerTaggedUrl", "shopClickUrl",
        "withWidgetUid", "listingUrl", "insertEveryNth", "localCarsIntegration", "sliceStartNoId",
        "envFlag", "slicesShareOf", "onSlicesSide", "joinSlices", "fallbackTag", "bigSlices", "photoOnCdn",
        "sliceReadCode", "nextSlices", "insertShuffled", "titleKey", "carKind", "pickExtraCar"
    ]

    private let never: () -> Double = { XCTFail("rng must not be called"); return 0 }

    func testEverySectionIsChecked() throws {
        let sections = Set(try FeedVectors.load().keys).subtracting(["source"])
        XCTAssertEqual(sections.subtracting(Self.covered), [], "vector sections with no Swift check")
    }

    func testFnv1a32() throws {
        let cases = try FeedVectors.cases("fnv1a32")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let input = try XCTUnwrap(c["in"] as? String)
            XCTAssertEqual(SellwildFeedHash.fnv1a32(input), try number(c["out"]).uint32Value, input)
        }
    }

    func testHashKey() throws {
        for c in try FeedVectors.cases("hashKey") {
            let input = try XCTUnwrap(c["in"] as? String)
            XCTAssertEqual(SellwildFeedHash.hashKey(input), try number(c["out"]).uint32Value, input)
        }
    }

    func testSliceStart() throws {
        for c in try FeedVectors.cases("sliceStart") {
            let count = try number(c["count"]).intValue
            let id = c["readerId"] as? String
            XCTAssertEqual(SellwildFeedSlices.sliceStart(count: count, readerId: id, rng: never),
                           try number(c["out"]).intValue, "\(count) \(id ?? "nil")")
        }
    }

    func testSliceStartNoId() throws {
        for c in try FeedVectors.cases("sliceStartNoId") {
            let rng = try number(c["rng"]).doubleValue
            let count = try number(c["count"]).intValue
            XCTAssertEqual(SellwildFeedSlices.sliceStart(count: count, readerId: nil, rng: { rng }),
                           try number(c["out"]).intValue)
        }
    }

    func testStepSlices() throws {
        for c in try FeedVectors.cases("stepSlices") {
            let out = SellwildFeedSlices.stepSlices(try cast(c["ids"], [String].self),
                                                    start: try number(c["start"]).intValue,
                                                    step: try number(c["step"]).intValue,
                                                    n: try number(c["n"]).intValue)
            XCTAssertEqual(out, try cast(c["out"], [String].self))
        }
    }

    func testRotationSlice() throws {
        for c in try FeedVectors.cases("rotationSlice") {
            let out = SellwildFeedSlices.rotationSlice(slices: try number(c["slices"]).intValue,
                                                       readerId: c["readerId"] as? String,
                                                       nowMs: try number(c["nowMs"]).int64Value, rng: never)
            XCTAssertEqual(out, (c["out"] as? NSNumber)?.intValue)
        }
    }

    func testEveryNth() throws {
        for c in try FeedVectors.cases("everyNth") {
            XCTAssertEqual(SellwildStateSlices.everyNth(try number(c["in"]).doubleValue),
                           try number(c["out"]).intValue)
        }
    }

    func testManifestSliceIds() throws {
        for c in try FeedVectors.cases("manifestSliceIds") {
            XCTAssertEqual(SellwildFeedSlices.manifestSliceIds(c["in"] is NSNull ? nil : c["in"]),
                           try cast(c["out"], [String].self))
        }
    }

    func testManifestSlices() throws {
        for c in try FeedVectors.cases("manifestSlices") {
            let out = SellwildStateSlices.manifestSlices(c["json"], lane: try cast(c["lane"], String.self),
                                                         state: try cast(c["state"], String.self))
            XCTAssertEqual(out, c["out"] as? [String])
        }
    }

    func testSliceCountOf() throws {
        for c in try FeedVectors.cases("sliceCountOf") {
            XCTAssertEqual(SellwildFeedSlices.sliceCountOf(c["in"]), try number(c["out"]).intValue,
                           "\(String(describing: c["in"]))")
        }
    }

    func testUrls() throws {
        let urls = try XCTUnwrap(try FeedVectors.load()["urls"] as? [String: String])
        // Names come from the vectors themselves.
        let manifest = try XCTUnwrap(urls["manifestUrl"])
        let pub = URL(string: manifest)!.deletingPathExtension().lastPathComponent
        let avifFeed = "https://cache.sellwild.com/listings-img-data-sm-avif-\(pub)"
        let webpFeed = "https://cache.sellwild.com/listings-img-data-sm-\(pub)"
        let sliceId = URL(string: try XCTUnwrap(urls["sliceUrlWebp"]))!.lastPathComponent

        XCTAssertEqual(SellwildFeedSlices.cacheBase(avifFeed), urls["cacheBase"])
        XCTAssertEqual(SellwildFeedSlices.manifestUrl(feedUrl: avifFeed, pubCode: pub), manifest)
        XCTAssertEqual(SellwildFeedSlices.sliceUrl(feedUrl: avifFeed, id: sliceId), urls["sliceUrlAvif"])
        XCTAssertEqual(SellwildFeedSlices.sliceUrl(feedUrl: webpFeed, id: sliceId), urls["sliceUrlWebp"])

        let carManifest = URL(string: try XCTUnwrap(urls["carManifestUrl"]))!
        let lane = carManifest.pathComponents[2]
        let state = carManifest.deletingPathExtension().lastPathComponent
        XCTAssertEqual(SellwildStateSlices.carManifestUrl(lane: lane, state: state.uppercased()),
                       urls["carManifestUrl"])
        let carSlice = URL(string: try XCTUnwrap(urls["carSliceUrl"]))!.deletingPathExtension().lastPathComponent
        XCTAssertEqual(SellwildStateSlices.carSliceUrl(lane: lane, id: carSlice), urls["carSliceUrl"])
        XCTAssertEqual(SellwildStateSlices.carSliceLightUrl(lane: lane, id: carSlice), urls["carSliceLightUrl"])
        XCTAssertEqual(SellwildStateSlices.localCarsFileId(lane: lane, state: state.uppercased(), slice: 7),
                       urls["carsFileId"])
        XCTAssertEqual(SellwildStateSlices.localFileId(state: state, slice: 7), urls["localFileId"])
    }

    func testLocalCarLanes() throws {
        for c in try FeedVectors.cases("localCarLanes") {
            let out = SellwildStateSlices.localCarLanes(c["in"] is NSNull ? nil : c["in"])
            let expected = try cast(c["out"], [[String: Any]].self).map {
                SellwildCarLane(lane: try cast($0["lane"], String.self), percent: try number($0["percent"]).doubleValue)
            }
            XCTAssertEqual(out, expected)
        }
    }

    func testLocalCarsIntegration() throws {
        for c in try FeedVectors.cases("localCarsIntegration") {
            let rng = try number(c["rng"]).doubleValue
            let out = try XCTUnwrap(SellwildStateSlices.localCarsIntegration(c["setting"], rng: { rng }))
            let expected = try cast(c["out"], [String: Any].self)
            XCTAssertEqual(out.lane, expected["lane"] as? String, "rng \(rng)")
            XCTAssertEqual(out.baseUrl, expected["baseUrl"] as? String)
            XCTAssertEqual(out.urlTemplate, expected["urlTemplate"] as? String)
            XCTAssertEqual(out.frequency, try number(expected["frequency"]).doubleValue)
            XCTAssertEqual(out.slices, try number(expected["slices"]).intValue)
        }
    }

    func testNormState() throws {
        for c in try FeedVectors.cases("normState") {
            XCTAssertEqual(SellwildLocalizedListings.normState(c["in"]), c["out"] as? String)
        }
    }

    func testFeedTag() throws {
        for c in try FeedVectors.cases("feedTag") {
            let tag = SellwildFeedHash.feedTag(experiment: try cast(c["experiment"], String.self),
                                               arm: try cast(c["arm"], String.self),
                                               rv: try cast(c["rv"], String.self))
            XCTAssertEqual(tag, c["out"] as? String)
        }
    }

    func testFeedCode() throws {
        for c in try FeedVectors.cases("feedCode") {
            XCTAssertEqual(SellwildFeedSlices.feedCode(try cast(c["in"], String.self)), c["out"] as? String)
        }
    }

    func testDealerTaggedUrl() throws {
        let cases = try FeedVectors.cases("dealerTaggedUrl")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let dealer = try XCTUnwrap(try rules(c).dealer, "the case's dealer rule parses")
            let url = SellwildListingLinks.dealerTaggedUrl(try cast(c["url"], String.self),
                                                           partnerCode: try cast(c["partnerCode"], String.self),
                                                           dealer: dealer)
            XCTAssertEqual(url, c["out"] as? String)
        }
    }

    func testShopClickUrl() throws {
        let cases = try FeedVectors.cases("shopClickUrl")
        XCTAssertFalse(cases.isEmpty)
        for c in cases {
            let shop = try XCTUnwrap(try rules(c).shop, "the case's shop rule parses")
            XCTAssertEqual(SellwildListingLinks.shopClickUrl(try cast(c["url"], String.self), shop: shop),
                           c["out"] as? String)
        }
    }

    func testWithWidgetUid() throws {
        for c in try FeedVectors.cases("withWidgetUid") {
            XCTAssertEqual(SellwildListingLinks.withWidgetUid(try cast(c["url"], String.self),
                                                              uid: try cast(c["uid"], String.self)),
                           c["out"] as? String)
        }
    }

    func testListingUrl() throws {
        for c in try FeedVectors.cases("listingUrl") {
            let listing = try makeListing(json: try cast(c["listing"], [String: Any].self))
            let config = try cast(c["config"], [String: Any].self)
            let theme = try cast(c["theme"], [String: Any].self)
            let tag = config.isEmpty ? nil : SellwildFeedTag(swx: config["swx"] as? String,
                                                            swr: config["swr"] as? String,
                                                            swv: config["swv"] as? String, swc: nil,
                                                            rv: config["rv"] as? String)
            let out = SellwildListingLinks.listingUrl(listing, tag: tag,
                                                      partnerCode: try cast(theme["partnerCode"], String.self),
                                                      bhTag: theme["bhTag"] as? String, rules: try rules(c))
            XCTAssertEqual(out.url, c["out"] as? String, listing.id)
        }
    }

    func testInsertEveryNth() throws {
        for c in try FeedVectors.cases("insertEveryNth") {
            let out = SellwildStateSlices.insertEveryNth(try cast(c["primary"], [String].self),
                                                          try cast(c["secondary"], [String].self),
                                                          everyN: try number(c["everyN"]).intValue, id: { $0 })
            XCTAssertEqual(out, try cast(c["out"], [String].self))
        }
    }

    /// The `linkRules` a case was made under; every link case carries them.
    private func rules(_ c: [String: Any], file: StaticString = #filePath,
                       line: UInt = #line) throws -> SellwildLinkRules {
        let raw = try cast(c["linkRules"], [String: Any].self, file: file, line: line)
        let rules = SellwildLinkRules.parse(raw)
        XCTAssertNotNil(rules.dealer, "dealer rule", file: file, line: line)
        XCTAssertNotNil(rules.shop, "shop rule", file: file, line: line)
        return rules
    }

    /// A vector value as `T`; fails the test (no trap) when it is not one.
    private func cast<T>(_ value: Any?, _: T.Type = T.self,
                         file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(value as? T, "vector value is not \(T.self)", file: file, line: line)
    }

    private func number(_ value: Any?, file: StaticString = #filePath, line: UInt = #line) throws -> NSNumber {
        try cast(value, NSNumber.self, file: file, line: line)
    }
}

/// The slices' and cars' vectors.
extension SellwildFeedVectorsTests {

    func testInsertShuffled() throws {
        for c in try FeedVectors.cases("insertShuffled") {
            let rng = try number(c["rng"]).doubleValue
            let out = SellwildStateSlices.insertShuffled(try cast(c["primary"], [String].self),
                                                         try cast(c["secondary"], [String].self),
                                                         everyN: try number(c["everyN"]).intValue, rng: { rng },
                                                         id: { $0 })
            XCTAssertEqual(out, try cast(c["out"], [String].self), "rng \(rng)")
        }
    }

    // MARK: Which readers see slices, and the feed they make

    func testEnvFlag() throws {
        for c in try FeedVectors.cases("envFlag") {
            let value = c["in"].flatMap { $0 is NSNull ? nil : $0 }
            XCTAssertEqual(SellwildFeedSlices.isOn(value.map { ["SLICES": $0] }), try cast(c["out"], Bool.self),
                           "\(String(describing: value))")
        }
    }

    func testSlicesShareOf() throws {
        for c in try FeedVectors.cases("slicesShareOf") {
            XCTAssertEqual(SellwildFeedSlices.slicesShareOf(c["in"]), try number(c["out"]).intValue,
                           "\(String(describing: c["in"]))")
        }
    }

    func testOnSlicesSide() throws {
        for c in try FeedVectors.cases("onSlicesSide") {
            let uid = c["uid"] as? String
            let random = try number(c["random"]).doubleValue
            let out = try cast(c["out"], Bool.self)
            XCTAssertEqual(SellwildFeedSlices.onSlicesSide(share: c["share"], uid: uid, random: random), out, "\(c)")
            let loader = SellwildFeedLoader(fetcher: StubFetcher(), reporter: nil, uid: uid, shareRoll: random)
            var remote: [String: Any] = ["SLICES": true]
            remote["SLICES_SHARE"] = c["share"]
            XCTAssertEqual(loader.readsSlices(remote), out, "\(c)")
            XCTAssertFalse(loader.readsSlices(["SLICES_SHARE": 100]), "the share turns nothing on")
        }
    }

    func testJoinSlices() throws {
        for c in try FeedVectors.cases("joinSlices") {
            let slices = try cast(c["slices"], [[String: Any]].self).map {
                SellwildFeedSlices.SliceFile(id: try cast($0["id"], String.self), listings: $0["listings"] as? [String],
                                             rv: $0["rv"] as? String)
            }
            let expected = try cast(c["out"], [String: Any].self)
            let tag = try cast(expected["tag"], [String: String].self)
            let out = SellwildFeedSlices.joinSlices(slices, rv: c["rv"] as? String,
                                                    code: try cast(tag["swc"], String.self), id: { $0 })
            XCTAssertEqual(out.listings, expected["ids"] as? [String])
            XCTAssertEqual(out.listings.compactMap { out.origins[$0] }, expected["slices"] as? [String])
            assertTag(out.tag, tag)
        }
    }

    func testFallbackTag() throws {
        for c in try FeedVectors.cases("fallbackTag") {
            let reason = try XCTUnwrap(SellwildSliceMissReason(rawValue: try cast(c["reason"], String.self)))
            assertTag(.fallback(code: try cast(c["code"], String.self), reason: reason),
                      try cast(c["out"], [String: String].self))
        }
    }

    private func assertTag(_ tag: SellwildFeedTag, _ expected: [String: String], line: UInt = #line) {
        XCTAssertEqual(tag, SellwildFeedTag(swx: expected["swx"], swr: expected["swr"], swv: expected["swv"],
                                            swc: expected["swc"], rv: nil), line: line)
    }

    // MARK: Cars

    func testBigSlices() throws {
        for c in try FeedVectors.cases("bigSlices") {
            XCTAssertEqual(SellwildStateSlices.bigSlices(c["in"]), try cast(c["out"], Bool.self), "\(c)")
        }
    }

    func testPhotoOnCdn() throws {
        for c in try FeedVectors.cases("photoOnCdn") {
            XCTAssertEqual(SellwildStateSlices.photoOnCdn(try cast(c["in"], String.self)), c["out"] as? String)
        }
    }

    func testSliceReadCode() throws {
        for c in try FeedVectors.cases("sliceReadCode") {
            // The file's reply as the feed's own fetcher reads it.
            let status = (c["answer"] as? NSNumber)?.intValue
            let url = try XCTUnwrap(URL(string: "https://cache.example/s.json"))
            let reply = status.flatMap {
                HTTPURLResponse(url: url, statusCode: $0, httpVersion: nil, headerFields: nil)
            }
            let body = Data((try cast(c["json"], Bool.self) ? "{}" : "<html>").utf8)
            let outcome = SellwildURLSessionFetcher.outcome(
                data: body, response: reply, error: status == nil ? URLError(.networkConnectionLost) : nil)
            XCTAssertEqual(SellwildStateSlices.readCode(outcome, stage: try cast(c["stage"], String.self)) ?? "ok",
                           c["out"] as? String, "\(c)")
        }
    }

    func testNextSlices() throws {
        for c in try FeedVectors.cases("nextSlices") {
            XCTAssertEqual(SellwildHouseCarsPick.nextSlices((c["slice"] as? NSNumber)?.intValue,
                                                            slices: try number(c["slices"]).intValue,
                                                            count: try number(c["count"]).intValue),
                           c["out"] as? [Int], "\(c)")
        }
    }

    func testTitleKeyAndCarKind() throws {
        for c in try FeedVectors.cases("titleKey") {
            XCTAssertEqual(SellwildHouseCarsPick.titleKey(c["in"] as? String), c["out"] as? String)
        }
        for c in try FeedVectors.cases("carKind") {
            XCTAssertEqual(SellwildHouseCarsPick.carKind(c["in"] as? String), c["out"] as? String)
        }
    }

    func testPickExtraCar() throws {
        for c in try FeedVectors.cases("pickExtraCar") {
            let cars = try cast(c["cars"], [[String: Any]].self).map { car in
                try makeListing(try cast(car["id"], String.self), [
                    "title": try cast(car["title"], String.self),
                    "photos": try cast(car["photo"], Bool.self) ? [["url": "https://img.example/a.jpg"]] : []
                ])
            }
            let page = try cast(c["page"], [String: [String]].self)
            let set = { (key: String) in Set(page[key] ?? []) }
            let pick = SellwildHouseCarsPick.pickExtraCar(cars, page: .init(
                ids: set("ids"), titles: set("titles"), kinds: set("kinds"), neighborKinds: set("neighborKinds")))
            XCTAssertEqual(pick?.id, c["out"] as? String)
        }
    }
}
