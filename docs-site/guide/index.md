# Overview

The Sellwild SDK puts programmatic ads and Sellwild marketplace listings into iOS, Android and React Native apps. Add the package, call `configure()` with the partner code and slug Sellwild gives you, and place a feed or a banner.

## How it works

<ArchitectureDiagram />

1. At launch, `configure(partnerCode, slug)` downloads your app's settings from Sellwild: ad placements, sizes, refresh and the listings to show. The last good copy stays on the device (React Native: from 1.15.0), so ads still load if a later download fails.
2. When a banner or a feed ad slot loads, the SDK sends one ad request to Sellwild's server, where demand partners bid.
3. The winning ad renders in a native ad view. If no ad wins, the slot shows a Sellwild house ad or stays empty.
4. Callbacks tell your app what happened: rendered, clicked, failed, house ad shown. See [Ad events](/guide/ad-events).

## What you can add

| Surface | What it is | Guide |
|---|---|---|
| Feed | A scrolling grid of marketplace listings with ads mixed in | [Quick start](/guide/quick-start) |
| Banner | A single ad slot: 320x50, 300x250, 728x90, 300x600 or 160x600 | [Ad sizes and layout](/guide/ad-sizes) |
| Listings data | Marketplace listings to show in your own UI | [iOS](/guide/ios#your-own-listing-ui), [Android](/guide/android#your-own-listing-ui), [React Native](/guide/react-native#your-own-listings-layout) |

There is no interstitial or rewarded ad format.

## Supported platforms

| Platform | Language | Minimum | Install with |
|---|---|---|---|
| iOS | Swift | iOS 15 | Swift Package Manager or CocoaPods (git tag) |
| Android | Kotlin | API 23 | Gradle, from `maven.sellwild.com` |
| React Native | TypeScript | React Native 0.70 | npm |

Current version: **1.14.0**. See the [Changelog](/guide/changelog).

## Next steps

1. [Before you start](/guide/before-you-start): what you need from Sellwild, and what Sellwild manages.
2. [Quick start](/guide/quick-start): a feed or a banner in a few minutes.
3. Your platform guide: [iOS](/guide/ios), [Android](/guide/android) or [React Native](/guide/react-native).
