import XCTest
@testable import SellwildSDK

final class SellwildRemoteConfigTests: XCTestCase {

    func testApplyPopulatesIdentityFields() throws {
        let base = SellwildConfig(partnerCode: "acme")
        let raw = try AppConfigFactory.remote([
            "CODE": "acme",
            "SLUG": "acme-main",
            "NAME": "Acme",
            "LISTINGS": "https://cache.sellwild.com/listings-img-data-sm",
        ])
        let merged = SellwildSDK.apply(raw, to: base)
        XCTAssertEqual(merged.partnerCode, "acme")
        XCTAssertEqual(merged.slug, "acme-main")
        XCTAssertEqual(merged.name, "Acme")
        XCTAssertEqual(
            merged.listingsUrl,
            "https://cache.sellwild.com/listings-img-data-sm"
        )
    }

    func testApplyAcceptsIabCatsAsArrayOrCommaSeparatedString() {
        let base = SellwildConfig(partnerCode: "acme")
        XCTAssertEqual(SellwildSDK.apply(["IAB_CATS": "IAB15"], to: base).iabCats, ["IAB15"])
        XCTAssertEqual(SellwildSDK.apply(["IAB_CATS": " IAB15, IAB19 ,,"], to: base).iabCats, ["IAB15", "IAB19"])
        XCTAssertEqual(SellwildSDK.apply(["IAB_CATS": ["IAB15", "IAB19"]], to: base).iabCats, ["IAB15", "IAB19"])
    }

    func testApplyPopulatesAdZonesAndRefresh() throws {
        let base = SellwildConfig(partnerCode: "acme")
        let raw = try AppConfigFactory.remote([
            "MOBILE_ZID": ["12345", "67890"],
            // AD_REFRESH_INTERVAL is milliseconds (matches web + CMS); iOS stores
            // it as seconds, so 30000 ms → 30.0 s.
            "AD_REFRESH_INTERVAL": 30000.0,
            "ENABLE_INTERSTITIAL": true,
            "INTERSTITIALS_PER_SESSION": 2,
        ])
        let merged = SellwildSDK.apply(raw, to: base)
        XCTAssertEqual(merged.mobileZids, ["12345", "67890"])
        XCTAssertEqual(merged.adRefreshInterval, 30.0)
        XCTAssertTrue(merged.enableInterstitial)
        XCTAssertEqual(merged.interstitialsPerSession, 2)
    }

    func testApplyReadsRefreshNumbersSentAsText() {
        let base = SellwildConfig(partnerCode: "example")
        let merged = SellwildSDK.apply([
            "AD_REFRESH_MAX": "5",
            "AD_REFRESH_MAX_MOBILE": " 3 ",
            "AD_REFRESH_INTERVAL": "30000",
            "MAX_FAILED_AUCTIONS": "10"
        ], to: base)
        XCTAssertEqual(merged.adRefreshMax, 5)
        XCTAssertEqual(merged.adRefreshMaxMobile, 3)
        XCTAssertEqual(merged.adRefreshInterval, 30.0)
        XCTAssertEqual(merged.maxFailedAuctions, 10)
    }

    func testApplyStillReadsRefreshNumbers() {
        let base = SellwildConfig(partnerCode: "example")
        let merged = SellwildSDK.apply([
            "AD_REFRESH_MAX": 5,
            "AD_REFRESH_MAX_MOBILE": 3,
            "AD_REFRESH_INTERVAL": 30000,
            "MAX_FAILED_AUCTIONS": 10
        ], to: base)
        XCTAssertEqual(merged.adRefreshMax, 5)
        XCTAssertEqual(merged.adRefreshMaxMobile, 3)
        XCTAssertEqual(merged.adRefreshInterval, 30.0)
        XCTAssertEqual(merged.maxFailedAuctions, 10)
    }

