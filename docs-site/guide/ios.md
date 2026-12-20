# iOS

This guide covers everything you need to add the Sellwild SDK to an iOS app: install, set up `Info.plist`, configure, and show a feed or banners. For the shortest path, see [Quick start](/guide/quick-start).

## Requirements

| Item | Minimum |
|---|---|
| iOS deployment target | 15.0 |
| Swift tools (Swift Package Manager) | 5.9 |
| Google Mobile Ads | 13.x (installed for you) |

You also need a partner code and slug from Sellwild, and a zone ID for each banner placement. See [Before you start](/guide/before-you-start).

## Install

Use Swift Package Manager or CocoaPods, not both.

### Swift Package Manager

1. In Xcode, choose **File > Add Package Dependencies**.
2. Enter `https://github.com/Antengo/sellwild-sdk.git`.
3. Choose **Up to Next Major Version** from `1.11.2`.
4. Add the **SellwildSDK** library to your app target.

Or in a `Package.swift` manifest:

```swift
dependencies: [
    .package(url: "https://github.com/Antengo/sellwild-sdk.git", from: "1.11.2"),
],
targets: [
    .target(
        name: "YourApp",
        dependencies: [.product(name: "SellwildSDK", package: "sellwild-sdk")]
    ),
]
```

Xcode resolves the SDK's dependencies, including Google Mobile Ads, for you.

### CocoaPods

Add all three lines to your `Podfile`:

```ruby
platform :ios, '15.0'

target 'YourApp' do
  use_frameworks! :linkage => :static

  pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.2'
  pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
  pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
end
```

Then run `pod install` and open the `.xcworkspace`.

Why the `:git` and `:tag` lines: the CocoaPods trunk stopped accepting new versions, so these releases are only available from their Git tags. A plain `pod 'SellwildSDK'` installs an old version. To upgrade, change the tags to the versions in the [changelog](/guide/changelog). Google Mobile Ads still comes from the trunk as usual.

`:linkage => :static` is needed because Google Mobile Ads ships as a static framework.

## Info.plist

### GADApplicationIdentifier (required)

The SDK renders ads with Google Mobile Ads, and starts it when you call `configure()`. Google Mobile Ads needs your app ID:

```xml
<key>GADApplicationIdentifier</key>
<string>ca-app-pub-XXXXXXXXXXXXXXXX~YYYYYYYYYY</string>
```

Use the AdMob or Ad Manager app ID you already have for this app. If Sellwild runs your Ad Manager setup, Sellwild gives you the ID. Without it, Google Mobile Ads stops the app when it starts.

### SKAdNetworkItems (recommended)

Advertisers that run app-install campaigns need SKAdNetwork IDs in the bid request. Ask Sellwild for the current list and add it next to any IDs you already list for other ad SDKs:

```xml
<key>SKAdNetworkItems</key>
<array>
    <dict>
        <key>SKAdNetworkIdentifier</key>
        <string>example123.skadnetwork</string>
    </dict>
    <!-- one <dict> per ID from Sellwild -->
</array>
```

