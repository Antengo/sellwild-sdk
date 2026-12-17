# Sellwild SDK for iOS

Integration guide for the Sellwild native ad SDK. The SDK runs server-side header bidding through Prebid Server, delivering display ads and marketplace listing cards natively on iOS.

---

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Installation](#installation)
3. [Native banner path (1.3.0+)](#native-banner-path-1-3-0)
4. [Native Marketplace Feed (1.3.5+)](#native-marketplace-feed-1-3-5)
5. [Feed listings: slices, sports and local cars](#feed-listings-slices-sports-and-local-cars)
6. [Info.plist Configuration](#infoplist-configuration)
7. [UIKit Integration](#uikit-integration)
8. [SwiftUI Integration](#swiftui-integration)
9. [Native Listing Cards](#native-listing-cards)
10. [App Tracking Transparency](#app-tracking-transparency)
11. [Remote Config](#remote-config)
12. [Prebid Server Configuration](#prebid-server-configuration)
13. [House ads](#house-ads)
14. [GrowthCode Signal Resolve](#growthcode-signal-resolve)
15. [GDPR and Privacy](#gdpr-and-privacy)
16. [Ad Refresh](#ad-refresh)
17. [Lifecycle Management](#lifecycle-management)
18. [Troubleshooting](#troubleshooting)
19. [API Reference](#api-reference)

---

## Prerequisites

| Requirement | Minimum Version |
|-------------|-----------------|
| Xcode | 16.0 or later (required for PrebidMobile 3.x) |
| iOS deployment target | 15.0 |
| Swift | 5.5 or later |
| macOS (build host) | 14.0 (Sonoma) |

As of 1.3.2 the SDK supports `PrebidMobile` `>= 3.0.1, < 4.0` and `Google-Mobile-Ads-SDK` `>= 12.0, < 14.0` for native banner rendering. Both are pulled in transitively by CocoaPods / SPM; no additional declaration is required. If your app already pins to a specific version of GMA (12.x or 13.x) or Prebid Mobile (3.x), the SDK will resolve against it.

::: tip Upgrading from GMA 11.x
SellwildSDK requires `Google-Mobile-Ads-SDK` 12.0 or newer. If your project is still on GMA 11.x, see Google's [11.x → 12.x migration guide](https://developers.google.com/admob/ios/migration). You do not need to jump to GMA 13.x — 12.x is fully supported.
:::

---

## Installation

The SDK is available through both Swift Package Manager and CocoaPods (from the release tag, see below). SPM is the recommended path for new integrations. Pick one — don't mix them in the same project.

### Swift Package Manager (recommended)

1. In Xcode, select **File > Add Package Dependencies**.
2. Enter the repository URL:

```
https://github.com/Antengo/sellwild-sdk.git
```

3. Set the dependency rule to **Up to Next Major Version** starting at `1.11.0`.
4. Select the **SellwildSDK** library product and add it to your app target.

No credentials are required — the repository is public. Xcode will resolve `SellwildSDK`, `SellwildPrebidSDK` (our namespace-shaded Prebid Mobile), `Boltive`, `GoogleMobileAds`, and `GoogleUserMessagingPlatform` automatically.

If you prefer to declare the dependency in a `Package.swift` manifest:

```swift
dependencies: [
    .package(
        url: "https://github.com/Antengo/sellwild-sdk.git",
        from: "1.11.0"
    )
],
targets: [
    .target(
        name: "YourApp",
        dependencies: [
            .product(name: "SellwildSDK", package: "sellwild-sdk")
        ]
    )
]
```

### CocoaPods

Add the following to your `Podfile`:

```ruby
platform :ios, '15.0'

target 'YourApp' do
  use_frameworks! :linkage => :static

  pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.0'
  pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.0'
  pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.0'
end
```

CocoaPods trunk stopped accepting new versions on December 2, 2026, so SellwildSDK 1.10.0 and later are not on trunk. Point the pod at the release tag as above, and change the tag to upgrade. A version constraint such as `'~> 1.9.0'` still installs, but only up to 1.9.0. The SDK's dependencies (`SellwildPrebid`, Google Mobile Ads, Boltive) still come from trunk as usual. Swift Package Manager is the recommended path for new integrations.

`:linkage => :static` is required because `Google-Mobile-Ads-SDK` and `GoogleUserMessagingPlatform` are distributed as static binaries.

::: tip Coexisting with your own Prebid integration
Starting in 1.4.2, SellwildSDK uses a namespace-shaded fork of Prebid Mobile (`SellwildPrebid`) so Sellwild ads can coexist with your own `PrebidMobile` pod without singleton conflicts. `SellwildPrebid` and `SellwildPrebidGAMEventHandlers` are pulled in automatically from the CocoaPods trunk.
:::

Then run:

```bash
pod install
```

Open the generated `.xcworkspace` file to continue development.

---

## Native banner path (1.3.0+)

As of 1.3.0, `SellwildAdView` no longer renders banner creatives in a WebView. It hosts a native `AdManagerBannerView` (Google Mobile Ads SDK) and runs a Prebid Mobile auction in-process before loading the GAM view.

- **First-use bootstrap.** The first time a `SellwildAdView` is created, `SellwildPrebidMobile.bootstrap()` initializes Prebid Mobile (host, account ID, timeouts) using values from `SellwildConfig.prebidServer`. Subsequent ad views reuse the initialized stack.
- **Auction flow.** `SellwildAdView.load()` builds an OpenRTB request with PrebidMobile, sends it to `prebid.sellwild.com`, applies the winning bid's keywords as targeting on a `GAMRequest`, then calls `AdManagerBannerView.load(_:)`. The GAM SDK selects between the Prebid line item and any direct-sold demand and renders natively.
- **Required Info.plist key.** GMA will not initialize without `GADApplicationIdentifier`. See [Info.plist Configuration](#infoplist-configuration) below.
- **Marketplace listings.** Use [`SellwildFeedView` / `SellwildFeed`](#native-marketplace-feed-1-3-5) for the all-in-one listings surface. The WebView-based `SellwildWidgetView` / `SellwildWidget` have been removed.

If you want to bypass the native ad path entirely and consume bids yourself, see [Direct Prebid Server Auction](#prebid-server-configuration).

---

## Native Marketplace Feed (1.3.5+)

`SellwildFeedView` renders a full-screen native marketplace feed with listings and interleaved Prebid + GAM ads. It uses `UITableView` internally — no WebView in the rendering path.

The feed layout is driven by your CDN config's `COL1` schedule (e.g., `"LLGLLGLLG"` = listing, listing, GAM ad, repeat). Listings are fetched from your configured listings endpoint; ads run the same Prebid → GAM auction as `SellwildAdView`.

### SwiftUI

```swift
import SwiftUI
import SellwildSDK

struct MarketplaceView: View {
    let config: SellwildConfig

    var body: some View {
        SellwildFeed(
            config: config,
            onListingTap: { listing in
                print("Tapped: \(listing.title)")
                return false // false = SDK opens in SFSafariViewController
            },
            onAdImpression: { zoneId in print("Ad impression: \(zoneId)") },
            onAdClicked: { zoneId in print("Ad clicked: \(zoneId)") },
            onLoad: { print("Feed loaded") },
            onError: { error in print("Feed error: \(error)") }
        )
    }
}
```

### UIKit

```swift
import UIKit
import SellwildSDK

class FeedViewController: UIViewController, SellwildFeedViewDelegate {
    private var feedView: SellwildFeedView?

    override func viewDidLoad() {
        super.viewDidLoad()
        Task {
            let config = await SellwildSDK.configure(
                partnerCode: "acme",
                slug: "acme-acme"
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
            self.feedView = feed
        }
    }

    // MARK: - SellwildFeedViewDelegate

    func sellwildFeedDidLoad(_ feedView: SellwildFeedView) {
        print("Feed loaded with \(feedView.listingCount) listings")
    }

    func sellwildFeed(_ feedView: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool {
        print("Tapped: \(listing.title) - \(listing.formattedPrice)")
        return false // false = SDK opens in SFSafariViewController
    }

    func sellwildFeed(_ feedView: SellwildFeedView, didRecordAdImpressionForZoneId zoneId: String) {
        print("Ad impression: \(zoneId)")
    }

    func sellwildFeed(_ feedView: SellwildFeedView, didRecordAdClickForZoneId zoneId: String) {
        print("Ad clicked: \(zoneId)")
    }

    func sellwildFeed(_ feedView: SellwildFeedView, didFailWithError error: Error) {
        print("Feed error: \(error.localizedDescription)")
    }
}
```

### Listing Tap Handling

The `didTapListing` delegate method returns a `Bool`:

- **Return `false`** (recommended): The SDK opens the listing's link in `SFSafariViewController` and sends a `click` event (the dealer rule's click event for a dealer listing). The link is built as the web widget builds it, with the link rules in the remote config's `linkRules`: a dealer link carries your partner code, a shop link goes through the shop's click tracker, a sellwild.com link carries the reader id as `sw_wuid` and the feed tag as `sw`. A link that is not `http(s)` is refused and the listing's sellwild.com page opens instead.
- **Return `true`**: You handle navigation yourself. The SDK sends no click event.

### Embedding in a Scroll View (1.4.0+)

To place the feed inside a parent `UIScrollView` (a single-scroll page — e.g. alongside a Taboola feed), disable the feed's own scrolling and let the host size its container:

```swift
feed.scrollEnabled = false
```

With `scrollEnabled = false`:

- The feed **self-sizes** via `intrinsicContentSize`, so in Auto Layout you can pin all four edges and the feed reports its own height — no manual height constraint needed.
- If you're not using Auto Layout, observe the content-height callback and size the container yourself:

```swift
func sellwildFeed(_ feedView: SellwildFeedView, didChangeContentHeight height: CGFloat) {
    feedHeightConstraint.constant = height
}
```

You can also read the current height imperatively via `feed.contentHeight`.

> **Caveats.** Disabling scroll turns **off** pull-to-refresh (it needs the scroll gesture) — the host must drive refresh (e.g. call `feed.refresh()` from your own control). The feed also renders **all** rows (no cell virtualization), so keep embedded feeds reasonably sized. `scrollEnabled` defaults to `true`; full-screen integrations are unaffected.

### Feed Configuration

The feed respects these CDN config keys:

| Key | Description |
|-----|-------------|
| `COL1` | Row schedule string (e.g., `"LLGLLGLLG"` — L=listing, G=GAM ad) |
| `LISTINGS` | URL to fetch listing JSON |
| `TITLE` | Header title (default: "Marketplace") |
| `BG_COLOR` | Background color (hex, e.g., `"#F5F5F5"`) |
| `MOBILE_ZIDS` | Array of zone IDs for interleaved ads |

### Per-platform ad zones

`MOBILE_ZID` (feed zones) and `MOBILE_BANNER_ZID` (320×50 banner) can resolve to iOS-specific Prebid stored-impression IDs. On iOS the SDK uses `MOBILE_ZID_IOS` / `MOBILE_BANNER_ZID_IOS` when present and non-empty, otherwise it falls back to the unsuffixed key. The pick is made in the native Swift mapper keyed on the runtime OS, so React Native apps running on iOS resolve the `_IOS` keys automatically. If no suffixed key is set, behavior is unchanged. See [Configuration → Per-platform ad zones](/guide/configuration#per-platform-ad-zones).

---

## Feed listings: slices, sports and local cars

`SellwildFeedView` shows the same listings as the web widget, in the same order, for the same reader. Every part below is switched on in the CMS (remote config), needs no app change, and falls back to the normal feed when it cannot load. The contract, with test vectors every platform checks, is [`spec/FEED-PARITY.md`](https://github.com/Antengo/sellwild-sdk/blob/main/spec/FEED-PARITY.md).

| Remote key | What it does |
|---|---|
| `SLICES` | `true`: each reader sees their next unseen slices of the shared slice library instead of the feed file. |
| `SLICE_COUNT` | With `SLICES`: slices joined per feed load, 1 to 4 (default 1). |
| `LOCAL_CAR_LANES` | `[{"lane": "...", "percent": 10}]`: local cars for the reader's state, one lane per feed load picked by percent, at the lanes' total percent. |
| `LOCALIZED_LISTINGS` | A second listings file for the reader's state (sports listings), see below. |
| `linkRules` | Set by Sellwild: the dealer and shop link rules (hosts, data sources, tag, click event, click tracker). Missing or malformed: links open as given and taps send `click`. |

How it works:

1. **Reader id.** `_sw_uid` in `UserDefaults`, a lower-case UUID. An id an older SDK stored upper-case is lower-cased and written back.
2. **Slices.** Each reader starts at a place set by their id and moves one slice on each time they see a slice's card, so they walk the whole library. Manifest and slice files time out after 1.5 s; any miss shows the feed file.
3. **Sports and cars** read their state's slice first (1 s each), then a numbered file, then the state file. They are **inserted** at every Nth place (25% is every 4th), each once, never in place of a feed listing and never twice. Sports go in shuffled; cars in their file's order. A car card shows its place ("Dublin, OH") on the price line.
4. **House cards.** With a car lane on, an ad slot that gets no ad (and has no house image) shows a car from the lane's next 2 files, one no card shows yet. It waits for them 1.5 s at most, else shows a feed listing as before.
5. **State:** `forceState` in `LOCALIZED_LISTINGS`, else the reader's state from partner geo (`config.geo.state` / `setGeo`) or the CloudFront `CloudFront-Viewer-Country-Region` header captured off the feed fetch. No state: no sports or cars.
6. **Retry.** A failed feed fetch is tried once more after 1 s.
7. **Events.** `view` when the first card is drawn, `click` (or the dealer rule's click event) on each tap the SDK opens, and `feedView` once per feed load (when the app goes to the background or the feed leaves the screen) with the feed, slice and local-file counts. A card counts as seen once at least half of it is on screen for one second.
8. **Failures** go to the events queue as `clientFailure` events. The SDK never throws or prints them, and a failure never stops the feed or its ads.

```json
LOCALIZED_LISTINGS = {
  "enabled": true,                                   // absent = on, false = off
  "baseUrl": "https://cache.sellwild.com/",          // required
  "urlTemplate": "sports-img-data-sm-{state}.json",  // required; {state} lower-cased at fill time
  "frequency": 25,                                   // percent; 25 = every 4th place
  "forceState": "AL"                                 // optional 2-letter code that overrides geo
}
```

The sports template above reads the state's slices first. Any other template reads only the state file. An optional local `localizedListings` override on `SellwildConfig` uses the same shape and wins over the remote object.

---

## Info.plist Configuration

### Google Mobile Ads Application Identifier (required, 1.3.0+)

The Google Mobile Ads SDK refuses to initialize without `GADApplicationIdentifier`. Add your AdMob/Ad Manager app ID to `Info.plist`:

```xml
<key>GADApplicationIdentifier</key>
<string>ca-app-pub-XXXXXXXXXXXXXXXX~YYYYYYYYYY</string>
```

Use **your own** AdMob / Ad Manager app ID — the one you already use for your iOS app. Google Mobile Ads is initialized once per process, so the SDK reuses your host app's `GADApplicationIdentifier`; Sellwild does not issue or override it. Ad unit / zone IDs come from your Sellwild CDN config (`widget.sellwild.com/app/{partnerCode}/{slug}.json`) and map to GAM ad units on our side.

- **Self-managed inventory (most common):** Register your app at [admanager.google.com](https://admanager.google.com) or [apps.admob.com](https://apps.admob.com); Google issues a `ca-app-pub-...~...` ID.
- **Managed inventory:** If Sellwild operates your GAM network, your account manager will provision the app ID for you.
- **Development only:** Google's sample ID `ca-app-pub-3940256099942544~1458002511` works for local builds but **must not** ship to the App Store.

Apps submitted without this key will crash on first ad load.

### App Transport Security

The SDK loads ad creatives from several domains over HTTPS. If your app enforces strict ATS, add domain exceptions for the required hosts. The recommended approach uses per-domain exceptions rather than a blanket allow.

```xml
<key>NSAppTransportSecurity</key>
<dict>
    <key>NSExceptionDomains</key>
    <dict>
        <key>sellwild.com</key>
        <dict>
            <key>NSIncludesSubdomains</key>
            <true/>
            <key>NSExceptionAllowsInsecureHTTPLoads</key>
            <true/>
        </dict>
        <key>doubleclick.net</key>
        <dict>
            <key>NSIncludesSubdomains</key>
            <true/>
            <key>NSExceptionAllowsInsecureHTTPLoads</key>
            <true/>
        </dict>
        <key>googlesyndication.com</key>
        <dict>
            <key>NSIncludesSubdomains</key>
            <true/>
            <key>NSExceptionAllowsInsecureHTTPLoads</key>
            <true/>
        </dict>
    </dict>
</dict>
```

If your app already disables ATS globally, no additional configuration is needed:

```xml
<key>NSAppTransportSecurity</key>
<dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
</dict>
```

> **Note:** Apple requires justification for `NSAllowsArbitraryLoads` during App Store review. Per-domain exceptions are preferred for production submissions.

### App Tracking Transparency Usage Description

If you intend to collect the IDFA for ad targeting (see [App Tracking Transparency](#app-tracking-transparency)), add a usage description:

```xml
<key>NSUserTrackingUsageDescription</key>
<string>This identifier is used to deliver personalized ads and measure ad performance.</string>
```

### SKAdNetwork Identifiers

SKAdNetwork lets advertisers attribute app installs without the IDFA. Advertisers running install campaigns generally need it on the bid request to buy your inventory. The SDK sends the SKAdNetwork signal with every bid request, but only when both of these are true:

1. **Your `Info.plist` lists `SKAdNetworkItems`.** The SDK reads the identifiers from your app's `Info.plist`; it cannot add them for you. With no entries, no SKAdNetwork signal is sent.
2. **Your Sellwild config has your App Store URL.** The SDK takes your numeric App Store ID from it (the `id1234567890` part of `https://apps.apple.com/app/id1234567890`). Sellwild sets this in your remote config; if you build the config in code, set `appStoreUrl`.

Add one entry per ad network:

```xml
<key>SKAdNetworkItems</key>
<array>
    <dict>
        <key>SKAdNetworkIdentifier</key>
        <string>example123.skadnetwork</string>
    </dict>
    <!-- one <dict> per identifier -->
</array>
```

`example123.skadnetwork` is a placeholder. Ask your Sellwild account manager for the current list of identifiers for the demand partners on your account, and add it alongside any identifiers you already list for other ad SDKs. Identifiers are lowercase and each one should appear once.

---

## UIKit Integration

The following example demonstrates a complete `UIViewController` that displays a 300x250 MREC ad and a 320x50 banner ad using server-side header bidding through Prebid Server.

### Quick Start (copy-paste this)

```swift
import UIKit
import SellwildSDK

class AdViewController: UIViewController {
    private var adView: SellwildAdView?

    override func viewDidLoad() {
        super.viewDidLoad()
        Task {
            let config = await SellwildSDK.configure(
                partnerCode: "acme",
                slug: "acme-acme"
            )
            let ad = SellwildAdView(config: config, adSize: .mrec300x250)
            ad.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(ad)
            NSLayoutConstraint.activate([
                ad.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                ad.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                ad.widthAnchor.constraint(equalToConstant: 300),
                ad.heightAnchor.constraint(equalToConstant: 250),
            ])
            ad.load()
            self.adView = ad
        }
    }
}
```

### Full Example (static config, for reference)

The example below shows every configurable field. Most integrations don't need this — just use `configure()` above.

```swift
import UIKit
import SellwildSDK

final class AdViewController: UIViewController {

    // MARK: - Configuration

    // Static example. In production prefer:
    //   let config = await SellwildSDK.configure(
    //       partnerCode: "acme",
    //       slug: "acme-acme"
    //   )
    private lazy var config: SellwildConfig = {
        var c = SellwildConfig(partnerCode: "acme")

        // App identity for OpenRTB ortb2.app signals
        c.appBundleId = Bundle.main.bundleIdentifier ?? "com.example.myapp"
        c.appStoreUrl = "https://apps.apple.com/app/id1234567890"

        // Prebid Server S2S configuration
        c.prebidServer = PrebidServerConfig(
            accountId: "acme-prod",
            endpoint: "https://prebid.sellwild.com/openrtb2/auction",
            bidders: ["appnexus", "rubicon", "ix", "openx"],
            timeout: 1500
        )

        // Ad refresh
        c.adRefreshMaxMobile = 10
        c.adRefreshInterval = 30.0

        return c
    }()

    // MARK: - Ad Views

    private lazy var mrecAdView: SellwildAdView = {
        let view = SellwildAdView(config: config, adSize: .mrec300x250)
        view.delegate = self
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var bannerAdView: SellwildAdView = {
        let view = SellwildAdView(config: config, adSize: .banner320x50)
        view.delegate = self
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        layoutAdViews()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        mrecAdView.load()
        bannerAdView.load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        mrecAdView.pause()
        bannerAdView.pause()
    }

    // MARK: - Layout

    private func layoutAdViews() {
        view.addSubview(mrecAdView)
        view.addSubview(bannerAdView)

        NSLayoutConstraint.activate([
            // 300x250 MREC — centered horizontally, pinned to top safe area
            mrecAdView.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16
            ),
            mrecAdView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            mrecAdView.widthAnchor.constraint(equalToConstant: 300),
            mrecAdView.heightAnchor.constraint(equalToConstant: 250),

            // 320x50 banner — centered horizontally, pinned to bottom safe area
            bannerAdView.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8
            ),
            bannerAdView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bannerAdView.widthAnchor.constraint(equalToConstant: 320),
            bannerAdView.heightAnchor.constraint(equalToConstant: 50),
        ])
    }
}

// MARK: - SellwildAdViewDelegate

extension AdViewController: SellwildAdViewDelegate {

    func sellwildAdViewDidLoad(_ adView: SellwildAdView) {
        let label = adView === mrecAdView ? "MREC" : "Banner"
        print("[Sellwild] \(label) ad loaded")
    }

    func sellwildAdView(
        _ adView: SellwildAdView,
        didReceiveImpressionForZoneId zoneId: String
    ) {
        print("[Sellwild] Impression recorded for zone: \(zoneId)")
    }

    func sellwildAdViewDidRecordClick(_ adView: SellwildAdView) {
        print("[Sellwild] Ad clicked")
    }

    func sellwildAdView(_ adView: SellwildAdView, didFailWithError error: Error) {
        print("[Sellwild] Ad error: \(error.localizedDescription)")
    }
}
```

### Key Points

- Call `load()` after the view has been added to the view hierarchy (in `viewDidAppear` or later).
- Call `pause()` in `viewDidDisappear` to stop refresh timers and conserve resources.
- `SellwildAdView` manages its own underlying `AdManagerBannerView`; do not add subviews or modify its frame directly.

---

## SwiftUI Integration

The SDK provides `SellwildAdBanner` and `SellwildFeed` as native SwiftUI views. Both require iOS 14 or later. See [Native Marketplace Feed](#native-marketplace-feed-1-3-5) for `SellwildFeed`.

### Quick Start (copy-paste this)

```swift
import SwiftUI
import SellwildSDK

@main
struct MyApp: App {
    @State private var config: SellwildConfig?

    var body: some Scene {
        WindowGroup {
            if let config {
                AdContentView(config: config)
            } else {
                ProgressView("Loading...")
            }
        }
        .task {
            config = await SellwildSDK.configure(
                partnerCode: "acme",
                slug: "acme-acme"
            )
        }
    }
}

struct AdContentView: View {
    let config: SellwildConfig

    var body: some View {
        SellwildAdBanner(
            config: config,
            adSize: .mrec300x250,
            onImpression: { print("Ad impression") },
            onError: { error in print("Error: \(error)") }
        )
        .frame(width: 300, height: 250)
    }
}
```

### Full Example (static config, for reference)

The example below shows every configurable field. Most integrations don't need this — just use `configure()` above.

```swift
import SwiftUI
import SellwildSDK

struct AdContentView: View {

    private let config: SellwildConfig = {
        var c = SellwildConfig(partnerCode: "acme")
        c.appBundleId = Bundle.main.bundleIdentifier ?? "com.example.myapp"
        c.appStoreUrl = "https://apps.apple.com/app/id1234567890"
        c.prebidServer = PrebidServerConfig(
            accountId: "acme-prod",
            endpoint: "https://prebid.sellwild.com/openrtb2/auction",
            bidders: ["appnexus", "rubicon", "ix", "openx"],
            timeout: 1500
        )
        c.adRefreshMaxMobile = 10
        c.adRefreshInterval = 30.0
        return c
    }()

    var body: some View {
        VStack(spacing: 0) {
            // 300x250 MREC
            SellwildAdBanner(
                config: config,
                adSize: .mrec300x250,
                onImpression: {
                    print("[Sellwild] MREC impression")
                },
                onError: { error in
                    print("[Sellwild] MREC error: \(error.localizedDescription)")
                }
            )
            .frame(width: 300, height: 250)

            Spacer()

            // 320x50 banner at the bottom
            SellwildAdBanner(
                config: config,
                adSize: .banner320x50,
                onImpression: {
                    print("[Sellwild] Banner impression")
                },
                onError: { error in
                    print("[Sellwild] Banner error: \(error.localizedDescription)")
                }
            )
            .frame(width: 320, height: 50)
        }
    }
}
```

> **Note:** `SellwildAdBanner` is a `UIViewRepresentable` wrapper around `SellwildAdView`. It calls `load()` automatically when the view appears. Refresh timers are managed internally.

---

## Native Listing Cards

Use `SellwildAPIClient` to fetch marketplace listings and render them with your own UI. This approach gives full control over layout, styling, and interaction.

```swift
import UIKit
import SellwildSDK

final class ListingsViewController: UIViewController {

    private let config = SellwildConfig(partnerCode: "acme")

    private var listings: [SellwildListing] = []
    private let tableView = UITableView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Marketplace"
        configureTableView()
        fetchListings()
    }

    private func configureTableView() {
        tableView.frame = view.bounds
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ListingCell")
        tableView.dataSource = self
        tableView.delegate = self
        view.addSubview(tableView)
    }

    private func fetchListings() {
        SellwildAPIClient.shared.fetchListings(config: config) { [weak self] result in
            switch result {
            case .success(let response):
                self?.listings = response.listings
                self?.tableView.reloadData()
            case .failure(let error):
                print("[Sellwild] Failed to fetch listings: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate

extension ListingsViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        listings.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ListingCell", for: indexPath)
        let listing = listings[indexPath.row]

        var content = cell.defaultContentConfiguration()
        content.text = listing.title
        content.secondaryText = listing.displayPrice.map { "$\($0)" }
        cell.contentConfiguration = content

        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let listing = listings[indexPath.row]
        if let urlString = listing.url, let url = URL(string: urlString) {
            UIApplication.shared.open(url)
        }
    }
}
```

### Async/Await (iOS 15+)

```swift
func fetchListings() async {
    do {
        let response = try await SellwildAPIClient.shared.fetchListings(config: config)
        self.listings = response.listings
        tableView.reloadData()
    } catch {
        print("[Sellwild] Fetch error: \(error.localizedDescription)")
    }
}
```

### Listing Data Model

| Property | Type | Description |
|----------|------|-------------|
| `id` | `String` | Unique listing identifier |
| `title` | `String` | Listing title |
| `price` | `String?` | Raw price string |
| `displayPrice` | `String?` | Formatted price (computed, excludes zero values) |
| `photos` | `[SellwildPhoto]?` | Array of photo objects with `url` and `thumbUrl` |
| `primaryPhoto` | `SellwildPhoto?` | First photo (computed convenience accessor) |
| `url` | `String?` | Deep link to the listing detail page |
| `locationText` | `String?` | A local car's place, e.g. "Dublin, OH" |
| `user` | `SellwildUser?` | Seller information |
| `distance` | `Double?` | Distance from the user, if available |
| `createdDate` | `String?` | ISO 8601 creation timestamp |

---

## App Tracking Transparency

On iOS 14.5 and later, you must request ATT authorization before accessing the IDFA. The IDFA improves ad targeting and fill rates when passed through Prebid Server.

```swift
import AppTrackingTransparency
import AdSupport

func requestTrackingAuthorization() {
    guard #available(iOS 14.5, *) else { return }

    ATTrackingManager.requestTrackingAuthorization { status in
        DispatchQueue.main.async {
            switch status {
            case .authorized:
                let idfa = ASIdentifierManager.shared().advertisingIdentifier.uuidString
                print("[Sellwild] IDFA: \(idfa)")
                // Pass IDFA to your Prebid Server via ortb2.user.eids
                // or configure via PrebidMobile if using Mode C.

            case .denied, .restricted:
                print("[Sellwild] Tracking denied. Ads will serve without IDFA.")

            case .notDetermined:
                print("[Sellwild] Tracking not yet determined.")

            @unknown default:
                break
            }
        }
    }
}
```

### Recommended Timing

Call `requestTrackingAuthorization()` after your app has loaded its initial UI. Presenting the ATT prompt on first launch before any context is shown may result in lower opt-in rates. A common pattern is to request authorization in `viewDidAppear` of your first content screen, or after a brief onboarding flow.

> **Important:** The ATT prompt can only be presented once per install. Subsequent calls return the cached status without showing the dialog. Always check `ATTrackingManager.trackingAuthorizationStatus` before presenting ad UI that depends on the IDFA.

---

## Remote Config (the first-class path)

`SellwildSDK.configure(partnerCode:slug:)` is the recommended way to integrate the SDK. It fetches a JSON document from the Sellwild CDN at app launch and returns a fully-built `SellwildConfig` — ad zones, refresh intervals, app identity, waterfall partners, compliance flags, and more — so you can change everything without an app update.

```swift
import SellwildSDK

Task {
    let config = await SellwildSDK.configure(
        partnerCode: "acme",
        slug: "acme-acme"
    ) { c in
        // Optional: override CDN values with app-controlled ones.
        c.appBundleId = Bundle.main.bundleIdentifier
    }
    // Hand `config` to your SellwildAdView / SellwildAdBanner / SellwildFeedView.
}
```

The CDN URL is `https://widget.sellwild.com/app/{partnerCode}/{slug}.json`. Your Sellwild contact provisions the `slug` in the CMS.

**Failure handling.** If the fetch fails (network error, timeout, non-2xx), the SDK reuses the last config it fetched successfully, which it saves on the device after every successful fetch. Ad zones, the ad stack and refresh settings therefore survive an offline or flaky launch. If the CDN answers 403, 404 or 410, the config has been removed: the SDK deletes its saved copy and returns defaults, so removing a config works as a kill switch. Otherwise, only when there is no saved config (for example a first launch with no network) does the call return defaults. Those defaults contain no ad zones, so no ads load until a later `configure()` succeeds. The call never throws and never blocks your app.

See [Configuration → Remote Config](./configuration#remote-config) for the full CDN field reference.

---

## Prebid Server Configuration

The SDK routes header bidding through Prebid Server. The auction is initiated in-process by Prebid Mobile and resolved server-side. No on-device waterfall, no cookie dependency.

```swift
var config = SellwildConfig(partnerCode: "acme")

config.prebidServer = PrebidServerConfig(
    accountId: "acme-prod",
    endpoint: "https://prebid.sellwild.com/openrtb2/auction",
    bidders: ["appnexus", "rubicon", "ix", "openx"],
    timeout: 1500,
    syncEndpoint: nil // Derived from endpoint if omitted
)
```

### PrebidServerConfig Reference

| Parameter | Type | Required | Default | Description |
|-----------|------|----------|---------|-------------|
| `accountId` | `String` | Yes | -- | Your Prebid Server account identifier |
| `endpoint` | `String` | Yes | -- | Full URL to the OpenRTB2 auction endpoint |
| `bidders` | `[String]` | Yes | -- | Bidder adapter codes to route server-side |
| `timeout` | `Int` | No | `1500` | Auction timeout in milliseconds |
| `syncEndpoint` | `String?` | No | `nil` | Cookie sync endpoint URL; derived from `endpoint` if omitted |

### How It Works

When `prebidServer` is set on `SellwildConfig`, the first `SellwildAdView.load()` call bootstraps Prebid Mobile with the configured host, account ID, and timeout. Each subsequent `load()`:

1. Builds an OpenRTB 2.6 banner ad unit with Prebid Mobile, including any passthrough bidder parameters from `SellwildConfig.remote`.
2. Posts the request to `prebid.sellwild.com/openrtb2/auction`. Prebid Server fans out to all configured bidders in parallel, server-side.
3. Attaches the winning bid's keywords to a `GAMRequest` as targeting.
4. Calls `AdManagerBannerView.load(_:)`. Google Ad Manager picks between the Prebid line item and any direct-sold demand and renders the creative through the native GMA view.

Because the auction runs natively, the SDK can supply real device signals (IDFV, App Tracking Transparency status, SKAdNetwork attribution) to Prebid Server. SKAdNetwork is only sent when your `Info.plist` lists `SKAdNetworkItems` — see [SKAdNetwork Identifiers](#skadnetwork-identifiers).

---

### External User IDs (eids)

Pass authenticated universal IDs (UID2, ID5, LiveRamp RampID, …) as `user.ext.eids` by calling `SellwildPrebidMobile.setExternalUserIds(_:)` once per session with `SellwildEid` / `SellwildEidUID`. You supply the IDs — the SDK can't mint them.

See **[External User IDs (eids)](./prebid-server.md#external-user-ids-eids)** for full wiring, `atype` values, and server-side eid permissions.

### Outstream Video

Outstream (in-banner) video is supported and **toggled from remote config** (`VIDEO_ENABLED` / `VIDEO_ENABLED_BY_ZONE`) — no app release to turn it on/off. On `both` (GAM) zones it needs a GAM outstream line item; on `prebidOnly` zones Prebid renders it directly.

See **[Outstream Video](./prebid-server.md#outstream-video)** for enabling, rendering paths, and parameters.

### Native Ad Format

The Prebid native ad format is supported and **toggled from remote config** (`NATIVE_ENABLED` / `NATIVE_ENABLED_BY_ZONE`) — no app release. Native renders only on `prebidOnly` zones (the SDK lays out the assets itself into a default template and registers impression/click tracking); on `both`/`gamOnly` the zone falls through to a banner. A per-zone render-height cap (`NATIVE_MAX_HEIGHT` / `NATIVE_MAX_HEIGHT_BY_ZONE`) bounds the view.

See **[Native Ad Format](./prebid-server.md#native-ad-format)** for assets, the height cap, and rendering rules.

### Multi-Size Banners

A placement can request additional banner sizes (`BANNER_SIZES` / `BANNER_SIZES_BY_ZONE`) so demand falls back to a smaller creative when the primary doesn't fill — one unified auction, applied on all three stacks. Remember the winning size can change the rendered height; give the slot a container that tolerates the size set.

See **[Multi-Size Banners](./prebid-server.md#multi-size-banners)** for the config format and per-stack behavior.

**Who resizes the slot.** `SellwildFeedView` ad rows grow or shrink to the creative that rendered (from 1.10.0; earlier versions keep the primary size and clip anything bigger). If you place a `SellwildAdView` in your own layout, resize its container from `sellwildAdView(_:didRenderWithSize:)`. See **[Slot sizing](./prebid-server.md#slot-sizing)**. To offer bigger sizes on iPad only, use `BANNER_SIZES_TABLET` (see **[Multi-Size Banners](./prebid-server.md#multi-size-banners)**).

## House ads

`SellwildAdView` renders a **house-ad backdrop** behind the ad slot. It shows through only when a paid creative is absent — a no-fill, or the transient blank while a `prebidOnly` slot tears down one creative and renders the next on refresh. When a real creative renders it covers the backdrop, so the slot auto-reverts to the paid ad. In practice this **removes the "ad goes blank then pops back" flash on the `prebidOnly` refresh path** and **backfills no-fills** with your own inventory.

The backdrop is driven entirely from remote config (`MOBILE_HOUSE_AD_*`) — a CMS house image with a click-through, resolved per zone → per size → app-wide, and gated by the `MOBILE_HOUSE_AD_ENABLED` kill switch. In the native feed, an MREC (300×250) slot with no configured image can instead fall back to a Sellwild listing. No app release is needed to change any of this. See [Configuration → House ads](./configuration#house-ads-mobile) for the keys and precedence.

```swift
// Turn everything on/off remotely; no code changes required.
// MOBILE_HOUSE_AD_ENABLED = false  → no backfill, slots stay blank.
```

### House impression callback

When a house ad backfills an **empty** slot (a no-fill), the SDK fires a dedicated delegate method. This is **not** a paid impression — report it separately from `didReceiveImpressionForZoneId`.

```swift
extension AdViewController: SellwildAdViewDelegate {
    func sellwildAdView(_ adView: SellwildAdView,
                        didRecordHouseImpressionForZoneId zoneId: String) {
        print("[Sellwild] House ad backfilled zone: \(zoneId)")
    }
}
```

### Feed listing fallback

In `SellwildFeedView`, the feed sets `SellwildAdView.houseFallbackListing` on MREC slots automatically, so the listing fallback works with no wiring. The property is public but external callers rarely need to set it:

```swift
public var houseFallbackListing: SellwildListing?
```

## GrowthCode Signal Resolve

**GrowthCode Signal Resolve** is the SDK-resolved counterpart to the eids above: when enabled, the SDK syncs with GrowthCode, persists the returned **GCID**, and merges GrowthCode's eids into every native Prebid auction. It is **OFF by default** and controlled entirely from the CMS (remote `GROWTHCODE_*` keys) — no app release to enable it. Requires **SDK 1.6+**. Your explicitly-set `setExternalUserIds` eids still win on a source conflict.

Typical setup is CMS-only. For a code-pinned value, set the optional `growthCode` override in the `configure` overrides closure (precedence: local field → remote `GROWTHCODE_*` → default):

```swift
let config = await SellwildSDK.configure(partnerCode: "acme", slug: "acme-main") {
    $0.growthCode = SellwildGrowthCodeConfig(partnerId: "YOUR_PID", syncUrl: "https://example.com")
}
```

**IDFA / ATT:** the SDK reads the IDFA **only when the host app already has ATT authorization** and **never presents the prompt itself** — if ATT isn't authorized, iOS returns the zeroed id and GrowthCode runs without a device id. See [App Tracking Transparency](#app-tracking-transparency) for obtaining authorization.

See **[GrowthCode Signal Resolve](./prebid-server.md#growthcode-signal-resolve)** for the sync flow, remote keys, throttle/TTL, and MAID policy.

## GDPR and Privacy

### TCF Consent String

If your app uses a Consent Management Platform (CMP) that implements the IAB TCF v2.x standard, the consent string is stored in `UserDefaults` under the key `IABTCF_TCString`. Prebid Mobile reads this value automatically and forwards it on the auction request, and the Google Mobile Ads SDK reads it for its own EU User Consent enforcement.

To manually pass GDPR signals into the Prebid Server request, configure your CMP to write the following `UserDefaults` keys:

| UserDefaults Key | Type | Description |
|------------------|------|-------------|
| `IABTCF_gdprApplies` | `Int` | `1` if GDPR applies, `0` otherwise |
| `IABTCF_TCString` | `String` | Base64-encoded TCF consent string |

```swift
// Example: reading consent state from UserDefaults
let gdprApplies = UserDefaults.standard.integer(forKey: "IABTCF_gdprApplies")
let tcString = UserDefaults.standard.string(forKey: "IABTCF_TCString")

if gdprApplies == 1 {
    print("[Sellwild] GDPR applies. TC string: \(tcString ?? "none")")
}
```

### GPP Support

The SDK supports the IAB Global Privacy Platform. Enable it in your configuration:

```swift
config.gppEnabled = true
```

### Best Practices

- Initialize your CMP before loading any ad views. The SDK reads consent state at ad request time.
- If `IABTCF_gdprApplies` is `1` and no valid `IABTCF_TCString` is present, Prebid Server will suppress bidding for GDPR-regulated bidders.
- Do not cache or modify the TCF string manually. Let your CMP manage its lifecycle.
- Test with the IAB TCF Consent String Decoder to verify your CMP writes valid strings.

---

## Ad Refresh

The SDK supports automatic ad refresh for both `SellwildAdView` (UIKit) and `SellwildAdBanner` (SwiftUI). Refresh is disabled by default.

```swift
// Maximum number of refreshes per ad view instance on mobile
config.adRefreshMaxMobile = 10

// Interval between refreshes in seconds (minimum recommended: 30)
config.adRefreshInterval = 30.0
```

### Configuration Reference

| Parameter | Type | Default | Description |
|-----------|------|---------|-------------|
| `adRefreshMaxMobile` | `Int` | `0` (disabled) | Maximum refresh cycles per ad view. Set to `0` to disable. |
| `adRefreshInterval` | `TimeInterval` | `30.0` | Seconds between refresh cycles. IAB guidelines recommend a minimum of 30 seconds. |
| `adRefreshMax` | `Int` | `0` | Maximum refresh cycles, applied when `adRefreshMaxMobile` is `0`. |
| `maxFailedAuctions` | `Int` | `3` | Number of consecutive failed auctions before the SDK stops retrying. |

### Behavior

- The refresh timer starts after a successful impression callback.
- Calling `pause()` on the ad view stops the timer. It does not resume automatically.
- Navigating away from the screen should trigger `pause()` to prevent background refreshes (see [Lifecycle Management](#lifecycle-management)).
- Each call to `load()` resets the internal refresh counter.

---

## Lifecycle Management

Proper cleanup prevents unnecessary network requests and CPU usage when ad views are not visible.

### UIKit

```swift
override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // Pause all ad refresh timers when the view is not visible
    mrecAdView.pause()
    bannerAdView.pause()
}

override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    // Reload ads when the view becomes visible again
    mrecAdView.load()
    bannerAdView.load()
}
```

### Deallocation

`SellwildAdView` automatically cleans up in its `deinit`:

- Invalidates the refresh timer.
- Detaches its delegate from the underlying `AdManagerBannerView` to break the retain cycle.

### Memory Considerations

- Each `SellwildAdView` maintains its own `AdManagerBannerView` instance.
- Avoid creating ad views in tight loops or reusable cells without proper reuse logic.
- For table or collection views, create ad views outside of `cellForRowAt` and embed them in dedicated cells.

---

## Troubleshooting

### Common Issues

#### No ads are loading

| Symptom | Cause | Solution |
|---------|-------|----------|
| Blank ad view, no delegate callbacks | ATS blocking network requests | Add the domain exceptions listed in [Info.plist Configuration](#infoplist-configuration) |
| `sellwildAdViewDidLoad` fires but no creative appears | No fill from bidders | Verify your `partnerCode` and `accountId` are correct. Check that the `endpoint` URL is reachable. |
| Ads load in simulator but not on device | Network configuration difference | Ensure the device has internet access and is not on a restricted network that blocks ad domains. |

#### GDPR blocking ads

| Symptom | Cause | Solution |
|---------|-------|----------|
| Ads stop loading after CMP appears | `IABTCF_gdprApplies` is `1` with no valid consent string | Ensure your CMP writes `IABTCF_TCString` to `UserDefaults` before any ad views call `load()`. |
| Only some bidders return bids | Bidders without GDPR consent are suppressed | This is expected behavior. Bidders that require consent and do not receive it will not bid. |

#### Prebid Server errors

| Symptom | Cause | Solution |
|---------|-------|----------|
| `didFailWithError` with network error | Incorrect `endpoint` URL | Verify the URL is `https://prebid.sellwild.com/openrtb2/auction` |
| Timeout errors | `timeout` too low | Increase `PrebidServerConfig.timeout` (default: 1500 ms). For slow networks, consider 2500 ms. |
| No bids returned | Bidder misconfiguration | Confirm the bidder codes in `bidders` match your Prebid Server account configuration. |

#### Ad refresh not working

| Symptom | Cause | Solution |
|---------|-------|----------|
| Ads never refresh | `adRefreshMaxMobile` is `0` | Set `adRefreshMaxMobile` to a value greater than `0`. |
| Refresh stops early | Maximum refresh count reached | Increase `adRefreshMaxMobile` or accept the cap. |
| Refresh continues in background | `pause()` not called | Call `pause()` in `viewDidDisappear`. |

### Debug Mode

Enable verbose logging to diagnose integration issues:

```swift
config.debug = true
```

This enables verbose Prebid Mobile and Google Mobile Ads logging on the Xcode console. Filter by the following subsystems while running on a simulator or attached device:

- `Sellwild` -- SDK lifecycle and bridge events.
- `PrebidMobile` -- the OpenRTB request and bid response.
- `Google` -- GMA load, render, and impression events.

---

## API Reference

### SellwildConfig

Primary configuration object. All ad views and feeds read from this struct.

```swift
public struct SellwildConfig: Codable {
    public var partnerCode: String
    public var appBundleId: String?
    public var appStoreUrl: String?
    public var prebidServer: PrebidServerConfig?
    public var adRefreshMaxMobile: Int           // default: 0 (disabled)
    public var adRefreshInterval: TimeInterval   // default: 30.0
    public var debug: Bool                       // default: false
    // ... additional display and ad network properties
}
```

### AdSize

Predefined ad unit dimensions.

| Case | Dimensions | Usage |
|------|-----------|-------|
| `.banner320x50` | 320 x 50 | Standard mobile banner |
| `.mrec300x250` | 300 x 250 | Medium rectangle (MREC) |
| `.leaderboard728x90` | 728 x 90 | Tablet leaderboard |
| `.halfPage300x600` | 300 x 600 | Half-page unit |
| `.wideSkyscraper160x600` | 160 x 600 | Wide skyscraper |

### SellwildAdView (UIKit)

```swift
// Initialization
let adView = SellwildAdView(config: config, adSize: .mrec300x250, zoneId: nil)
adView.delegate = self

// Methods
adView.load()    // Load or reload the ad
adView.pause()   // Stop the refresh timer

// House-ad fallback listing (feed MREC only; set by SellwildFeedView).
adView.houseFallbackListing = listing   // public; external callers rarely need this
```

### SellwildAdViewDelegate

```swift
@objc public protocol SellwildAdViewDelegate: AnyObject {
    @objc optional func sellwildAdViewDidLoad(_ adView: SellwildAdView)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didReceiveImpressionForZoneId zoneId: String)
    @objc optional func sellwildAdViewDidRecordClick(_ adView: SellwildAdView)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didFailWithError error: Error)
    // Fires when a house ad backfilled an empty slot (a no-fill). NOT a paid
    // impression — report it separately.
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didRecordHouseImpressionForZoneId zoneId: String)
    // Fires when Boltive blocked the rendered creative (MOBILE_BOLTIVE_ENABLED
    // only). The SDK already shows the house ad and re-auctions.
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didBlockAdForZoneId zoneId: String)
}
```

### SellwildAdBanner (SwiftUI)

```swift
SellwildAdBanner(
    config: config,
    adSize: .banner320x50,
    zoneId: nil,
    onImpression: { /* ... */ },
    onError: { error in /* ... */ }
)
.frame(width: 320, height: 50)
```

### SellwildFeed (SwiftUI)

```swift
SellwildFeed(
    config: config,
    onListingTap: { listing in false }, // false = SDK opens SFSafariViewController
    onAdImpression: { zoneId in /* ... */ },
    onAdClicked: { zoneId in /* ... */ },
    onLoad: { /* ... */ },
    onError: { message in /* ... */ }
)
```

### SellwildAPIClient

```swift
// Singleton
SellwildAPIClient.shared

// Callback-based
SellwildAPIClient.shared.fetchListings(config: config) { result in
    switch result {
    case .success(let response):
        // response.listings: [SellwildListing]
        print("Loaded \(response.listings.count) listings")
    case .failure(let error):
        print("Listings error: \(error.localizedDescription)")
    }
}

// Async/await (iOS 15+)
let response = try await SellwildAPIClient.shared.fetchListings(config: config)

// Cache management
SellwildAPIClient.shared.clearCache()
```
