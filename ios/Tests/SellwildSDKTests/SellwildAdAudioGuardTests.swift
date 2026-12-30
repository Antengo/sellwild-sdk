import XCTest
import UIKit
import WebKit
@testable import SellwildSDK

/// Unit tests for the best-effort ad audio guard: the remote-config gate, the
/// WKWebView subtree traversal, and the mute-shim contents. (The actual muting
/// needs a live creative, so it's verified on-device, not here.)
final class SellwildAdAudioGuardTests: XCTestCase {

    // MARK: isEnabled

    func testEnabledByDefault() throws {
        XCTAssertTrue(SellwildAdAudioGuard.isEnabled(remoteValues: nil))
        XCTAssertTrue(SellwildAdAudioGuard.isEnabled(remoteValues: try AppConfigFactory.remote(["CODE": "acme"])))
    }

    func testDisableViaRemoteFlag() throws {
        XCTAssertFalse(SellwildAdAudioGuard.isEnabled(remoteValues: try AppConfigFactory.remote(["MOBILE_AD_MUTE_AUTOPLAY": false])))
        XCTAssertFalse(SellwildAdAudioGuard.isEnabled(remoteValues: try AppConfigFactory.remote(["MOBILE_AD_MUTE_AUTOPLAY": "off"])))
        XCTAssertFalse(SellwildAdAudioGuard.isEnabled(remoteValues: try AppConfigFactory.remote(["MOBILE_AD_MUTE_AUTOPLAY": 0])))
        XCTAssertTrue(SellwildAdAudioGuard.isEnabled(remoteValues: try AppConfigFactory.remote(["MOBILE_AD_MUTE_AUTOPLAY": true])))
    }

    // MARK: webViews(in:)

    func testFindsNestedWebViews() {
        let root = UIView()
        let mid = UIView()
        root.addSubview(mid)
        let deepWebView = WKWebView()
        mid.addSubview(deepWebView)
        let siblingWebView = WKWebView()
        root.addSubview(siblingWebView)
        // A non-webview leaf shouldn't be collected.
        root.addSubview(UILabel())

        let found = SellwildAdAudioGuard.webViews(in: root)
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found.contains(deepWebView))
        XCTAssertTrue(found.contains(siblingWebView))
    }

    func testRootItselfIsIncludedWhenItIsAWebView() {
        let webView = WKWebView()
        XCTAssertEqual(SellwildAdAudioGuard.webViews(in: webView).count, 1)
    }

    func testNoWebViewsReturnsEmpty() {
        let root = UIView()
        root.addSubview(UIView())
        root.addSubview(UILabel())
        XCTAssertTrue(SellwildAdAudioGuard.webViews(in: root).isEmpty)
    }

    // MARK: mute shim

    func testMuteScriptForcesMuteAndObservesMedia() {
        let js = SellwildAdAudioGuard.muteScript
        XCTAssertTrue(js.contains("HTMLMediaElement"))
        XCTAssertTrue(js.contains("muted = true"))
        XCTAssertTrue(js.contains("MutationObserver"))
        XCTAssertTrue(js.contains("__swAudioGuard"))   // idempotency guard
        XCTAssertTrue(js.contains("video, audio"))
    }

    /// The observer's callback writes the `muted` attribute. If the observer
    /// also watched that attribute, each write would queue another callback
    /// and the page would never get to run anything else.
    func testMuteScriptObserverCannotTriggerItself() {
        let js = SellwildAdAudioGuard.muteScript
        XCTAssertTrue(js.contains("attributeFilter: ['src','autoplay']"))
        XCTAssertFalse(js.contains("'autoplay','muted'"))
        XCTAssertTrue(js.contains("if (!m.hasAttribute('muted')) m.setAttribute('muted','')"))
    }
}