The SDK sends these only when it knows your App Store URL (`appStoreUrl`, set by Sellwild or in [`configure()`](#configure)).

### NSUserTrackingUsageDescription (only if your app asks for tracking)

The SDK never shows the App Tracking Transparency prompt. Add this key only if your app shows the prompt itself. See [Privacy and consent](/guide/privacy).

The SDK uses HTTPS for all its traffic. It needs no App Transport Security exceptions.

## Configure

Call `SellwildSDK.configure` once, early, for example when your app starts. It downloads your app's settings from Sellwild and starts the ad SDKs. Keep the returned `SellwildConfig` and pass it to every Sellwild view.

```swift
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
```

The closure is optional. Use it to set values your app knows:

| Field | What it does |
|---|---|
| `appStoreUrl` | Your App Store URL. Usually set by Sellwild. On iOS, ad requests identify your app by the numeric App Store ID in this URL, or by your app's own bundle ID when there is no URL, so you don't need to set a bundle ID. |
| `geo` | The user's location, if your app knows it. See [Audience signals](/guide/audience-signals). |
| `debug` | Turns on detailed logs. See [Debug mode](#debug-mode). |

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

`configure` never throws. It waits up to `timeout` seconds (5 by default) for the download. If it can't reach Sellwild:

- It uses the settings it saved the last time it succeeded, so ads keep working offline.
- On a first launch with no network, it returns defaults. Defaults have no ad placements, so no ads load until a later `configure` call succeeds.
- If Sellwild has removed your app's settings, it deletes the saved copy and returns defaults.

## Marketplace feed

The feed is a full-screen, scrolling list of marketplace listings with ads between them. Sellwild sets which listings appear, where the ads go and how the feed looks.

### UIKit

```swift
import UIKit
import SellwildSDK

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
```

Every delegate method is optional. `load()` fetches listings and draws the feed; call `refresh()` to fetch again. Users can also pull to refresh.

### SwiftUI

```swift
import SwiftUI
import SellwildSDK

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
```

Pass the callbacks in this order: `onListingTap`, `onAdImpression`, `onAdClicked`, `onLoad`, `onError`. Each is optional. `SellwildFeed` calls `load()` for you. For the content-height, ready and house-ad callbacks, use `SellwildFeedView` in UIKit.

### Inside a scroll view

To show the feed as part of a longer scrolling screen, turn off the feed's own scrolling. The feed then sizes itself to its full height, so Auto Layout can place it in a stack view:

```swift
import UIKit
import SellwildSDK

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
```

With `scrollEnabled = false`:

- The feed draws every row at once, so use it for a feed of moderate length.
- Pull to refresh is off. Call `refresh()` from your own control if you need it.
- `contentHeight` returns the current height, and `sellwildFeed(_:didChangeContentHeight:)` reports each change, in points.

More on sizing: [Ad sizes and layout](/guide/ad-sizes).

## Banners

A banner shows one ad in a fixed slot. Pass the ad size and the zone ID Sellwild gave you for that placement. The sizes are `.banner320x50`, `.mrec300x250`, `.leaderboard728x90`, `.halfPage300x600` and `.wideSkyscraper160x600`; see [Ad sizes and layout](/guide/ad-sizes).

### UIKit

```swift
import UIKit
import SellwildSDK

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
```

### SwiftUI

```swift
import SwiftUI
import SellwildSDK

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
```

`SellwildAdBanner` calls `load()` for you. It offers only the impression and error callbacks; for the others, use `SellwildAdView`.

## Listing taps

When a user taps a listing, the feed asks its delegate first. Return `false` and the SDK opens the listing in an in-app Safari view. Return `true` to handle the tap yourself:

```swift
func sellwildFeed(_ feed: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool {
    guard let link = listing.tapURL(partnerCode: feed.config.partnerCode, bhTag: feed.config.bhTag),
          let url = URL(string: link) else { return false }
    UIApplication.shared.open(url)
    return true
}
```

`tapURL(partnerCode:bhTag:)` builds the same link the SDK would open. In SwiftUI, return `true` or `false` from `onListingTap`.

## Your own listing UI

To draw listings in your own views instead of the feed, fetch them with `SellwildAPIClient`:

```swift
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
```

A completion-handler version, `fetchListings(config:completion:)`, is also available. Each `SellwildListing` has `id`, `title`, `price`, `currency`, `photos`, `user` and more; `displayPrice` and `primaryPhoto` are shortcuts. A photo `url` can be an `https` URL or a `data:` URI, so handle both. Open taps with `tapURL(partnerCode:bhTag:)` as above. Full list: [API reference](/guide/api-reference).

## Lifecycle

Banners may refresh on a schedule Sellwild sets.

- `pause()` stops refresh and keeps the current ad on screen. `resume()` starts it again. Call them when a screen with a banner goes out of view and comes back, as in the [UIKit banner example](#uikit-1).
- A banner removed from the window pauses by itself and resumes when it is added again. The ads inside the feed work the same way as they scroll in and out.
- There is no `destroy()` on iOS. Remove the view and release it to stop it.

## Callbacks

| `SellwildAdViewDelegate` (banner) | `SellwildFeedViewDelegate` (feed) | Fires when |
|---|---|---|
| `sellwildAdViewDidLoad(_:)` | `sellwildFeedDidLoad(_:)` | The banner loaded an ad, or the feed finished fetching (also when it found no listings) |
| | `sellwildFeed(_:didBecomeReadyWithListingCount:)` | The feed has its listings; `0` means it is empty |
| `sellwildAdView(_:didReceiveImpressionForZoneId:)` | `sellwildFeed(_:didRecordAdImpressionForZoneId:)` | An ad creative rendered. Not a billing or viewability count |
| `sellwildAdViewDidRecordClick(_:)` | `sellwildFeed(_:didRecordAdClickForZoneId:)` | The user tapped an ad |
| `sellwildAdView(_:didRecordHouseImpressionForZoneId:)` | `sellwildFeed(_:didRecordHouseAdImpressionForZoneId:)` | No paid ad won, and a Sellwild house ad filled the slot. Unpaid |
| `sellwildAdView(_:didBlockAdForZoneId:)` | | Ad-quality scanning blocked the creative and replaced it |
| `sellwildAdView(_:didRenderWithSize:)` | `sellwildFeed(_:didChangeContentHeight:)` | The ad's actual size, or the feed's new height, in points |
| `sellwildAdView(_:didFailWithError:)` | `sellwildFeed(_:didFailWithError:)` | No ad, or the feed couldn't load |

What each event means on every platform, and how to report them: [Ad events](/guide/ad-events).

## Privacy

- The SDK reads the consent your consent tool stores on the device. Ask for consent before you load ads where the law requires it.
- The SDK never shows the App Tracking Transparency prompt or asks for location. If your app already has those permissions and consent allows it, ad requests include the advertising identifier or location.
- What the SDK collects, stores and sends, your App Privacy answers and the privacy manifest: [Privacy and consent](/guide/privacy).

## Debug mode

Set `debug` in the `configure` closure, as in [Configure](#configure), to get detailed ad-request logs in the Xcode console. Turn it off in release builds.

## Troubleshooting

| Problem | What to check |
|---|---|
| The app stops at launch with a Google Mobile Ads error | Add [`GADApplicationIdentifier`](#gadapplicationidentifier-required) to `Info.plist`. |
| `pod install` finds an old SellwildSDK, or can't find 1.11.2 | Use the [`:git` and `:tag` lines](#cocoapods) for all three pods. |
| A banner fails with an error about a missing zone ID | Pass the zone ID Sellwild gave you: `SellwildAdView(config:adSize:zoneId:)`. |
| No ads on first launch without network, then ads later | Expected: `configure` returned defaults. Ads load after a later `configure` succeeds. See [Configure](#configure). |
| The feed is empty (`didBecomeReadyWithListingCount` reports `0`) | Check the partner code and slug. If they're right, contact Sellwild. |
| The feed has zero height inside a scroll view | Set `scrollEnabled = false` and give it width constraints, or size it from `didChangeContentHeight`. See [Inside a scroll view](#inside-a-scroll-view). |

More: [Troubleshooting](/guide/troubleshooting). Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
