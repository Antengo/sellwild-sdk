import XCTest
@testable import SellwildSDK

/// `colorMode` on a real feed view, plus the rules behind it.
final class SellwildColorModeTests: XCTestCase {
    private let black = UIColor(red: 0, green: 0, blue: 0, alpha: 1)
    private let white = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
    private var window: UIWindow!

    override func tearDown() {
        window = nil
        super.tearDown()
    }

    /// A laid-out feed. Its config keeps the default black title.
    private func makeFeed(background: String?, system: UIUserInterfaceStyle = .light) -> SellwildFeedView {
        var config = SellwildConfig(partnerCode: "acme")
        config.bgColor = background
        let feed = SellwildFeedView(config: config)
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.overrideUserInterfaceStyle = system
        window.isHidden = false
        feed.frame = window.bounds
        window.addSubview(feed)
        window.layoutIfNeeded()
        return feed
    }

    private func color(of text: String, in view: UIView) -> UIColor? {
        if let label = view as? UILabel, label.text == text { return label.textColor }
        return view.subviews.lazy.compactMap { self.color(of: text, in: $0) }.first
    }

    private func title(_ feed: SellwildFeedView) -> UIColor? { color(of: "Marketplace", in: feed) }

    func testUnsetChangesNothingOnAnyBackground() {
        for background in [nil, "#0A1F3D", "#FFFFFF", "#00000033"] {
            for system in [UIUserInterfaceStyle.light, .dark] {
                let feed = makeFeed(background: background, system: system)
                XCTAssertEqual(title(feed), black, "background \(background ?? "nil")")
                XCTAssertEqual(color(of: "Powered by Sellwild", in: feed),
                               UIColor(red: 0, green: 0x66 / 255, blue: 0xcc / 255, alpha: 1))
            }
        }
    }

    func testLightAndDarkIgnoreTheDevice() {
        let feed = makeFeed(background: "#00000033", system: .light)
        feed.colorMode = .dark
        XCTAssertEqual(title(feed), SellwildTextContrast.lightText)
        window.overrideUserInterfaceStyle = .dark
        window.layoutIfNeeded()
        feed.colorMode = .light
        XCTAssertEqual(title(feed), black)
    }

    func testSystemFollowsTheDevice() {
        let feed = makeFeed(background: "#00000000", system: .dark)
        feed.colorMode = .system
        XCTAssertEqual(title(feed), SellwildTextContrast.lightText)

        // The device switches while the feed is on screen.
        window.overrideUserInterfaceStyle = .light
        window.layoutIfNeeded()
        XCTAssertEqual(title(feed), black)
    }

    func testSettingItBackRestoresTheConfiguredColor() {
        let feed = makeFeed(background: "#0A1F3D")
        feed.colorMode = .dark
        XCTAssertEqual(title(feed), SellwildTextContrast.lightText)
        feed.colorMode = .unspecified
        XCTAssertEqual(title(feed), black)
    }

    func testSolidBackgroundDecides() {
        let feed = makeFeed(background: "#FFFFFF")
        feed.colorMode = .dark
        XCTAssertEqual(title(feed), black)
    }

    func testModeSurvivesANewConfig() {
        let feed = makeFeed(background: "#FFFFFF")
        feed.colorMode = .dark
        var next = SellwildConfig(partnerCode: "acme")
        next.bgColor = "#0A1F3D"
        feed.update(config: next)
        window.layoutIfNeeded()
        XCTAssertEqual(title(feed), SellwildTextContrast.lightText)
    }

    func testModeRules() {
        XCTAssertEqual(SellwildColorMode.system.isDark(.dark), true)
        XCTAssertEqual(SellwildColorMode.system.isDark(.light), false)
        XCTAssertNil(SellwildColorMode.system.isDark(.unspecified))
        XCTAssertNil(SellwildColorMode.unspecified.isDark(.dark))
    }

    func testContrastMatchesWCAGReferenceValues() {
        XCTAssertEqual(SellwildTextContrast.contrast(black, white), 21, accuracy: 0.01)
        XCTAssertEqual(SellwildTextContrast.contrast(white, white), 1, accuracy: 0.01)
    }
}
