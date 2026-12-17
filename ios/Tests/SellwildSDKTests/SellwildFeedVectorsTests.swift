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
        "normState", "feedTag", "feedCode", "lotlinxTaggedUrl", "tradedoublerClickUrl",
        "withWidgetUid", "listingUrl", "insertEveryNth", "localCarsIntegration", "sliceStartNoId",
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
            XCTAssertEqual(SellwildFeedHash.fnv1a32(input), (c["out"] as! NSNumber).uint32Value, input)
        }
    }

    func testHashKey() throws {
        for c in try FeedVectors.cases("hashKey") {
            let input = try XCTUnwrap(c["in"] as? String)
            XCTAssertEqual(SellwildFeedHash.hashKey(input), (c["out"] as! NSNumber).uint32Value, input)
        }
    }

    func testSliceStart() throws {
        for c in try FeedVectors.cases("sliceStart") {
            let count = (c["count"] as! NSNumber).intValue
            let id = c["readerId"] as? String
            XCTAssertEqual(SellwildFeedSlices.sliceStart(count: count, readerId: id, rng: never),
                           (c["out"] as! NSNumber).intValue, "\(count) \(id ?? "nil")")
        }
    }

    func testSliceStartNoId() throws {
        for c in try FeedVectors.cases("sliceStartNoId") {
            let rng = (c["rng"] as! NSNumber).doubleValue
            XCTAssertEqual(SellwildFeedSlices.sliceStart(count: (c["count"] as! NSNumber).intValue, readerId: nil, rng: { rng }),
                           (c["out"] as! NSNumber).intValue)
        }
    }

    func testStepSlices() throws {
        for c in try FeedVectors.cases("stepSlices") {
            let out = SellwildFeedSlices.stepSlices(c["ids"] as! [String], start: (c["start"] as! NSNumber).intValue,
                                                    step: (c["step"] as! NSNumber).intValue, n: (c["n"] as! NSNumber).intValue)
            XCTAssertEqual(out, c["out"] as! [String])
        }
    }

    func testRotationSlice() throws {
        for c in try FeedVectors.cases("rotationSlice") {
            let out = SellwildFeedSlices.rotationSlice(slices: (c["slices"] as! NSNumber).intValue, readerId: c["readerId"] as? String,
                                                       nowMs: (c["nowMs"] as! NSNumber).int64Value, rng: never)
            XCTAssertEqual(out, (c["out"] as? NSNumber)?.intValue)
        }
    }

    func testEveryNth() throws {
        for c in try FeedVectors.cases("everyNth") {
            XCTAssertEqual(SellwildStateSlices.everyNth((c["in"] as! NSNumber).doubleValue), (c["out"] as! NSNumber).intValue)
        }
    }

    func testManifestSliceIds() throws {
        for c in try FeedVectors.cases("manifestSliceIds") {
            XCTAssertEqual(SellwildFeedSlices.manifestSliceIds(c["in"] is NSNull ? nil : c["in"]), c["out"] as! [String])
        }
    }

    func testManifestSlices() throws {
        for c in try FeedVectors.cases("manifestSlices") {
            let out = SellwildStateSlices.manifestSlices(c["json"], lane: c["lane"] as! String, state: c["state"] as! String)
            XCTAssertEqual(out, c["out"] as? [String])
        }
    }

    func testSliceCountOf() throws {
        for c in try FeedVectors.cases("sliceCountOf") {
            XCTAssertEqual(SellwildFeedSlices.sliceCountOf(c["in"]), (c["out"] as! NSNumber).intValue, "\(String(describing: c["in"]))")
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
        XCTAssertEqual(SellwildStateSlices.carManifestUrl(lane: lane, state: state.uppercased()), urls["carManifestUrl"])
        let carSlice = URL(string: try XCTUnwrap(urls["carSliceUrl"]))!.deletingPathExtension().lastPathComponent
        XCTAssertEqual(SellwildStateSlices.carSliceUrl(lane: lane, id: carSlice), urls["carSliceUrl"])
        XCTAssertEqual(SellwildStateSlices.localCarsFileId(lane: lane, state: state.uppercased(), slice: 7), urls["carsFileId"])
        XCTAssertEqual(SellwildStateSlices.localFileId(state: state, slice: 7), urls["localFileId"])
    }

    func testLocalCarLanes() throws {
        for c in try FeedVectors.cases("localCarLanes") {
            let out = SellwildStateSlices.localCarLanes(c["in"] is NSNull ? nil : c["in"])
            let expected = (c["out"] as! [[String: Any]]).map {
                SellwildCarLane(lane: $0["lane"] as! String, percent: ($0["percent"] as! NSNumber).doubleValue)
            }
            XCTAssertEqual(out, expected)
        }
    }

    func testLocalCarsIntegration() throws {
        for c in try FeedVectors.cases("localCarsIntegration") {
            let rng = (c["rng"] as! NSNumber).doubleValue
            let out = try XCTUnwrap(SellwildStateSlices.localCarsIntegration(c["setting"], rng: { rng }))
            let expected = c["out"] as! [String: Any]
            XCTAssertEqual(out.lane, expected["lane"] as? String, "rng \(rng)")
            XCTAssertEqual(out.baseUrl, expected["baseUrl"] as? String)
            XCTAssertEqual(out.urlTemplate, expected["urlTemplate"] as? String)
            XCTAssertEqual(out.frequency, (expected["frequency"] as! NSNumber).doubleValue)
            XCTAssertEqual(out.slices, (expected["slices"] as! NSNumber).intValue)
        }
    }

    func testNormState() throws {
        for c in try FeedVectors.cases("normState") {
            XCTAssertEqual(SellwildLocalizedListings.normState(c["in"]), c["out"] as? String)
        }
    }

    func testFeedTag() throws {
        for c in try FeedVectors.cases("feedTag") {
            XCTAssertEqual(SellwildFeedHash.feedTag(experiment: c["experiment"] as! String, arm: c["arm"] as! String, rv: c["rv"] as! String),
                           c["out"] as? String)
        }
    }

    func testFeedCode() throws {
        for c in try FeedVectors.cases("feedCode") {
            XCTAssertEqual(SellwildFeedSlices.feedCode(c["in"] as! String), c["out"] as? String)
        }
    }

    func testDealerTaggedUrl() throws {
        for c in try FeedVectors.cases("lotlinxTaggedUrl") {
            XCTAssertEqual(SellwildListingLinks.lotlinxTaggedUrl(c["url"] as! String, partnerCode: c["partnerCode"] as! String),
                           c["out"] as? String)
        }
    }

    func testAffiliateClickUrl() throws {
        for c in try FeedVectors.cases("tradedoublerClickUrl") {
            XCTAssertEqual(SellwildListingLinks.tradedoublerClickUrl(c["url"] as! String, site: c["site"] as! String),
                           c["out"] as? String)
        }
    }

    func testWithWidgetUid() throws {
        for c in try FeedVectors.cases("withWidgetUid") {
            XCTAssertEqual(SellwildListingLinks.withWidgetUid(c["url"] as! String, uid: c["uid"] as! String), c["out"] as? String)
        }
    }

    func testListingUrl() throws {
        for c in try FeedVectors.cases("listingUrl") {
            let listing = makeListing(json: c["listing"] as! [String: Any])
            let config = c["config"] as! [String: Any]
            let theme = c["theme"] as! [String: Any]
            let tag = config.isEmpty ? nil : SellwildFeedTag(swx: config["swx"] as? String, swr: config["swr"] as? String,
                                                            swv: config["swv"] as? String, swc: nil, rv: config["rv"] as? String)
            let out = SellwildListingLinks.listingUrl(listing, tag: tag, partnerCode: theme["partnerCode"] as! String,
                                                      bhTag: theme["bhTag"] as? String)
            XCTAssertEqual(out.url, c["out"] as? String, listing.id)
        }
    }

    func testInsertEveryNth() throws {
        for c in try FeedVectors.cases("insertEveryNth") {
            let out = SellwildStateSlices.insertEveryNth(c["primary"] as! [String], c["secondary"] as! [String],
                                                          everyN: (c["everyN"] as! NSNumber).intValue, id: { $0 })
            XCTAssertEqual(out, c["out"] as! [String])
        }
    }
}
