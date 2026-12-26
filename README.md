# Sellwild SDK

Native SDK for showing Sellwild marketplace listings and ads in mobile apps. It gives you a ready-made feed (listings with ads mixed in) and standalone banner ads. Ads are sold through server-side header bidding and rendered natively, with no WebView.

Full documentation: **[docs.sellwild.com](https://docs.sellwild.com)**

## Platforms

| Platform | Package | Minimum |
|---|---|---|
| iOS | `SellwildSDK` (Swift Package or CocoaPods) | iOS 15 |
| Android | `com.sellwild:sdk` | minSdk 23 (compileSdk 36 recommended), JVM 17 |
| React Native | `@sellwild/react-native-sdk` | React Native 0.70 (tested on 0.74) |

Current version: **1.12.1** on all platforms.

Sellwild gives you a partner code and an app slug, plus a zone ID for each standalone banner. Replace `YOUR_PARTNER_CODE`, `YOUR_APP_SLUG` and `YOUR_ZONE_ID` below with yours. Your app also needs a Google Mobile Ads app ID; see the platform guides.

## Install

### iOS

Swift Package Manager:

```swift
.package(url: "https://github.com/Antengo/sellwild-sdk.git", from: "1.12.1")
```

Add the `SellwildSDK` product to your target.

CocoaPods (these releases are not on CocoaPods trunk, so use the release tags):

```ruby
use_frameworks! :linkage => :static
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.12.1'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

### Android

Add the Sellwild Maven repository (required) next to `google()` and `mavenCentral()`, then the dependency:

```kotlin
repositories {
    google()
    mavenCentral()
    maven { url = uri("https://maven.sellwild.com/releases") }
}

dependencies {
    implementation("com.sellwild:sdk:1.12.1")
}
```

In Groovy: `maven { url "https://maven.sellwild.com/releases" }`.

### React Native

```bash
npm install @sellwild/react-native-sdk
```

Then add the three `pod` lines from the iOS section to `ios/Podfile`, and the Sellwild Maven repository to the root `android/build.gradle`. See the [React Native guide](https://docs.sellwild.com/guide/react-native) for details, including a Kotlin setting for apps on Kotlin 1.9.

## Example

Call `configure` once with your partner code and slug. It fetches your app's settings from Sellwild and starts the ad stack. Pass the result to the feed or banner views.

### iOS (SwiftUI)

```swift
import SwiftUI
import SellwildSDK

struct FeedScreen: View {
    @State private var config: SellwildConfig?

    var body: some View {
        Group {
            if let config {
                SellwildFeed(config: config, onListingTap: { listing in
                    false // false = the SDK opens the listing
                })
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
```

A banner: `SellwildAdBanner(config: config, adSize: .mrec300x250, zoneId: "YOUR_ZONE_ID")`. For UIKit, use `SellwildFeedView` and `SellwildAdView`.

### Android (Kotlin)

```kotlin
import com.sellwild.sdk.*

lifecycleScope.launch {
    val config = SellwildSDK.configure(
        partnerCode = "YOUR_PARTNER_CODE",
        slug = "YOUR_APP_SLUG",
    )

    val feed = SellwildFeedView(this@MainActivity)
    feed.setup(config)
    feed.listener = object : SellwildFeedView.Listener {
        override fun onListingTap(listing: SellwildListing): Boolean = false // SDK opens it
    }
    container.addView(feed)
    feed.load()
}
```

A banner: `SellwildAdView(context)`, then `setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")` and `load()`. For Compose, use `SellwildFeed(config = config)`.

### React Native

```tsx
import { useEffect, useState } from 'react'
import { configure, SellwildFeed, SellwildBanner, type SellwildConfig } from '@sellwild/react-native-sdk'

export function FeedScreen() {
  const [config, setConfig] = useState<SellwildConfig | null>(null)

  useEffect(() => {
    configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG').then(setConfig)
  }, [])

  if (!config) return null
  return <SellwildFeed config={config} style={{ flex: 1 }} />
}

// A banner:
// <SellwildBanner config={config} size="300x250" zoneId="YOUR_ZONE_ID" />
```

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

## Documentation

Everything else is on **[docs.sellwild.com](https://docs.sellwild.com)**:

- [Quick start](https://docs.sellwild.com/guide/quick-start)
- [iOS](https://docs.sellwild.com/guide/ios), [Android](https://docs.sellwild.com/guide/android), [React Native](https://docs.sellwild.com/guide/react-native)
- [Ad events](https://docs.sellwild.com/guide/ad-events), [ad sizes](https://docs.sellwild.com/guide/ad-sizes), [privacy](https://docs.sellwild.com/guide/privacy)
- [API reference](https://docs.sellwild.com/guide/api-reference), [troubleshooting](https://docs.sellwild.com/guide/troubleshooting), [changelog](https://docs.sellwild.com/guide/changelog)

## Repository layout

For contributors:

| Folder | What it is |
|---|---|
| `ios/` | Swift package and CocoaPod (`Package.swift` and `SellwildSDK.podspec` are at the root) |
| `android/` | Android library (Kotlin) |
| `core/` | `@sellwild/sdk-core`: shared TypeScript types, config and API client |
| `react-native/` | `@sellwild/react-native-sdk`: bridges the native iOS and Android views |
| `samples/` | Example apps for each platform |
| `docs-site/` | Source of docs.sellwild.com (VitePress) |

How the SDK works inside: [ARCHITECTURE.md](./ARCHITECTURE.md). Maintainers: [RELEASING.md](./RELEASING.md) and [DEPLOYMENT.md](./DEPLOYMENT.md).

## License

MIT. See [LICENSE](./LICENSE).

## Support

sdk@sellwild.com
