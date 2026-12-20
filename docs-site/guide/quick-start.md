# Quick start

Show a marketplace feed and a banner ad on iOS, Android or React Native: install, configure, add a view.

You need a **partner code** and a **slug** from Sellwild, and a **zone ID** for each banner placement. The feed needs no zone ID. See [Before you start](/guide/before-you-start).

Replace `YOUR_PARTNER_CODE`, `YOUR_APP_SLUG` and `YOUR_ZONE_ID` in the examples with your own values.

## iOS

Requires iOS 15 or later. These examples use SwiftUI; for UIKit, lifecycle and everything else, see the [iOS guide](/guide/ios).

### 1. Install

**Swift Package Manager:** in Xcode, choose **File > Add Package Dependencies**, enter `https://github.com/Antengo/sellwild-sdk.git`, choose **Up to Next Major Version** from `1.11.2`, and add the **SellwildSDK** library to your app target.

**CocoaPods:** add these lines to your `Podfile`, then run `pod install`:

```ruby
use_frameworks! :linkage => :static
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.2'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

Then add your Google Mobile Ads app ID to `Info.plist` as `GADApplicationIdentifier`. It is required; see [iOS: Info.plist](/guide/ios#info-plist).

### 2. Configure and add a feed

`configure()` downloads your app's settings from Sellwild. Call it once and pass the result to every Sellwild view.

```swift
import SwiftUI
import SellwildSDK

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
```

### 3. Add a banner

```swift
import SwiftUI
import SellwildSDK

struct BannerSlot: View {
    let config: SellwildConfig

    var body: some View {
        SellwildAdBanner(config: config, adSize: .mrec300x250, zoneId: "YOUR_ZONE_ID")
            .frame(width: 300, height: 250)
    }
}
```

## Android

Requires minSdk 23 and Java 17. These examples use Jetpack Compose; for Views, lifecycle and everything else, see the [Android guide](/guide/android).

### 1. Install

Add the Sellwild Maven repository in `settings.gradle.kts`. It is required: the SDK and some of its dependencies are published only there.

```kotlin
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://maven.sellwild.com/releases") }
    }
}
```

Add the SDK in `app/build.gradle.kts`:

```kotlin
dependencies {
    implementation("com.sellwild:sdk:1.11.2")
}
```

Then add your Google Mobile Ads app ID to `AndroidManifest.xml`. It is required; see [Android: Manifest](/guide/android#manifest).

### 2. Configure and add a feed

`configure()` downloads your app's settings from Sellwild. Call it once and pass the result to every Sellwild view.

```kotlin
import android.util.Log
import androidx.compose.runtime.*
import com.sellwild.sdk.SellwildConfig
import com.sellwild.sdk.SellwildFeed
import com.sellwild.sdk.SellwildSDK

@Composable
fun MarketplaceScreen() {
    var config by remember { mutableStateOf<SellwildConfig?>(null) }
    LaunchedEffect(Unit) {
        config = SellwildSDK.configure(
            partnerCode = "YOUR_PARTNER_CODE",
            slug = "YOUR_APP_SLUG",
        )
    }
    config?.let { current ->
        SellwildFeed(
            config = current,
            onError = { message -> Log.e("Sellwild", "Feed error: $message") },
        )
    }
}
```

### 3. Add a banner

The banner is an Android View. In Compose, host it with `AndroidView`:

```kotlin
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.sellwild.sdk.AdSize
import com.sellwild.sdk.SellwildAdView
import com.sellwild.sdk.SellwildConfig

@Composable
fun BannerSlot(config: SellwildConfig) {
    AndroidView(
        modifier = Modifier.size(300.dp, 250.dp),
        factory = { context ->
            SellwildAdView(context).apply {
                setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
                load()
            }
        },
        onRelease = { adView -> adView.destroy() },
    )
}
```

## React Native

Requires React Native 0.70 or later (tested on 0.74). For everything else, see the [React Native guide](/guide/react-native).

### 1. Install

```bash
npm install @sellwild/react-native-sdk
```

- **iOS:** add the three `pod` lines from the [iOS section](#ios) to `ios/Podfile`, run `cd ios && pod install`, and add `GADApplicationIdentifier` to `Info.plist`.
- **Android:** add `maven { url "https://maven.sellwild.com/releases" }` to the repositories in `android/build.gradle`, and your Google Mobile Ads app ID to `AndroidManifest.xml`.

Details: [React Native: Install](/guide/react-native#install).

### 2. Configure and add a feed

```tsx
import React, { useEffect, useState } from 'react';
import { SafeAreaView } from 'react-native';
import { SellwildFeed, configure, type SellwildConfig } from '@sellwild/react-native-sdk';

export default function MarketplaceScreen() {
  const [config, setConfig] = useState<SellwildConfig | null>(null);

  useEffect(() => {
    configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG').then(setConfig);
  }, []);

  if (!config) return null;

  return (
    <SafeAreaView style={{ flex: 1 }}>
      <SellwildFeed
        config={config}
        onError={(err) => console.warn('Feed error:', err.message)}
      />
    </SafeAreaView>
  );
}
```

### 3. Add a banner

```tsx
import { SellwildBanner } from '@sellwild/react-native-sdk';

<SellwildBanner config={config} size="300x250" zoneId="YOUR_ZONE_ID" />
```

## Next steps

- [Ad events](/guide/ad-events): what each callback means
- [Ad sizes and layout](/guide/ad-sizes): banner sizes, and putting the feed inside a scrolling screen
- [Privacy and consent](/guide/privacy): consent, ATT, App Privacy and Data Safety answers
- [app-ads.txt](/guide/app-ads-txt): authorize Sellwild to sell your app's inventory
