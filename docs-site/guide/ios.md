# iOS

Add the Sellwild SDK to an iOS app: install, set up `Info.plist`, configure, and show a feed or banners. For the shortest path, see [Quick start](/guide/quick-start).

## Requirements

| Item | Minimum |
|---|---|
| iOS deployment target | 15.0 |
| Xcode | 16.4, from the release after 1.15.0 |
| Swift tools (Swift Package Manager) | 5.9 |
| Google Mobile Ads | 13.x (installed for you) |

You also need a partner code and slug from Sellwild, and a zone ID for each banner placement. See [Before you start](/guide/before-you-start).

## Install

Use Swift Package Manager or CocoaPods, not both.

### Swift Package Manager

1. In Xcode, choose **File > Add Package Dependencies**.
2. Enter `https://github.com/Antengo/sellwild-sdk.git`.
3. Choose **Up to Next Major Version** from `1.15.0`.
4. Add the **SellwildSDK** library to your app target.

Or in a `Package.swift` manifest:

```swift
dependencies: [
    .package(url: "https://github.com/Antengo/sellwild-sdk.git", from: "1.15.0"),
],
targets: [
    .target(
        name: "YourApp",
        dependencies: [.product(name: "SellwildSDK", package: "sellwild-sdk")]
    ),
]
```

### CocoaPods

Add all three pods to your `Podfile`:

```ruby
platform :ios, '15.0'

target 'YourApp' do
  use_frameworks! :linkage => :static

  pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.15.0'
  pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
  pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
end
```

Then run `pod install` and open the `.xcworkspace`.

These versions are available only from their Git tags, not from the CocoaPods trunk, so keep the `:git` and `:tag` lines. A plain `pod 'SellwildSDK'` installs an old version. To upgrade, change the tags; see the [changelog](/guide/changelog).

## Info.plist

### GADApplicationIdentifier (required)

The SDK renders ads with Google Mobile Ads, which `configure()` starts. Google Mobile Ads needs your app ID:

```xml
<key>GADApplicationIdentifier</key>
<string>ca-app-pub-XXXXXXXXXXXXXXXX~YYYYYYYYYY</string>
```

Use the AdMob or Ad Manager app ID you already have for this app, or the one your Sellwild contact gives you. Without it, Google Mobile Ads crashes the app when it starts.

### SKAdNetworkItems (recommended)

Advertisers running app-install campaigns need SKAdNetwork IDs. Ask Sellwild for the current list and add it next to any IDs you already have for other ad SDKs:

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

