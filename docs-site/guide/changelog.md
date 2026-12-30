# Changelog and upgrading

iOS, Android and React Native share one version number and are released together. The current version is **1.15.0**.

## Next release

Not out yet. Most apps don't need to change any code, but check three things: your store privacy answers against [Privacy](/guide/privacy), any code that relies on how the feed loads, and the packaging notes just below.

**Packaging**

The SDK now comes compiled, not as source. Install lines, module names, package names and tags stay the same.

- iOS: you need Xcode 16.4 or later.
- Swift Package Manager: the package is for iOS only. It no longer lists macOS.
- React Native and `@sellwild/sdk-core`: import from the package name only. Paths into the package, such as `@sellwild/react-native-sdk/src/...`, are gone.
- Android: there is no sources jar, so your IDE shows the SDK's names and types but not its code. Classes that aren't for apps have short names, such as `com.sellwild.sdk.a`, in stack traces too.

**The feed, on every platform**

- When the listings take more than 1.5 seconds, the ads show first and the listings join them.
- `onLoad`, `onFeedReady` and their iOS versions are called once per load, when the listings are on screen. If Sellwild has turned on local listings for your app, those are added up to 2 seconds later, below what the user has already seen, and aren't in the ready count.
- A failed listings download is tried once more. If a refresh fails, the listings on screen stay. One broken listing no longer fails the whole feed.
- A listing opens its own link only when that is a full `http` or `https` address. Any other opens the listing's page on sellwild.com.
- sellwild.com links carry the install ID as `sw_wuid`.
- Android: new `urlFor` on `SellwildFeedView` gives the exact link the SDK would open for a listing. React Native: `useSellwildListings` has it too.

**What the SDK sends to Sellwild**

- Taps on listings, also when your app handles the tap, and which listings the user saw.
- Failure, load time, low memory, crash and hang reports, about the SDK's own code only.

**Banners and settings**

- Android: `load()` before `setup()` on a banner calls `onAdFailed`. Before, it only wrote a line to Logcat.
- Android: a feed that is put on screen while your app is in the background loads when the user comes back.
- Android and React Native: if your app turns the event queue off (`SellwildEventQueue.enabled = false`, or `eventQueue.setEnabled(false)` in `@sellwild/sdk-core`), Sellwild's settings no longer turn it back on.
- iOS: new installs, and ones that update, keep the same install ID, written in lower case.
- Very large numbers in the settings Sellwild sends can no longer crash an app.

## Versions

Changes that affect your app. Internal fixes are left out.

