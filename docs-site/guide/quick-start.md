# Quick start

Show a marketplace feed or a banner ad in your app. Each platform takes three steps: install, configure, add a view.

You need a **partner code** and a **slug** from Sellwild, and a **zone ID** for each banner placement. See [Before you start](/guide/before-you-start).

The examples use `YOUR_PARTNER_CODE`, `YOUR_APP_SLUG` and `YOUR_ZONE_ID`. Replace them with your own values.

## iOS

Requires iOS 15 or later. Full guide: [iOS](/guide/ios).

### 1. Install

**Swift Package Manager:** in Xcode, choose **File > Add Package Dependencies**, enter `https://github.com/Antengo/sellwild-sdk.git`, choose **Up to Next Major Version** from `1.11.2`, and add the **SellwildSDK** library to your app target.

**CocoaPods:** add these lines to your `Podfile`, then run `pod install`:

```ruby
use_frameworks! :linkage => :static
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.2'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

**Required in your app:** add `GADApplicationIdentifier` to `Info.plist`. See [iOS: Info.plist](/guide/ios#info-plist).

### 2. Add a feed

UIKit:

```swift
import UIKit
import SellwildSDK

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
```

SwiftUI:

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
```

`SellwildFeed` takes its callbacks in this order: `onListingTap`, `onAdImpression`, `onAdClicked`, `onLoad`, `onError`. Each is optional.

### 3. Add a banner

UIKit:

```swift
import UIKit
import SellwildSDK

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
```

SwiftUI (pass in the config you got from `configure()`):

```swift
import SwiftUI
import SellwildSDK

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
```

## Android

Requires minSdk 23 and Java 17. Full guide: [Android](/guide/android).

### 1. Install

Add the Sellwild Maven repository in `settings.gradle.kts`. It is required: the SDK and some of its dependencies are only published there.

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

**Required in your app:** add the `com.google.android.gms.ads.APPLICATION_ID` meta-data to `AndroidManifest.xml`. See [Android](/guide/android).

### 2. Add a feed

Views:

```kotlin
import android.os.Bundle
import android.util.Log
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.sellwild.sdk.SellwildFeedView
import com.sellwild.sdk.SellwildSDK
import kotlinx.coroutines.launch

class FeedActivity : AppCompatActivity() {
    private lateinit var feedView: SellwildFeedView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        feedView = SellwildFeedView(this)
        setContentView(feedView)
        feedView.listener = object : SellwildFeedView.Listener {
            override fun onError(message: String) {
                Log.e("Sellwild", "Feed error: $message")
            }
        }
        lifecycleScope.launch {
            val config = SellwildSDK.configure(
                partnerCode = "YOUR_PARTNER_CODE",
                slug = "YOUR_APP_SLUG",
            )
            feedView.setup(config)
            feedView.load()
        }
    }

    override fun onDestroy() {
        feedView.destroy()
        super.onDestroy()
    }
}
```

Compose:

```kotlin
import android.util.Log
import androidx.compose.material3.CircularProgressIndicator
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
    val current = config
    if (current == null) {
        CircularProgressIndicator()
    } else {
        SellwildFeed(
            config = current,
            onError = { message -> Log.e("Sellwild", "Feed error: $message") },
        )
    }
}
```

### 3. Add a banner

Views:

```kotlin
import android.os.Bundle
import android.util.Log
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.sellwild.sdk.AdSize
import com.sellwild.sdk.SellwildAdView
import com.sellwild.sdk.SellwildSDK
import kotlinx.coroutines.launch

class BannerActivity : AppCompatActivity() {
    private lateinit var adView: SellwildAdView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        adView = SellwildAdView(this)
        setContentView(adView)
        adView.listener = object : SellwildAdView.Listener {
            override fun onAdFailed(adView: SellwildAdView, message: String) {
                Log.e("Sellwild", "Ad failed: $message")
            }
        }
        lifecycleScope.launch {
            val config = SellwildSDK.configure(
                partnerCode = "YOUR_PARTNER_CODE",
                slug = "YOUR_APP_SLUG",
            )
            adView.setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
            adView.load()
        }
    }

    override fun onPause() { adView.pause(); super.onPause() }
    override fun onResume() { super.onResume(); adView.resume() }
    override fun onDestroy() { adView.destroy(); super.onDestroy() }
}
```

Compose has no banner composable. Host the view with `AndroidView`:

```kotlin
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.sellwild.sdk.AdSize
import com.sellwild.sdk.SellwildAdView
import com.sellwild.sdk.SellwildConfig

@Composable
fun BannerSlot(config: SellwildConfig) {
    val context = LocalContext.current
    val adView = remember(config) {
        SellwildAdView(context).apply {
            setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
            load()
        }
    }
    DisposableEffect(adView) { onDispose { adView.destroy() } }
    AndroidView(factory = { adView }, modifier = Modifier.size(300.dp, 250.dp))
}
```

## React Native

Requires React Native 0.70 or later (tested on 0.74). Full guide: [React Native](/guide/react-native).

### 1. Install

```bash
npm install @sellwild/react-native-sdk
```

- **iOS:** add the three `pod` lines from the [iOS section](#ios) to `ios/Podfile`, then run `cd ios && pod install`. Add `GADApplicationIdentifier` to `Info.plist`.
- **Android:** add `maven { url "https://maven.sellwild.com/releases" }` to the repositories in `android/build.gradle`, and the Google Mobile Ads app ID meta-data to `AndroidManifest.xml`.

Details are in the [React Native guide](/guide/react-native).

### 2. Add a feed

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

<SellwildBanner
  config={config}
  size="300x250"
  zoneId="YOUR_ZONE_ID"
  onError={(err) => console.warn('Ad error:', err.message)}
/>
```

## Next steps

- [Ad events](/guide/ad-events): what each callback means
- [Ad sizes and layout](/guide/ad-sizes): banner sizes, and putting the feed inside a scrolling screen
- [Privacy and consent](/guide/privacy): consent, ATT, App Privacy and Data Safety answers
- [app-ads.txt](/guide/app-ads-txt): authorize Sellwild to sell your app's inventory