The SDK sends SKAdNetwork data only when it knows your App Store URL (`appStoreUrl`, set by Sellwild or in [`configure()`](#configure)).

### NSUserTrackingUsageDescription (only if your app asks for tracking)

The SDK never shows the App Tracking Transparency prompt. Add this key only if your app shows it. See [Privacy and consent](/guide/privacy).

The SDK uses HTTPS for all its traffic, so it needs no App Transport Security exceptions.

## Configure

Call `SellwildSDK.configure` once, early. It downloads your app's settings from Sellwild and starts the ad SDKs. Keep the returned `SellwildConfig` and pass it to every Sellwild view.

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
| `appStoreUrl` | Your App Store URL. Usually set by Sellwild. Ad requests identify your app by the numeric App Store ID in this URL, or by your bundle ID when there is no URL. |
| `geo` | The user's location, if your app knows it. See [Audience signals](/guide/audience-signals). |
| `debug` | Logs ad requests in detail to the Xcode console. Turn it off in release builds. |

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

`configure` never throws. It waits up to `timeout` seconds (default 5) for the download. If it can't reach Sellwild:

- It uses the settings it saved after the last successful download.
- If there are none yet (a first launch with no network), it returns defaults. The feed then shows listings but no ads until a later `configure` succeeds.
- If Sellwild has removed your app's settings, it deletes the saved copy and returns defaults.

### Calling it more than once

From 1.15.0, `configure` is safe to call on every screen. It returns settings downloaded in the last 5 minutes at once, and calls made at the same time share one download. After 5 minutes the next call downloads again and waits for it, so a change Sellwild makes reaches an open app within about 5 minutes. Your `overrides` run on every call. To force a new download, call `SellwildSDK.clearRemoteConfigCache()` first.

Before 1.15.0, every call downloads the settings, so call it once and keep the result.

### Start without waiting for the download

When it has no recent settings, `configure` waits for the download before it returns. Pass `useCachedConfigFirst: true` to get the settings saved by an earlier download at once; the SDK then downloads the current ones in the background and saves them for the next `configure` call. A change Sellwild makes to your settings therefore reaches your app one call later, usually on the next launch. On a first launch, with nothing saved, the call waits as usual.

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
            feedView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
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

Every delegate method is optional. `load()` fetches listings and draws the feed; `refresh()` fetches again. Users can also pull to refresh.

After 1.15.0, the feed draws in steps, so a slow connection doesn't hold back the ads:

- If the listings take more than 1.5 seconds, the ads show first and the listings join them.
- `sellwildFeedDidLoad` and `didBecomeReadyWithListingCount` fire once per load, when the listings are on screen.
- Local listings, if Sellwild has turned them on for your app, are added up to 2 seconds later, below what the user has already seen. They aren't in the count.
- If `refresh()` fails, the listings on screen stay and `didFailWithError` fires.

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

`SellwildFeed` calls `load()` for you. Its callbacks are all optional and must be passed in this order: `onListingTap`, `onAdImpression`, `onAdClicked`, `onLoad`, `onError`. For the ready, content-height and house-ad callbacks, use `SellwildFeedView`.

### Inside a scroll view

To show the feed as part of a longer scrolling screen, set `feed.scrollEnabled = false` and add it to a stack view inside your `UIScrollView`. The feed then sizes itself to its content with Auto Layout, and pull to refresh is off. Code and details: [Ad sizes and layout: Feed inside a scroll view](/guide/ad-sizes#feed-inside-a-scroll-view).

### Dark mode

From 1.12.0, set `colorMode` to keep the feed's header text ("Marketplace" and "Powered by Sellwild") readable on light and dark screens. The header then switches to light or dark text when its own color would be hard to read on the feed's background. It is off unless you set it:

| `colorMode` | Use it when |
|---|---|
| `.system` | Your app follows the device's dark mode. |
| `.light` or `.dark` | Your app has its own theme setting, or only one theme. The device's dark mode is ignored. |
| `.unspecified` | Default. Nothing changes: the header keeps its configured colors. |

```swift
feed.colorMode = isDarkTheme ? .dark : .light
```

With `.light` or `.dark`, set it again if your app changes theme while the feed is on screen. The setting is on `SellwildFeedView`; in SwiftUI, host that view in a `UIViewRepresentable`.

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
            adView.heightAnchor.constraint(equalToConstant: 50)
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

`SellwildAdBanner` calls `load()` for you. It has only the impression and error callbacks; for the others, use `SellwildAdView`.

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

`tapURL(partnerCode:bhTag:)` builds a link that opens the listing. After 1.15.0, add `linkRules: feed.config.linkRules` to use the link rules Sellwild sets for your app, as the SDK's own taps do. In SwiftUI, return `true` or `false` from `onListingTap`.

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

There is also a completion-handler version, `fetchListings(config:completion:)`. Each `SellwildListing` has `id`, `title`, `price`, `currency`, `photos`, `user` and more; `displayPrice` and `primaryPhoto` are shortcuts. A photo `url` can be an `https` URL or a `data:` URI, so handle both. Open taps with `tapURL(partnerCode:bhTag:)` (after 1.15.0, add `linkRules: config.linkRules`). Listings you draw yourself carry no ads; add `SellwildAdView` slots where you want them. Full list: [API reference](/guide/api-reference).

## Lifecycle

Banners may refresh on a schedule Sellwild sets.

- `pause()` stops refresh and keeps the current ad on screen; `resume()` starts it again. Call them when a screen with a banner goes out of view and comes back, as in the [UIKit banner example](#uikit-1).
- A banner removed from the window pauses by itself and resumes when it is added again. Ads inside the feed do the same as they scroll in and out.
- There is no `destroy()` on iOS. Remove the view and release it.

## Callbacks

Banner (`SellwildAdViewDelegate`): `sellwildAdViewDidLoad`, `didReceiveImpressionForZoneId`, `sellwildAdViewDidRecordClick`, `didFailWithError`, `didRenderWithSize`, `didRecordHouseImpressionForZoneId`, `didBlockAdForZoneId`.

Feed (`SellwildFeedViewDelegate`): `didTapListing`, `sellwildFeedDidLoad`, `didBecomeReadyWithListingCount`, `didRecordAdImpressionForZoneId`, `didRecordAdClickForZoneId`, `didRecordHouseAdImpressionForZoneId`, `didFailWithError`, `didChangeContentHeight`.

Every method is optional. Impression callbacks fire when an ad creative renders; they are not billing or viewability counts. House-ad callbacks mean an unpaid Sellwild fill. When each one fires: [Ad events](/guide/ad-events).

## Privacy

The SDK reads the consent your consent tool stores on the device, and never shows the App Tracking Transparency or location prompts. What it collects and sends, your App Privacy answers and the privacy manifest: [Privacy and consent](/guide/privacy).

## Troubleshooting

| Problem | What to check |
|---|---|
| The app crashes with a Google Mobile Ads error | Add [`GADApplicationIdentifier`](#gadapplicationidentifier-required) to `Info.plist`. |
| `pod install` finds an old SellwildSDK, or can't find 1.15.0 | Use the [`:git` and `:tag` lines](#cocoapods) for all three pods. |
| A banner fails with an error about a missing zone ID | Pass the zone ID Sellwild gave you: `SellwildAdView(config:adSize:zoneId:)`. |
| The feed has no ads on a first launch without network | Expected: `configure` returned defaults. Ads appear after a later `configure` succeeds. See [Configure](#configure). |
| The feed is empty (`didBecomeReadyWithListingCount` reports `0`) | Check the partner code and slug. If they're right, contact Sellwild. |
| The feed has zero height inside a scroll view | Set `scrollEnabled = false`. See [Inside a scroll view](#inside-a-scroll-view). |
| The feed's title is hard to read in dark mode | Update to 1.12.0 or later and set [`colorMode`](#dark-mode). |

More: [Troubleshooting](/guide/troubleshooting). Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
