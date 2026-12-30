# @sellwild/react-native-sdk

Sellwild SDK for React Native: a native marketplace feed (listings with ads mixed in) and native banner ads, sold through server-side header bidding. It bridges the native iOS and Android SDKs; there is no WebView in the ad path.

Requires React Native 0.70 or later (tested on 0.74), iOS 15+, Android minSdk 23.

## Install

```bash
npm install @sellwild/react-native-sdk
```

**iOS:** add these lines to `ios/Podfile` (the pods are not on CocoaPods trunk), then run `pod install`:

```ruby
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.15.0'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

**Android:** add the Sellwild Maven repository to the root `android/build.gradle`:

```groovy
allprojects {
    repositories {
        maven { url "https://maven.sellwild.com/releases" }
    }
}
```

Both platforms also need a Google Mobile Ads app ID; see the [React Native guide](https://docs.sellwild.com/guide/react-native).

### Android: apps on Kotlin 1.9

If your Android build fails with "incompatible version of Kotlin" errors, add this to your `android/build.gradle`:

```groovy
subprojects {
    afterEvaluate {
        configurations.all {
            resolutionStrategy {
                force "org.jetbrains.kotlin:kotlin-stdlib:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-common:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-jdk7:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-jdk8:$kotlinVersion"
            }
        }
    }
}
```

This forces transitive dependencies (Prebid Mobile, GMA) to use your app's Kotlin version instead of pulling in incompatible newer versions.

## Quick Start

Sellwild gives you a partner code, an app slug and a zone ID for each standalone banner.

```tsx
import React, { useEffect, useState } from 'react';
import { SafeAreaView } from 'react-native';
import { configure, SellwildFeed, SellwildBanner, type SellwildConfig } from '@sellwild/react-native-sdk';

export default function App() {
  const [config, setConfig] = useState<SellwildConfig | null>(null);

  useEffect(() => {
    configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG').then(setConfig);
  }, []);

  if (!config) return null;
  return (
    <SafeAreaView style={{ flex: 1 }}>
      <SellwildFeed config={config} style={{ flex: 1 }} />
      <SellwildBanner
        config={config}
        size="320x50"
        zoneId="YOUR_ZONE_ID"
        onError={(err) => console.warn('Ad error:', err.message)}
      />
    </SafeAreaView>
  );
}
```

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

## Components

- **`SellwildBanner`** — Banner ad (320x50, 300x250, 728x90, 300x600, 160x600)
- **`SellwildFeed`** — All-in-one native feed: listings interleaved with native ads
- **`SellwildListingCard`** — Individual listing card component
- **`useSellwildListings`** — Listings hook with web widget parity: the same listings, tap links (dealer and shop links follow the remote config's `linkRules`) and click / view / feedView events; report taps with `onListingTap` and what is on screen with `reportVisibility` or FlatList `onViewableItemsChanged`. Pass `{ storage: AsyncStorage }` to keep the reader id across launches.

## Documentation

Full integration guide: [docs.sellwild.com](https://docs.sellwild.com/guide/react-native). Support: sdk@sellwild.com.