    func testApplyKeepsDefaultsForRefreshValuesThatAreNotNumbers() {
        let base = SellwildConfig(partnerCode: "example")
        let merged = SellwildSDK.apply([
            "AD_REFRESH_MAX": "many",
            "AD_REFRESH_MAX_MOBILE": true,
            "AD_REFRESH_INTERVAL": "",
            "MAX_FAILED_AUCTIONS": ["3"]
        ], to: base)
        XCTAssertEqual(merged.adRefreshMax, base.adRefreshMax)
        XCTAssertEqual(merged.adRefreshMaxMobile, base.adRefreshMaxMobile)
        XCTAssertEqual(merged.adRefreshInterval, base.adRefreshInterval)
        XCTAssertEqual(merged.maxFailedAuctions, base.maxFailedAuctions)
    }

    func testApplyPopulatesAppIdentity() throws {
        let base = SellwildConfig(partnerCode: "acme")
        let raw = try AppConfigFactory.remote([
            "APP_BUNDLE_ID": "com.example.acme.android",
            "APP_STORE_URL": "https://apps.apple.com/app/id123",
        ])
        let merged = SellwildSDK.apply(raw, to: base)
        XCTAssertEqual(merged.appBundleId, "com.example.acme.android")
        XCTAssertEqual(merged.appStoreUrl, "https://apps.apple.com/app/id123")
    }

    func testApplyIgnoresUnknownKeys() throws {
        let base = SellwildConfig(partnerCode: "acme")
        let raw = try AppConfigFactory.remote(["CODE": "acme", "FUTURE_FEATURE_FLAG": true])
        let merged = SellwildSDK.apply(raw, to: base)
        XCTAssertEqual(merged.partnerCode, "acme")
    }

    func testEffectiveListingsUrlFallsBackWhenUnset() {
        let config = SellwildConfig(partnerCode: "acme")
        XCTAssertNil(config.listingsUrl)
        // With no explicit listingsUrl, the SDK falls back to the general
        // listings cache (not a partner-scoped URL).
        XCTAssertEqual(
            config.effectiveListingsUrl,
            "https://cache.sellwild.com/listings-img-data-sm"
        )
        XCTAssertEqual(config.effectiveListingsUrl, SellwildConfig.defaultListingsCacheURL)
    }

    func testEffectiveListingsUrlPrefersExplicitValue() {
        var config = SellwildConfig(partnerCode: "acme")
        config.listingsUrl = "https://custom.example.com/listings"
        XCTAssertEqual(config.effectiveListingsUrl, "https://custom.example.com/listings")
    }

    func testPartnerCodeOnlyInitializerCompiles() {
        let config = SellwildConfig(partnerCode: "acme")
        XCTAssertEqual(config.partnerCode, "acme")
        XCTAssertNil(config.listingsUrl)
    }

    /// Verifies remote-config passthrough: arbitrary CDN keys (including
    /// bidders the SDK was never built to know about — BIDDER2, BIDDER4, BIDDER7)
    /// must surface via `remoteValues` so native surfaces can read them
    /// without an SDK release.
    func testRemoteJSONExposesUnmappedKeys() throws {
        var config = SellwildConfig(partnerCode: "acme")
        let payload = try AppConfigFactory.remote([
            "CODE": "acme",
            "BIDDER2": ["cid": "cid-1"],
            "BIDDER4": ["tagId": "tag-1"],
            "BIDDER7": ["tagid": 12345],
            "BIDDER8": ["pubId": "abc"],
            "BIDDER9": ["placementId": "placement-1"],
        ])
        config.remoteJSON = try JSONSerialization.data(withJSONObject: payload)

        let values = try XCTUnwrap(config.remoteValues)
        XCTAssertEqual((values["BIDDER2"] as? [String: Any])?["cid"] as? String, "cid-1")
        XCTAssertEqual((values["BIDDER4"] as? [String: Any])?["tagId"] as? String, "tag-1")
        XCTAssertEqual((values["BIDDER7"] as? [String: Any])?["tagid"] as? Int, 12345)
        XCTAssertNotNil(values["BIDDER8"])
        XCTAssertNotNil(values["BIDDER9"])
    }
}
