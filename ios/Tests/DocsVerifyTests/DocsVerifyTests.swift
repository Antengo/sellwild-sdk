// DocsVerifyTests.swift
// Compiles every Swift code block from docs-site/guide/quick-start.md and
// docs-site/guide/ios.md verbatim (wrapped in the minimum context the docs
// imply: a namespace enum for type declarations, a function body for
// statements, a conforming class for delegate methods). The point is to catch
// doc snippets that don't compile against the real SDK, not to exercise
// behaviour. `import` lines in a block are hoisted to the top of this file.
//
// Regenerate this file whenever a Swift block in those pages changes.

import XCTest
import UIKit
import SwiftUI
import SellwildSDK

final class DocsVerifyTests: XCTestCase {
    func testCompilesOK() { XCTAssertTrue(true) }
}

// ─────────────────────────────────────────────────────────────────────────
// quick-start.md, block 1 (L32) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsQuickStart_b01_L32 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    final class FeedViewController: UIViewController, SellwildFeedViewDelegate {
        private var feedView: SellwildFeedView?

        override func viewDidLoad() {
            super.viewDidLoad()
            Task {
                let config = await SellwildSDK.configure(
                    partnerCode: "YOUR_PARTNER_CODE",
                    slug: "YOUR_APP_SLUG"
                )
                let feed = SellwildFeedView(config: config)
                feed.delegate = self
                feed.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(feed)
                NSLayoutConstraint.activate([
                    feed.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                    feed.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    feed.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    feed.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                ])
                feed.load()
                feedView = feed
            }
        }

        func sellwildFeed(_ feed: SellwildFeedView, didFailWithError message: String) {
            print("Feed error: \(message)")
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// quick-start.md, block 2 (L69) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsQuickStart_b02_L69 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    struct MarketplaceScreen: View {
        @State private var config: SellwildConfig?

        var body: some View {
            Group {
                if let config {
                    SellwildFeed(
                        config: config,
                        onListingTap: { _ in false }, // false: the SDK opens the listing
                        onError: { message in print("Feed error: \(message)") }
                    )
                } else {
                    ProgressView()
                }
            }
            .task {
                config = await SellwildSDK.configure(
                    partnerCode: "YOUR_PARTNER_CODE",
                    slug: "YOUR_APP_SLUG"
                )
            }
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// quick-start.md, block 3 (L104) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsQuickStart_b03_L104 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    final class BannerViewController: UIViewController {
        private var adView: SellwildAdView?

        override func viewDidLoad() {
            super.viewDidLoad()
            Task {
                let config = await SellwildSDK.configure(
                    partnerCode: "YOUR_PARTNER_CODE",
                    slug: "YOUR_APP_SLUG"
                )
                let ad = SellwildAdView(config: config, adSize: .mrec300x250, zoneId: "YOUR_ZONE_ID")
                ad.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(ad)
                NSLayoutConstraint.activate([
                    ad.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                    ad.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                    ad.widthAnchor.constraint(equalToConstant: 300),
                    ad.heightAnchor.constraint(equalToConstant: 250),
                ])
                ad.load()
                adView = ad
            }
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// quick-start.md, block 4 (L136) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsQuickStart_b04_L136 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    struct BannerSlot: View {
        let config: SellwildConfig

        var body: some View {
            SellwildAdBanner(
                config: config,
                adSize: .mrec300x250,
                zoneId: "YOUR_ZONE_ID",
                onError: { error in print("Ad error: \(error.localizedDescription)") }
            )
            .frame(width: 300, height: 250)
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 1 (L28): Package.swift manifest fragment.
// Skipped: manifest syntax, not app code.
// ─────────────────────────────────────────────────────────────────────────

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 2 (L104)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b02_L104 {
    static func run() async {
        // VERBATIM BEGIN ──────────────────────────────────────────────────
        let config = await SellwildSDK.configure(
            partnerCode: "YOUR_PARTNER_CODE",
            slug: "YOUR_APP_SLUG"
        ) { c in
            c.appBundleId = "com.example.myapp"
            c.appStoreUrl = "https://apps.apple.com/app/id1234567890"
            c.geo = SellwildGeo(country: "USA", state: "NY", zip: "10001")
            #if DEBUG
            c.debug = true
            #endif
        }
        // VERBATIM END ────────────────────────────────────────────────────
        _ = config
    }
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 3 (L141) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b03_L141 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    final class FeedViewController: UIViewController, SellwildFeedViewDelegate {
        private let config: SellwildConfig
        private lazy var feedView = SellwildFeedView(config: config)

        init(config: SellwildConfig) {
            self.config = config
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidLoad() {
            super.viewDidLoad()
            feedView.delegate = self
            feedView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(feedView)
            NSLayoutConstraint.activate([
                feedView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                feedView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                feedView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                feedView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            feedView.load()
        }

        func sellwildFeed(_ feed: SellwildFeedView, didBecomeReadyWithListingCount count: Int) {
            print("Feed showing \(count) listings")
        }

        func sellwildFeed(_ feed: SellwildFeedView, didFailWithError message: String) {
            print("Feed error: \(message)")
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 4 (L184) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b04_L184 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    struct MarketplaceView: View {
        let config: SellwildConfig

        var body: some View {
            SellwildFeed(
                config: config,
                onListingTap: { _ in false },
                onAdImpression: { zoneId in print("Ad rendered in \(zoneId)") },
                onAdClicked: { zoneId in print("Ad clicked in \(zoneId)") },
                onLoad: { print("Feed loaded") },
                onError: { message in print("Feed error: \(message)") }
            )
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 5 (L210) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b05_L210 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    final class ArticleViewController: UIViewController, SellwildFeedViewDelegate {
        private let config: SellwildConfig
        private let scrollView = UIScrollView()
        private let stack = UIStackView()

        init(config: SellwildConfig) {
            self.config = config
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidLoad() {
            super.viewDidLoad()
            stack.axis = .vertical
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(scrollView)
            scrollView.addSubview(stack)
            NSLayoutConstraint.activate([
                scrollView.topAnchor.constraint(equalTo: view.topAnchor),
                scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
                stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            ])

            let article = UILabel()
            article.numberOfLines = 0
            article.text = "Your content"
            stack.addArrangedSubview(article)

            let feed = SellwildFeedView(config: config)
            feed.scrollEnabled = false
            feed.delegate = self
            stack.addArrangedSubview(feed)
            feed.load()
        }

        // Only needed if you size the feed's container yourself instead of with Auto Layout.
        func sellwildFeed(_ feed: SellwildFeedView, didChangeContentHeight height: CGFloat) {
            print("Feed height is now \(height) pt")
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 6 (L278) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b06_L278 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    final class ArticleBannerViewController: UIViewController, SellwildAdViewDelegate {
        private let config: SellwildConfig
        private lazy var adView = SellwildAdView(config: config, adSize: .banner320x50, zoneId: "YOUR_ZONE_ID")

        init(config: SellwildConfig) {
            self.config = config
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidLoad() {
            super.viewDidLoad()
            adView.delegate = self
            adView.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(adView)
            NSLayoutConstraint.activate([
                adView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
                adView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                adView.widthAnchor.constraint(equalToConstant: 320),
                adView.heightAnchor.constraint(equalToConstant: 50),
            ])
            adView.load()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            adView.resume()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            adView.pause()
        }

        func sellwildAdView(_ adView: SellwildAdView, didReceiveImpressionForZoneId zoneId: String) {
            print("Ad rendered in \(zoneId)")
        }

        func sellwildAdView(_ adView: SellwildAdView, didFailWithError error: Error) {
            print("Ad failed: \(error.localizedDescription)")
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 7 (L329) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b07_L329 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    struct ArticleBanner: View {
        let config: SellwildConfig

        var body: some View {
            SellwildAdBanner(
                config: config,
                adSize: .banner320x50,
                zoneId: "YOUR_ZONE_ID",
                onImpression: { print("Ad rendered") },
                onError: { error in print("Ad failed: \(error.localizedDescription)") }
            )
            .frame(width: 320, height: 50)
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 8 (L355)
// ─────────────────────────────────────────────────────────────────────────
final class DocsIos_b08_L355: NSObject, SellwildFeedViewDelegate {
    // VERBATIM BEGIN ──────────────────────────────────────────────────
    func sellwildFeed(_ feed: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool {
        guard let link = listing.tapURL(partnerCode: feed.config.partnerCode, bhTag: feed.config.bhTag),
              let url = URL(string: link) else { return false }
        UIApplication.shared.open(url)
        return true
    }
    // VERBATIM END ────────────────────────────────────────────────────
}

// ─────────────────────────────────────────────────────────────────────────
// ios.md, block 9 (L370)
// ─────────────────────────────────────────────────────────────────────────
struct DocsIos_b09_L370 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────
    func loadListings(config: SellwildConfig) async {
        do {
            let response = try await SellwildAPIClient.shared.fetchListings(config: config)
            for listing in response.listings {
                print(listing.title, listing.displayPrice ?? "", listing.primaryPhoto?.url ?? "")
            }
        } catch {
            print("Listings failed: \(error.localizedDescription)")
        }
    }
    // VERBATIM END ────────────────────────────────────────────────────
}