| Version | Changes |
|---|---|
| **1.15.0** | All platforms: `configure` is now safe to call on every screen. It reuses settings downloaded in the last 5 minutes, and calls made at the same time share one download; after that the next call downloads them again and waits. `overrides` still apply on every call. iOS and Android: new `SellwildSDK.clearRemoteConfigCache()` makes the next `configure` download again. React Native: `configure` now follows the same rules as native apps. It falls back to the settings saved on the device when a download fails, supports `useCachedConfigFirst`, and picks up changed settings without an app restart. See [iOS](/guide/ios), [Android](/guide/android) and [React Native](/guide/react-native). You don't need to change any code. |
| **1.14.0** | iOS and Android, including React Native apps: the SDK's own analytics events now follow the feed or banner from start to finish: loaded, first ad request, seen on screen, listings that failed to load, and taps on listings as well as ads. The SDK sends them to Sellwild; your app's callbacks are unchanged. Sellwild can turn on more detailed events for a while when looking into a problem; they are off by default. [Privacy](/guide/privacy) lists what is sent, so check your store privacy answers against it. You don't need to change any code. |
| **1.13.0** | iOS and Android: `configure` takes a new `useCachedConfigFirst` option that returns the settings saved by an earlier launch at once, without waiting for the download. It is off unless you set it; not available in React Native yet. See [iOS](/guide/ios) and [Android](/guide/android). Android: new `updateConfig` on `SellwildAdView` replaces a banner's config without asking for a new ad. Fixes: ads with video or audio no longer keep the page busy while muted; each ad row in a feed keeps its own refresh limit when rows are reused; a slot that stopped after repeated failed requests starts again when it returns to the screen; one failed settings download no longer discards the saved settings. React Native: the banner keeps its ad when unrelated `config` values change, and the Android banner applies the same remote settings as the feed. Several new ad settings are off until Sellwild switches them on for your app. You don't need to change anything. |
| **1.12.2** | Android: the SDK sends its analytics events in batches, at most 10 seconds apart, as iOS already does, so it opens fewer network connections. Events still waiting are sent when your app goes to the background. You don't need to change anything. |
| **1.12.1** | Android: banners send no ad requests while your app is in the background. A slot without an ad asks again as soon as the app reopens. You don't need to change anything. |
| **1.12.0** | iOS and Android: new `colorMode` on `SellwildFeedView` keeps the feed's title readable on light and dark screens. It is off unless you set it. See Dark mode for [iOS](/guide/ios#dark-mode) and [Android](/guide/android#dark-mode). |
| **1.11.2** | iOS: an ad that is still loading when its view scrolls off screen now finishes loading, instead of leaving the slot blank. iOS: the refresh limit Sellwild sets now applies to every banner. CocoaPods: `SellwildPrebid` and `SellwildPrebidGAMEventHandlers` move to tag `1.5.1`. |
| **1.11.1** | Banners stop refreshing after several failed auctions in a row. React Native: `SellwildBanner` type-checks under TypeScript 6. |
| **1.11.0** | **iOS minimum is now 15.0.** iOS uses a newer Prebid Mobile (3.4.1). CocoaPods installs now need the `SellwildPrebid` and `SellwildPrebidGAMEventHandlers` lines from the git tag (see [Upgrading](#upgrading)). |
| **1.10.1** | React Native: the Android bridge compiles on React Native 0.76 and later. |
| **1.10.0** | **Not on the CocoaPods trunk.** From this version, install with Swift Package Manager or with a git-tag line in your Podfile. Tablets can get their own banner sizes, when Sellwild sets them. iOS: ad rows in the feed fit the creative that renders. |
| **1.9.0** | iOS and Android: if your app's settings can't be downloaded at launch, the SDK uses the last copy it saved. The feed keeps showing ad rows when the listings request fails. iOS: the SKAdNetwork signal is sent again when your App Store URL is set. |
| **1.8.1** | A banner never reports a 0x0 size. React Native: feed ad-row callbacks always pass the zone ID as a string. |
| **1.8.0** | **Breaking: the WebView widget is removed** (iOS `SellwildWidgetView` and SwiftUI `SellwildWidget`, Android `SellwildWidgetView`, React Native `<SellwildWidget>`). Use the native feed; see [Migrating](#migrating-from-the-web-widget-view-to-the-native-feed). React Native no longer depends on `react-native-webview`. The Flutter SDK is discontinued. `configure()` now prepares the ad SDKs automatically on Android and React Native. React Native: new `consumeListingTaps` prop on `<SellwildFeed>`; the return value of `onListingTap` is ignored. Android: new `SellwildFeedView.destroy()`. New ad-blocked callbacks for optional ad-quality scanning. |
| **1.7.4** | Android: the feed reports its new content height when an ad row changes size. |
| **1.7.3** | `onFeedReady` on iOS (`sellwildFeed(_:didBecomeReadyWithListingCount:)`) and React Native. iOS: fixes a hang related to the app's audio session. |
| **1.7.2** | Android: new `onFeedReady(listingCount)` feed callback, and the feed recovers if it is removed from the screen while loading. |
| **1.7.1** | iOS: banners pause refresh while off screen. iOS: fixes a deadlock while the ad SDKs start up. |
| **1.7.0** | House ads: a Sellwild house ad fills a slot when no paid ad wins, with new house-impression callbacks. |
| **1.6.0** | The feed can be embedded in your own scroll view (`scrollEnabled = false`, with content-height callbacks). |
| **1.5.0** | New `setExternalUserIds` and `setGeo` ([Audience signals](/guide/audience-signals)). Banners can show more than one size, and report the size that rendered (iOS `sellwildAdView(_:didRenderWithSize:)`, Android `onAdResize`). Video ads in banner slots, when Sellwild turns them on. |
| **1.4.x** | The SDK's copy of Prebid Mobile no longer clashes with a Prebid Mobile your app already uses, including from Objective-C (1.4.3). React Native: iOS autolinking fixes. |
| **1.3.5** | **Native marketplace feed**: `SellwildFeedView` (iOS UIKit, Android Views), `SellwildFeed` (SwiftUI, Compose) and React Native `<SellwildFeed>`. |
| **1.3.1** | Swift Package Manager: `Package.swift` is at the repository root. |
| **1.3.0** | **Banners render natively** with Google Mobile Ads and Prebid Mobile, instead of in a WebView. Android `minSdk` is now 23. Your app must set a Google Mobile Ads app ID: `GADApplicationIdentifier` on iOS, `com.google.android.gms.ads.APPLICATION_ID` on Android. |

## Upgrading

### CocoaPods: use the git-tag lines (1.10.0 and later)

The CocoaPods trunk no longer accepts new versions, so 1.10.0 and later are not on it. Without the git-tag lines, CocoaPods finds 1.9.0 or fails with `could not find compatible versions`. In your `Podfile`:

```ruby
platform :ios, '15.0'
use_frameworks! :linkage => :static

pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.15.0'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

Then run `pod install --repo-update`. React Native apps add the same lines to `ios/Podfile`. Swift Package Manager users only change the version: `.package(url: "https://github.com/Antengo/sellwild-sdk.git", from: "1.15.0")`.

### iOS 15 (1.11.0 and later)

Raise your deployment target to iOS 15.0 in Xcode and in your `Podfile`.

### Android Maven repository

The Android SDK is published to Sellwild's Maven repository. If your build can't find `com.sellwild:sdk`, add it:

```groovy
repositories {
    google()
    mavenCentral()
    maven { url "https://maven.sellwild.com/releases" }
}
```

See the [Android guide](/guide/android) for the Kotlin DSL form.

React Native apps on Kotlin 1.9 also need the Kotlin pin in the [React Native guide](/guide/react-native#android).

### Prewarming is automatic (1.8.0 and later)

`configure()` prepares the ad SDKs for you, so the first ad loads faster. If you called `SellwildSDK.prewarm(...)` (Android) or `prewarm(config)` (React Native) after `configure()`, you can remove the call. It is harmless to keep.

### React Native listing taps (1.8.0 and later)

From 1.8.0 the return value of `onListingTap` is ignored, so returning `true` no longer stops the SDK from opening a listing. To open listings in your own screen, set `consumeListingTaps` on `<SellwildFeed>`.

## Migrating from the web widget view to the native feed

The WebView widget was removed in 1.8.0. Apps that still use it won't compile against 1.8.0 or later. Replace it with the native feed:

| Platform | Remove | Use instead |
|---|---|---|
| iOS UIKit | `SellwildWidgetView`, `SellwildWidgetViewDelegate` | `SellwildFeedView`, `SellwildFeedViewDelegate` |
| SwiftUI | `SellwildWidget` | `SellwildFeed` |
| Android | `SellwildWidgetView` | `SellwildFeedView`, `SellwildFeedView.Listener` (or Compose `SellwildFeed`) |
| React Native | `<SellwildWidget>` | `<SellwildFeed>` |

Every row of the feed is native: listing cards, and ads between them. The listings, the ad placements and the feed's look come from your app's settings, so you only pass the config from `configure()`.

### Steps

1. **Upgrade** to 1.15.0. On iOS with CocoaPods, use the [git-tag lines](#cocoapods-use-the-git-tag-lines-1-10-0-and-later).
2. **Swap the component.** For React Native:

   ```tsx
   import { SellwildFeed } from '@sellwild/react-native-sdk';

   <SellwildFeed
     config={config}
     onFeedReady={(count) => console.log('Listings:', count)}
     onError={(err) => console.warn(err.message)}
   />
   ```

   For iOS and Android, see the feed sections of the [iOS](/guide/ios) and [Android](/guide/android) guides.
3. **Decide who opens listings.** By default the feed opens a tapped listing in an in-app browser (SFSafariViewController or Custom Tabs). To use your own screen instead:
   - iOS: return `true` from `sellwildFeed(_:didTapListing:)`.
   - Android: return `true` from `Listener.onListingTap(listing)`.
   - React Native: set `consumeListingTaps` and handle `onListingTap`.
4. **Move your callbacks.** The widget's ad-impression callback becomes the feed's `didRecordAdImpressionForZoneId` (iOS), `onAdImpression` (Android and React Native). See [Ad events](/guide/ad-events) for the rest.
5. **React Native only:** if nothing else in your app uses `react-native-webview`, you can uninstall it, then run `pod install`.
6. **Rebuild** the app. A JavaScript reload isn't enough to pick up the native views.

If the feed shows a "not available" placeholder in development, the native bridge isn't in your build: run `pod install` and rebuild. If ads don't show, check that your Google Mobile Ads app ID is set (see [Quick start](/guide/quick-start)).

Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
