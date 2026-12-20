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

    struct MarketplaceScreen: View {
        @State private var config: SellwildConfig?

        var body: some View {
            Group {
                if let config {
                    SellwildFeed(
                        config: config,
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
// quick-start.md, block 2 (L62) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsQuickStart_b02_L62 {
    // VERBATIM BEGIN ──────────────────────────────────────────────────

    struct BannerSlot: View {
        let config: SellwildConfig

        var body: some View {
            SellwildAdBanner(config: config, adSize: .mrec300x250, zoneId: "YOUR_ZONE_ID")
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
// ios.md, block 2 (L100)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b02_L100 {
    static func run() async {
        // VERBATIM BEGIN ──────────────────────────────────────────────────
        let config = await SellwildSDK.configure(
            partnerCode: "YOUR_PARTNER_CODE",
            slug: "YOUR_APP_SLUG"
        ) { c in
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
// ios.md, block 3 (L135) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b03_L135 {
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
// ios.md, block 4 (L178) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b04_L178 {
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
// ios.md, block 6 (L261) (imports hoisted)
// ─────────────────────────────────────────────────────────────────────────
enum DocsIos_b06_L261 {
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
// ios.md, block 7 (L287)
// ─────────────────────────────────────────────────────────────────────────
final class DocsIos_b07_L287: NSObject, SellwildFeedViewDelegate {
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
// ios.md, block 8 (L302)
// ─────────────────────────────────────────────────────────────────────────
struct DocsIos_b08_L302 {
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
