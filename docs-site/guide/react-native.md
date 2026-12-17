# Sellwild SDK -- React Native Integration Guide

Server-side header bidding for React Native applications, powered by Prebid Server.

---

## Table of Contents

1. [Prerequisites](#prerequisites)
2. [Installation](#installation)
3. [Native Feed (1.3.5+)](#native-feed-1-3-5) **Recommended**
4. [Localized (geo) listings](#localized-geo-listings)
5. [Native Banner (1.3.0+)](#native-banner-path-1-3-0)
6. [iOS Configuration](#ios-configuration)
7. [Android Configuration](#android-configuration)
8. [Basic Integration](#basic-integration)
9. [Native Listing Cards](#native-listing-cards)
10. [Direct Prebid Server Auction](#direct-prebid-server-auction)
11. [Prebid Server Configuration](#prebid-server-configuration)
12. [GrowthCode Signal Resolve](#growthcode-signal-resolve)
13. [House ads](#house-ads)
14. [Metro Configuration](#metro-configuration)
15. [GDPR and Privacy](#gdpr-and-privacy)
16. [TypeScript Reference](#typescript-reference)
17. [Troubleshooting](#troubleshooting)
18. [Migration Guide: Widget → Feed](./migration-widget-to-feed.md)

---

## Prerequisites

| Requirement | Minimum Version | Notes |
|-------------|-----------------|-------|
| Node.js | 18.0+ | LTS recommended |
| React Native | 0.72+ | New Architecture (Fabric) supported on 0.74+ |
| Xcode | 15.0+ | Required for iOS builds; macOS Sonoma or later |
| Android Studio | Hedgehog (2023.1.1)+ | JDK 17 bundled |
| CocoaPods | 1.14+ | `sudo gem install cocoapods` if not installed |

Verify your environment before proceeding:

```bash
npx react-native doctor
```

---

## Installation

### 1. Install packages

```bash
npm install @sellwild/react-native-sdk
```

Or with Yarn:

```bash
yarn add @sellwild/react-native-sdk
```

No other peer packages are required. Every SDK surface is native, so `react-native-webview` is not a dependency.

### 2. iOS -- Install native dependencies

From 1.10.0, the native iOS SDK is not on CocoaPods trunk (trunk stopped accepting new versions on December 2, 2026). Add this line inside your app target in `ios/Podfile`, using the same version as the npm package:

```ruby
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.0'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.0'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.0'
```

Then install:

```bash
cd ios && pod install && cd ..
```

If you are using the New Architecture, ensure your Podfile includes:

```ruby
ENV['RCT_NEW_ARCH_ENABLED'] = '1'
```

### 3. Android -- Gradle setup

React Native auto-linking adds the Sellwild bridge to your Gradle build. The native Android SDK it depends on, `com.sellwild:sdk`, is published to Sellwild's own Maven repository, so your app's root `android/build.gradle` must list that repository:

```groovy
allprojects {
    repositories {
        maven { url "https://maven.sellwild.com/releases" }
    }
}
```

Without it the build fails with `Could not find com.sellwild:sdk:<version>`.

**If your app uses Kotlin 1.9** (React Native 0.76 and earlier set `kotlinVersion = "1.9.x"` in `android/build.gradle`), also pin the Kotlin standard library to your own Kotlin version, inside the same `allprojects` block:

```groovy
allprojects {
    repositories {
        maven { url "https://maven.sellwild.com/releases" }
    }
    configurations.all {
        resolutionStrategy.eachDependency { details ->
            if (details.requested.group == 'org.jetbrains.kotlin' &&
                details.requested.name.startsWith('kotlin-stdlib')) {
                details.useVersion(rootProject.ext.kotlinVersion)
            }
        }
    }
}
```

The Android SDK is built with Kotlin 2.1 but emits class files that Kotlin 1.9 can read. Its dependency on `kotlin-stdlib` 2.1 would otherwise raise your app's standard library to 2.1, and the Kotlin 1.9 compiler then fails on your own code with `was compiled with an incompatible version of Kotlin`. The older standard library is safe at runtime.

**React Native 0.76 and later need SDK 1.10.1 or later.** Earlier versions of the Android bridge fail to compile there with `Java type mismatch ... Use explicit cast`.

Confirm auto-linking registered the package:

```bash
npx react-native config
```

The output should list `@sellwild/react-native-sdk` under `dependencies`.

---

## Native Feed (1.3.5+)

> **Recommended for marketplace listings.** Native rendering, native Prebid + GAM demand, native scrolling, and reliable tap handling.

`<SellwildFeed>` is an all-in-one native surface: a single-column scroll of native listing cards interleaved with native Prebid + GAM ads. There is **no WebView** — every row is native on both iOS (UITableView) and Android (RecyclerView).

```tsx
import React, { useEffect, useState } from 'react';
import { SafeAreaView, ActivityIndicator } from 'react-native';
import { SellwildFeed, configure } from '@sellwild/react-native-sdk';

export default function MarketplaceScreen() {
  const [config, setConfig] = useState(null);

  useEffect(() => {
    configure('acme', 'acme-acme').then(setConfig);
  }, []);

  if (!config) return <ActivityIndicator />;

  return (
    <SafeAreaView style={{ flex: 1 }}>
      <SellwildFeed
        config={config}
        style={{ flex: 1 }}
        onLoad={() => console.log('Feed loaded')}
        onListingTap={(listing) => {
          console.log('Tapped:', listing.title); // SDK opens it in the in-app browser
        }}
        onAdImpression={(zoneId) => console.log('Ad impression:', zoneId)}
        onError={(err) => console.warn('Feed error:', err.message)}
      />
    </SafeAreaView>
  );
}
```

### Props

| Prop | Type | Description |
|------|------|-------------|
| `config` | `SellwildConfig` | Resolved config from `configure(partnerCode, slug)`. |
| `style` | `ViewStyle?` | Optional style override. Feed expands to fill container by default. |
| `scrollEnabled` | `boolean?` | Defaults to `true`. Set `false` to embed inside a parent `ScrollView` — see [Embedding in a ScrollView](#embedding-in-a-scrollview-140). |
| `consumeListingTaps` | `boolean?` | Defaults to `false` (the SDK opens the tapped listing in the in-app browser — Custom Tabs / SFSafariViewController). Set `true` to handle navigation yourself: the SDK only fires `onListingTap` and does not open the browser. |

### Events

| Event | Signature | Fires when |
|-------|-----------|------------|
| `onLoad` | `() => void` | Initial listings fetch completes successfully. |
| `onListingTap` | `(listing: SellwildListing) => void` | User taps a listing card. Notification only — the return value is ignored (RN events are async). To stop the SDK opening the in-app browser, set `consumeListingTaps`. |
| `onAdImpression` | `(zoneId: string) => void` | A native ad row records an impression. |
| `onAdClicked` | `(zoneId: string) => void` | A native ad row is clicked. |
| `onContentSizeChange` | `(e: { width?: number; height: number }) => void` | The feed's content height changes. `height` is in points/dp. |
| `onError` | `(error: Error) => void` | Listings fetch fails or a row fails to render. |

### Handling listing taps yourself

`onListingTap` can't veto the SDK's navigation — React Native delivers native events to JS asynchronously, after the tap has already been handled. To route listings through your own navigation, opt out with the `consumeListingTaps` prop:

```tsx
<SellwildFeed
  config={config}
  consumeListingTaps
  onListingTap={(listing) => navigation.navigate('Listing', { listing })}
/>
```

### Embedding in a ScrollView (1.4.0+)

To place the feed inside a parent `ScrollView` (a single-scroll page — e.g. alongside a Taboola feed), pass `scrollEnabled={false}`:

```tsx
<ScrollView>
  <SomeHeaderContent />
  <SellwildFeed config={config} scrollEnabled={false} />
  <TaboolaFeed />
</ScrollView>
```

When `scrollEnabled={false}`, the component sizes its **own** container from the native content-height callback (you don't need to set a `height`), so the parent `ScrollView` owns scrolling. You can still observe `onContentSizeChange` yourself if you need the height for your own layout.

> **Caveats.** Disabling scroll turns **off** pull-to-refresh (it needs the scroll gesture) — the host must drive refresh. The feed also renders **all** rows (no virtualization), so keep embedded feeds reasonably sized. `scrollEnabled` defaults to `true`; existing full-screen integrations are unaffected.

### Migrating from SellwildWidget

`<SellwildWidget>` (the WebView-based component) has been removed. If your app still renders it, see the [Migration Guide](./migration-widget-to-feed.md) to move to `<SellwildFeed>`.

### Per-platform ad zones

The feed's interleaved ad zones (`MOBILE_ZID`) and the mobile banner zone (`MOBILE_BANNER_ZID`) can resolve to different Prebid stored-impression IDs per OS. Because the resolution happens in the native mapper — not in JavaScript — a React Native app **inherits the OS it is running on**: the same JS bundle resolves `MOBILE_ZID_IOS` / `MOBILE_BANNER_ZID_IOS` on an iPhone and `MOBILE_ZID_ANDROID` / `MOBILE_BANNER_ZID_ANDROID` on an Android device. When a suffixed key is absent or blank, resolution falls back to the unsuffixed key, so existing configs are unaffected. See [Configuration → Per-platform ad zones](/guide/configuration#per-platform-ad-zones).

---

## Localized (geo) listings

`<SellwildFeed>` **inherits localized listings from the native feed** — when enabled, it loads a **second** listings cache keyed by the user's US state and disperses those listings into the primary feed at a configured frequency (every Nth slot; first use case: sports merch). It is controlled entirely from the CMS via the remote-config field `LOCALIZED_LISTINGS`, which rides the CMS/remote passthrough automatically — **no JS needed** to enable it. An optional local `localizedListings` override on the config object (same shape) wins over the remote value.

```json
LOCALIZED_LISTINGS = {
  "baseUrl": "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/",
  "urlTemplate": "sports-img-data-sm-{state}.json",   // {state} lowercased at fill time
  "frequency": 25                                       // percent; 25 = every 4th slot
}
```

- **State resolution order:** (1) `forceState` from the CMS (a fixed 2-letter override), (2) the user's geo state — partner-supplied geo (`config.geo.state` / `setGeo`) **or** the CloudFront `CloudFront-Viewer-Country-Region` header captured off the primary fetch automatically, (3) none → the localized cache is skipped and the feed renders unchanged.
- **Dispersion (iOS):** inserted at every Nth place, each once, never in place of a feed listing (see the [iOS guide](./ios.md#feed-listings-slices-sports-and-local-cars)). Secondary listings are de-duped by `id`. The localized response is the same `{result:{rs:[...]}}` shape as the primary cache and reuses the existing parser; a `404` (a state with no data) is a normal skip.
- **Image format:** match the `urlTemplate` variant to your primary cache's image format (standard caches are base64 `listings-img-data-sm-*`, so the sports default is the base64 variant above; a webp-URL variant `sports-img-data-sm-webp-{state}.json` also exists). All card renderers handle both base64 data-URIs and image URLs.

Requires SDK 1.6+. See the [iOS guide](./ios.md#feed-listings-slices-sports-and-local-cars) for the full `LOCALIZED_LISTINGS` field list (`enabled`, `source`, `forceState`).

---

## Native banner path (1.3.0+)

As of 1.3.0, `<SellwildBanner>` is backed by a native iOS/Android view bridged through `RCTViewManager`. It runs a Prebid Mobile auction natively and renders the winning bid in `AdManagerBannerView` (iOS) or `AdManagerAdView` (Android).

```tsx
import { SellwildBanner } from '@sellwild/react-native-sdk';

<SellwildBanner
  config={config}
  size="320x50"
  zoneId="home_top_banner"
  onImpression={() => console.log('impression')}
  onClick={() => console.log('click')}
  onError={(err) => console.warn('failed', err.message)}
/>
```

**Props**

| Prop | Type | Description |
|------|------|-------------|
| `config` | `SellwildConfig` | Resolved config (typically from `configure(partnerCode, slug)`). |
| `size` | `AdSize` | Banner size — one of `'320x50'`, `'300x250'`, `'728x90'`, `'160x600'`, `'300x600'`, `'1x1'`. |
| `zoneId` | `number \| string` | Ad zone / placement identifier, mapped to a GAM ad unit on the server. |
| `style` | `ViewStyle?` | Optional override for the host `View` style. The slot starts at the chosen `size` and then **auto-sizes** to the rendered creative (see below); a `height` you set here is overridden once an ad renders. |

**Events**

| Event | Signature | Fires when |
|-------|-----------|-----------|
| `onImpression` | `() => void` | GMA reports an impression on the rendered creative. |
| `onClick` | `() => void` | The user taps the ad. |
| `onError` | `(err: Error) => void` | The Prebid auction or GMA load fails. `err.message` contains a human-readable reason. |

**Dynamic slot sizing.** `<SellwildBanner>` **resizes itself to the rendered creative** — a multi-size fallback (e.g. no 300×250 fill → a 320×50 renders), an outstream video, or the capped native template. The native view reports its size on render and the component updates its own width/height, so the slot never clips tall content or leaves whitespace under a smaller fill. You don't wire anything; just don't hard-lock `height` in `style` if you want it to track.

The slot's **baseline is the bounding box of the requested size set** (the widest and tallest across the primary `size` and any `BANNER_SIZES` fallbacks, which `<SellwildBanner>` reads from `config.remote`), not the primary alone — so a *wider* fallback (a 320-wide creative in a 300-wide MREC request) never clips horizontally before the resize event lands. `onAdResize` then tightens the slot to the actual creative, on `prebidOnly` too. A bid with no size reports the primary size (1.8.1+), and `<SellwildBanner>` ignores any 0×0 resize, so the slot never collapses. (Gap: feed ad rows are not yet self-sizing.)

**Required platform setup.** GMA still needs `GADApplicationIdentifier` (iOS `Info.plist`) and `com.google.android.gms.ads.APPLICATION_ID` (Android `AndroidManifest.xml`) to initialize. See the [iOS Configuration](#ios-configuration) and [Android Configuration](#android-configuration) sections below.

**Marketplace listings.** Use [`<SellwildFeed>`](#native-feed-1-3-5) for the all-in-one listings surface.

---

## iOS Configuration

### Info.plist

Add the following entries to `ios/<YourApp>/Info.plist`.

#### App Transport Security

Allow the SDK to communicate with the Sellwild auction endpoint and config CDN over HTTPS. If your app already permits arbitrary loads, this block is not required.

```xml
<key>NSAppTransportSecurity</key>
<dict>
  <key>NSAllowsArbitraryLoadsInWebContent</key>
  <true/>
  <key>NSExceptionDomains</key>
  <dict>
    <key>prebid.sellwild.com</key>
    <dict>
      <key>NSExceptionAllowsInsecureHTTPLoads</key>
      <false/>
      <key>NSExceptionRequiresForwardSecrecy</key>
      <true/>
      <key>NSIncludesSubdomains</key>
      <true/>
    </dict>
    <key>widget.sellwild.com</key>
    <dict>
      <key>NSExceptionAllowsInsecureHTTPLoads</key>
      <false/>
      <key>NSExceptionRequiresForwardSecrecy</key>
      <true/>
      <key>NSIncludesSubdomains</key>
      <true/>
    </dict>
  </dict>
</dict>
```

#### User Tracking (ATT)

Required if you intend to pass IDFA to demand partners for improved fill rates.

```xml
<key>NSUserTrackingUsageDescription</key>
<string>This app uses your advertising identifier to deliver personalized ads and measure campaign performance.</string>
```

#### SKAdNetwork identifiers

SKAdNetwork lets advertisers attribute app installs without the IDFA. Advertisers running install campaigns generally need it on the bid request to buy your inventory. The SDK sends the SKAdNetwork signal only when your app's `Info.plist` lists `SKAdNetworkItems` and your Sellwild config has your App Store URL (Sellwild sets this in your remote config).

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

`example123.skadnetwork` is a placeholder. Ask your Sellwild account manager for the current list of identifiers for the demand partners on your account. See the [iOS guide](./ios.md#skadnetwork-identifiers) for details.

---

## Android Configuration

### AndroidManifest.xml

Add the following to `android/app/src/main/AndroidManifest.xml`.

#### Internet permission

```xml
<uses-permission android:name="android.permission.INTERNET" />
```

#### Cleartext traffic (development only)

Required when testing against local Prebid Server instances or non-HTTPS staging environments. Remove or restrict for production builds.

```xml
<application
  android:usesCleartextTraffic="true"
  ...>
```

For production, use a network security configuration instead:

```xml
<!-- android/app/src/main/res/xml/network_security_config.xml -->
<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
  <domain-config cleartextTrafficPermitted="false">
    <domain includeSubdomains="true">prebid.sellwild.com</domain>
    <domain includeSubdomains="true">widget.sellwild.com</domain>
    <domain includeSubdomains="true">cache.sellwild.com</domain>
  </domain-config>
</network-security-config>
```

Reference it in your manifest:

```xml
<application
  android:networkSecurityConfig="@xml/network_security_config"
  ...>
```

---

## Basic Integration

The following `App.tsx` demonstrates a complete integration with two banner ads. For marketplace listings, add [`<SellwildFeed>`](#native-feed-1-3-5).

::: tip Recommended: use `configure()`
For most integrations, call `configure(partnerCode, slug)` instead of building
a config object by hand. It fetches your partner config from
`https://widget.sellwild.com/app/{partnerCode}/{slug}.json` and populates every
field below automatically:

```tsx
import { configure } from '@sellwild/react-native-sdk';

const config = await configure('acme', 'acme-acme');
```

The static example below is shown only to document each field.
:::

```tsx
// App.tsx
import React, { useCallback } from 'react';
import { SafeAreaView, ScrollView, StyleSheet, Alert } from 'react-native';
import {
  SellwildBanner,
  buildConfig,
  type SellwildConfig,
  type PartialSellwildConfig,
} from '@sellwild/react-native-sdk';

// ---------------------------------------------------------------------------
// 1. Configure the SDK
// ---------------------------------------------------------------------------
const partialConfig: PartialSellwildConfig = {
  partnerCode: 'acme',

  // Mobile app identity -- required for proper in-app bid classification.
  appBundleId: 'com.acme.app',
  appStoreUrl: 'https://play.google.com/store/apps/details?id=com.acme.app',

  // Prebid Server S2S -- routes header bidding through Sellwild's managed
  // Prebid Server instance instead of running client-side adapters.
  prebidServer: {
    accountId: 'acme',
    endpoint: 'https://prebid.sellwild.com/openrtb2/auction',
    bidders: ['appnexus', 'rubicon', 'ix', 'openx'],
    timeout: 1500,
  },

  // Display customization
  titleColor: '#1a1a1a',
  priceColor: '#2d8c3c',
  priceFontColor: '#ffffff',
  fontSize: 13,
};

// Build a full config object for components that require it.
const sdkConfig: SellwildConfig = buildConfig(partialConfig);

// Tip: in 1.2.0+ the first-class integration path is
// `await configure('acme', 'acme-acme')`, which fetches every
// runtime field — ad zones, refresh intervals, waterfall
// partners — from the Sellwild CDN. See `Configuration > Remote Config`.

// ---------------------------------------------------------------------------
// 2. Application root
// ---------------------------------------------------------------------------
export default function App() {
  const handleImpression = useCallback(() => {
    console.log('[Sellwild] Banner impression recorded');
  }, []);

  const handleBannerError = useCallback((error: Error) => {
    console.warn('[Sellwild] Banner error:', error.message);
  }, []);

  return (
    <SafeAreaView style={styles.container}>
      <ScrollView>
        {/* ----------------------------------------------------------------- */}
        {/* Mobile leaderboard banner -- 320x50                               */}
        {/* ----------------------------------------------------------------- */}
        <SellwildBanner
          config={sdkConfig}
          size="320x50"
          zoneId={12345}
          onImpression={handleImpression}
          onError={handleBannerError}
          style={styles.banner}
        />

        {/* ----------------------------------------------------------------- */}
        {/* Medium rectangle banner -- 300x250                                */}
        {/* ----------------------------------------------------------------- */}
        <SellwildBanner
          config={sdkConfig}
          size="300x250"
          zoneId={12346}
          onImpression={handleImpression}
          onError={handleBannerError}
          style={styles.mediumRectangle}
        />
      </ScrollView>
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#f8f9fa',
  },
  banner: {
    alignSelf: 'center',
    marginVertical: 12,
  },
  mediumRectangle: {
    alignSelf: 'center',
    marginVertical: 16,
  },
});
```

### Component Reference

| Component | Config Type | Description |
|-----------|------------|-------------|
| `SellwildFeed` | `SellwildConfig` (full) | All-in-one native feed: listings interleaved with native Prebid + GAM ads |
| `SellwildBanner` | `SellwildConfig` (full) | Standalone IAB banner ad unit |

Both components take a full `SellwildConfig`. Use `configure()` or call `buildConfig()` before passing it.

---

## Native Listing Cards

For full control over layout and rendering, use the `useSellwildListings` hook with the `SellwildListingCard` component. This approach renders listings as native React Native views.

### Basic FlatList integration

```tsx
import React, { useCallback } from 'react';
import {
  FlatList,
  View,
  StyleSheet,
  ActivityIndicator,
  Text,
  RefreshControl,
  Linking,
} from 'react-native';
import AsyncStorage from '@react-native-async-storage/async-storage';
import {
  useSellwildListings,
  SellwildListingCard,
  SellwildBanner,
  buildConfig,
  type SellwildConfig,
  type SellwildListing,
} from '@sellwild/react-native-sdk';

const sdkConfig: SellwildConfig = buildConfig({
  partnerCode: 'acme',
  appBundleId: 'com.acme.app',
  prebidServer: {
    accountId: 'acme',
    endpoint: 'https://prebid.sellwild.com/openrtb2/auction',
    bidders: ['appnexus', 'rubicon', 'ix', 'openx'],
    timeout: 1500,
  },
});

// ---------------------------------------------------------------------------
// Interleave ad placements between organic listings
// ---------------------------------------------------------------------------
type FeedItem =
  | { type: 'listing'; data: SellwildListing }
  | { type: 'ad'; zoneId: number };

function buildFeed(listings: SellwildListing[]): FeedItem[] {
  const feed: FeedItem[] = [];
  listings.forEach((listing, index) => {
    feed.push({ type: 'listing', data: listing });
    // Insert an ad after every 4th listing
    if ((index + 1) % 4 === 0) {
      feed.push({ type: 'ad', zoneId: 12345 + Math.floor(index / 4) });
    }
  });
  return feed;
}

export default function ListingFeed() {
  // Pass AsyncStorage (or any getItem / setItem) so the reader id and slice
  // place last across launches.
  const { listings, loading, error, refresh, onListingTap, reportVisibility, cardLook } =
    useSellwildListings(sdkConfig, { storage: AsyncStorage });
  const feed = buildFeed(listings);

  // Sends the click event and opens the same link the web widget opens.
  const handlePress = useCallback((listing: SellwildListing) => {
    Linking.openURL(onListingTap(listing));
  }, [onListingTap]);

  // Cards at least half on screen for a second count as viewable (once each).
  const onViewableItemsChanged = useCallback(
    ({ changed }: { changed: Array<{ item: FeedItem; isViewable: boolean }> }) => {
      for (const t of changed) {
        if (t.item.type === 'listing') reportVisibility(t.item.data, t.isViewable ? 1 : 0);
      }
    },
    [reportVisibility],
  );

  const renderItem = useCallback(
    ({ item }: { item: FeedItem }) => {
      if (item.type === 'ad') {
        return (
          <SellwildBanner
            config={sdkConfig}
            size="300x250"
            zoneId={item.zoneId}
            onImpression={() => console.log('[Ad] Impression:', item.zoneId)}
            onError={(err) => console.warn('[Ad] Error:', err.message)}
            style={styles.adCard}
          />
        );
      }
      return (
        <SellwildListingCard
          listing={item.data}
          config={sdkConfig}
          place={cardLook(item.data).place}
          onPress={handlePress}
          style={styles.listingCard}
        />
      );
    },
    [handlePress, cardLook],
  );

  const keyExtractor = useCallback(
    (item: FeedItem, index: number) =>
      item.type === 'listing' ? `listing-${item.data.id}` : `ad-${index}`,
    [],
  );

  if (loading && listings.length === 0) {
    return (
      <View style={styles.center}>
        <ActivityIndicator size="large" />
      </View>
    );
  }

  if (error) {
    return (
      <View style={styles.center}>
        <Text style={styles.errorText}>Failed to load listings.</Text>
        <Text style={styles.errorDetail}>{error.message}</Text>
      </View>
    );
  }

  return (
    <FlatList
      data={feed}
      renderItem={renderItem}
      keyExtractor={keyExtractor}
      numColumns={2}
      columnWrapperStyle={styles.row}
      contentContainerStyle={styles.list}
      onViewableItemsChanged={onViewableItemsChanged}
      viewabilityConfig={{ itemVisiblePercentThreshold: 50 }}
      refreshControl={
        <RefreshControl refreshing={loading} onRefresh={refresh} />
      }
    />
  );
}

const styles = StyleSheet.create({
  list: {
    padding: 8,
  },
  row: {
    justifyContent: 'space-between',
    marginBottom: 8,
  },
  listingCard: {
    flex: 1,
    maxWidth: '48%',
    marginHorizontal: 4,
  },
  adCard: {
    alignSelf: 'center',
    marginVertical: 12,
  },
  center: {
    flex: 1,
    justifyContent: 'center',
    alignItems: 'center',
    padding: 24,
  },
  errorText: {
    fontSize: 16,
    fontWeight: '600',
    color: '#c0392b',
  },
  errorDetail: {
    fontSize: 13,
    color: '#666',
    marginTop: 4,
  },
});
```

### `useSellwildListings` Hook API

```ts
function useSellwildListings(
  config: SellwildConfig,
  options?: UseSellwildListingsOptions,
): UseSellwildListingsResult;

interface UseSellwildListingsOptions {
  storage?: FeedStorage;      // AsyncStorage or any getItem / setItem; default: memory for this run
  geoState?: string | (() => string | null | Promise<string | null>); // the reader's state, when the app knows it
}

interface UseSellwildListingsResult {
  listings: SellwildListing[];     // The feed, as the web widget shows it
  config: Record<string, unknown>; // The feed file's own config
  loading: boolean;                // True during a load or refresh
  error: Error | null;             // Set when the feed could not be read
  refresh: () => void;             // Load the feed again
  onListingTap: (listing: SellwildListing) => string; // Sends the click; returns the URL to open
  urlFor: (listing: SellwildListing) => string;       // The URL, without a click
  reportVisibility: (listing: SellwildListing | string, visibleFraction: number) => void;
  onViewableItemsChanged: (info) => void; // For a FlatList whose items are listings
  viewabilityConfig: { itemVisiblePercentThreshold: number };
  cardLook: (listing: SellwildListing) => { carLook: boolean; place: string | null };
  uid: string | null;              // The reader id the feed used
}
```

The hook reads the feed the way the web widget does (`spec/FEED-PARITY.md` in the repo), so an app that draws its own list shows the same listings, in the same order, for the same reader:

1. Feed slices, local cars and sports listings come in when remote config turns them on (`SLICES`, `LOCAL_CAR_LANES`, `LOCALIZED_LISTINGS`). Each falls back to the plain feed if its files are missing or slow. Local listings are added between feed listings; none replaces one, and none shows twice.
2. `onListingTap` returns the web's link for the listing (dealer links carry your partner code, shop links go through the click tracker, sellwild.com links carry the reader id) and sends a `click` event, or the dealer rule's `clickEvent` for a dealer listing. Call it on every tap.
3. Report what is on screen with `reportVisibility` (share 0..1), or pass `onViewableItemsChanged` and `viewabilityConfig` to a FlatList whose items are listings. A card at least half on screen for one second counts once per load. The first card shown sends `view`; the load's `feedView` goes when the app goes to the background or the list unmounts.
4. The reader's state for local listings is `geoState`, else `config.geo.state`, else the CloudFront region of the feed reply.
5. A local car's place goes on the price line: pass `cardLook(listing).place` to `SellwildListingCard`'s `place`.

### Link rules

Dealer and shop links follow the remote config's `linkRules` object, which Sellwild's app config build writes. The SDK holds no link hosts or ids of its own:

```json
"linkRules": {
  "dealer": { "hosts": ["dealer.example"], "dataSource": "31", "tagParam": "tag", "clickEvent": "clickDealer" },
  "shop":   { "hosts": ["shop.example"], "dataSource": "35", "clickUrl": "https://clicks.example/click?p=1&a=2&url=", "productQuery": "" }
}
```

1. A link on a `dealer.hosts` host gets your partner code as `tagParam`. A dealer listing (`dataSource`) with no link of its own opens its `remote_url`. Its taps send `clickEvent`.
2. A link on a `shop.hosts` host opens `clickUrl` followed by the link, with its `utm_*` parameters dropped. A shop listing's sellwild.com page gets `productQuery`.
3. With no `linkRules`, or a rule that is missing a field, links open as given and taps send `click`. A bad rule is not reported as a failure.

The key is lower-case on purpose: older SDKs pass UPPER_CASE object keys to Prebid Server as bidder params. See `spec/FEED-PARITY.md` section 5.

The feed is retried once after 1 s when it gets no answer, a 5xx or a body that is not JSON. Failures inside the feed are sent as `clientFailure` events, never thrown. Apps on `@sellwild/sdk-core` without React get the same from `loadSellwildFeed(config, options)`, which returns the listings and a session with `tap`, `reportVisibility`, `tick`, `setForeground` and `finish`.

---

## Direct Prebid Server Auction

For advanced integrations where you need full control over the bidding process, you can call the Prebid Server auction endpoint directly using `fetch()`. This bypasses `<SellwildBanner>` entirely and gives you raw bid responses to render however you choose.

### OpenRTB Bid Request

```ts
interface PrebidAuctionRequest {
  id: string;
  imp: Array<{
    id: string;
    banner: {
      format: Array<{ w: number; h: number }>;
    };
    ext: {
      prebid: {
        bidder: Record<string, Record<string, unknown>>;
      };
    };
  }>;
  app: {
    bundle: string;
    publisher: { id: string };
    storeurl?: string;
  };
  device: {
    ua: string;
    ip?: string;
    os: string;
    osv?: string;
  };
  regs?: {
    ext?: { gdpr?: number };
  };
  user?: {
    ext?: { consent?: string };
  };
  tmax: number;
}
```

### Sending an Auction Request

```ts
async function runPrebidAuction(): Promise<void> {
  const request: PrebidAuctionRequest = {
    id: `auction-${Date.now()}`,
    imp: [
      {
        id: 'banner-1',
        banner: {
          format: [{ w: 320, h: 50 }],
        },
        ext: {
          prebid: {
            bidder: {
              appnexus: { placement_id: 13144370 },
              ix: { siteId: '345678' },
            },
          },
        },
      },
      {
        id: 'banner-2',
        banner: {
          format: [{ w: 300, h: 250 }],
        },
        ext: {
          prebid: {
            bidder: {
              appnexus: { placement_id: 13144371 },
              openx: { unit: '540012345', delDomain: 'acme-d.openx.net' },
            },
          },
        },
      },
    ],
    app: {
      bundle: 'com.acme.app',
      publisher: { id: 'acme' },
      storeurl: 'https://play.google.com/store/apps/details?id=com.acme.app',
    },
    device: {
      ua: 'Mozilla/5.0 (Linux; Android 14; Pixel 8)',
      os: 'Android',
      osv: '14',
    },
    tmax: 1500,
  };

  try {
    const response = await fetch(
      'https://prebid.sellwild.com/openrtb2/auction',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(request),
      },
    );

    if (!response.ok) {
      throw new Error(`Auction failed: ${response.status} ${response.statusText}`);
    }

    const auctionResult = await response.json();
    handleAuctionResponse(auctionResult);
  } catch (error) {
    console.error('[Prebid] Auction error:', error);
  }
}
```

### Parsing Bid Responses

The Prebid Server response follows the OpenRTB 2.6 `BidResponse` schema:

```ts
interface PrebidBidResponse {
  id: string;
  seatbid: Array<{
    bid: Array<{
      id: string;
      impid: string;       // Matches imp[].id from the request
      price: number;        // CPM in USD
      adm: string;          // Ad markup (HTML creative)
      adid: string;
      adomain: string[];    // Advertiser domains
      w: number;
      h: number;
      ext?: {
        prebid?: {
          type: string;     // "banner", "video", "native"
          targeting?: Record<string, string>;
        };
      };
    }>;
    seat: string;           // Bidder code (e.g., "appnexus")
  }>;
  cur: string;              // Currency code
  ext?: {
    responsetimemillis?: Record<string, number>; // Per-bidder latency
    errors?: Record<string, Array<{ code: number; message: string }>>;
  };
}

function handleAuctionResponse(response: PrebidBidResponse): void {
  if (!response.seatbid?.length) {
    console.log('[Prebid] No bids returned (no fill)');
    return;
  }

  // Collect all bids, grouped by impression ID
  const bidsByImp = new Map<string, Array<{ seat: string; price: number; adm: string }>>();

  for (const seatbid of response.seatbid) {
    for (const bid of seatbid.bid) {
      const existing = bidsByImp.get(bid.impid) ?? [];
      existing.push({
        seat: seatbid.seat,
        price: bid.price,
        adm: bid.adm,
      });
      bidsByImp.set(bid.impid, existing);
    }
  }

  // Select the winning bid for each impression (highest CPM)
  for (const [impId, bids] of bidsByImp) {
    const winner = bids.reduce((a, b) => (a.price > b.price ? a : b));
    console.log(
      `[Prebid] Winner for ${impId}: ${winner.seat} at $${winner.price.toFixed(2)} CPM`,
    );
    // Render winner.adm yourself (see "Rendering Winning Creatives" below).
  }

  // Log per-bidder latency for diagnostics
  if (response.ext?.responsetimemillis) {
    for (const [bidder, ms] of Object.entries(response.ext.responsetimemillis)) {
      console.log(`[Prebid] ${bidder} responded in ${ms}ms`);
    }
  }
}
```

### Rendering Winning Creatives

> **Note:** This is an advanced escape hatch for partners who want to render `adm` themselves instead of using `<SellwildBanner>`. It does not use Google Ad Manager or the SDK's native ad path -- you are responsible for impression tracking, viewability measurement, and click handling. The supported integration is `<SellwildBanner>`, which renders through `AdManagerBannerView` (iOS) or `AdManagerAdView` (Android) without a WebView.

The SDK does not ship an `adm` renderer and does not depend on `react-native-webview`. If you render `adm` yourself, the renderer is yours to build and maintain in your app.

---

## Prebid Server Configuration

The `prebidServer` object on `SellwildConfig` controls server-side header bidding. When present, `<SellwildBanner>` bootstraps Prebid Mobile with these values and routes every auction through the specified Prebid Server instance.

### Configuration Object

```ts
interface PrebidServerConfig {
  /** Your Prebid Server account ID. */
  accountId: string;

  /**
   * Full URL to the Prebid Server auction endpoint.
   * Sellwild's managed instance: https://prebid.sellwild.com/openrtb2/auction
   */
  endpoint: string;

  /**
   * Bidder codes to route through Prebid Server.
   * Must match the adapter names configured on the server.
   */
  bidders: string[];

  /** Server-side auction timeout in milliseconds. Default: 1500. */
  timeout?: number;

  /**
   * Cookie sync endpoint. Derived from `endpoint` if omitted.
   * Only needed if your Prebid Server uses a non-standard path.
   */
  syncEndpoint?: string;
}
```

### Field Reference

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `accountId` | `string` | Yes | -- | Your Prebid Server account ID |
| `endpoint` | `string` | Yes | -- | Full auction endpoint URL |
| `bidders` | `string[]` | Yes | -- | Bidder adapter codes for server-side routing |
| `timeout` | `number` | No | `1500` | Auction timeout in milliseconds |
| `syncEndpoint` | `string` | No | Derived | `/cookie_sync` URL override |

### Example

```ts
prebidServer: {
  accountId: 'acme',
  endpoint: 'https://prebid.sellwild.com/openrtb2/auction',
  bidders: ['appnexus', 'rubicon', 'ix', 'openx'],
  timeout: 1500,
}
```

When `prebidServer` is set, `<SellwildBanner>`:

1. Bootstraps Prebid Mobile with `accountId`, `endpoint`, and `timeout` on first use.
2. Builds an OpenRTB 2.6 banner ad unit on every `load()`, including any passthrough bidder parameters from `SellwildConfig.remote`.
3. Posts the request to your Prebid Server endpoint and applies the winning bid's targeting keywords to the underlying GAM ad request.

---

## GrowthCode Signal Resolve

**GrowthCode Signal Resolve** is the SDK-resolved counterpart to partner-supplied eids: when enabled, the SDK syncs with GrowthCode, persists the returned **GCID**, and merges GrowthCode's eids into every native Prebid auction. It is **OFF by default** and controlled entirely from the CMS. Requires **SDK 1.6+**; your explicitly-set eids still win on a source conflict.

The remote `GROWTHCODE_*` keys ride the CMS/remote passthrough automatically — **no JS needed** to enable it. For a code-pinned value, pass an optional `growthCode` object on the `config` prop (precedence: local field → remote `GROWTHCODE_*` → default):

```tsx
<SellwildBanner config={{ ...config, growthCode: { partnerId: 'YOUR_PID', syncUrl: 'https://example.com' } }} size="300x250" zoneId="acme-mobile" />
```

The MAID policy is handled natively per platform: iOS reads the IDFA only when the app already has ATT authorization; Android reads the GAID by reflection with no added dependency. The SDK never prompts for tracking and adds no new dependency.

See **[GrowthCode Signal Resolve](./prebid-server.md#growthcode-signal-resolve)** for the sync flow, remote keys, throttle/TTL, and MAID policy.

---

## House ads

House ads work **automatically** in React Native — **no extra JS wiring**. `<SellwildBanner>` and `<SellwildFeed>` are backed by the native iOS/Android views, which render a house-ad backdrop behind the ad slot that shows through only when a paid creative is absent (a no-fill, or the transient blank while a `prebidOnly` slot refreshes). When a real creative renders it covers the backdrop, so the slot auto-reverts to the paid ad. This removes the "ad goes blank then pops back" flash on the `prebidOnly` refresh path and backfills no-fills with your own inventory.

Everything is driven by the `MOBILE_HOUSE_AD_*` remote keys, which ride the CMS/remote passthrough automatically, and the native feed supplies the MREC listing fallback itself. Nothing to install or configure in JS. See [Configuration → House ads](./configuration#house-ads-mobile) for the keys, precedence, and kill switch.

### House-fill events

When a house ad backfills an empty slot (a no-fill), both components emit a callback so you can track house fills separately from paid impressions:

- `<SellwildBanner onHouseImpression={(zoneId) => …} />`
- `<SellwildFeed onHouseAdImpression={(zoneId) => …} />`

```tsx
<SellwildFeed
  config={config}
  onAdImpression={(zoneId) => track('paid_impression', { zoneId })}
  onHouseAdImpression={(zoneId) => track('house_impression', { zoneId })}
/>
```

> These fire only on a no-fill (when the backdrop is actually visible), not for the transient `prebidOnly` refresh gap. A house fill is **not** a paid impression — report it separately.

### Boltive block events

With Boltive enabled (`MOBILE_BOLTIVE_ENABLED`), `<SellwildBanner onBlocked={(zoneId) => …} />` fires when Boltive blocks a rendered creative. The native SDK already shows the house ad and re-auctions, so this is for reporting only. Ad slots inside `<SellwildFeed>` are monitored too; their blocks are reported through the SDK's `adBlocked` analytics event. See [Boltive](./prebid-server.md#boltive-ad-quality-blocking).

---

## Metro Configuration

When developing against a local copy of the Sellwild SDK (e.g., the monorepo at `../sellwild-sdk`), configure Metro to resolve the local packages.

### metro.config.js

```js
const { getDefaultConfig, mergeConfig } = require('@react-native/metro-config');
const path = require('path');

// Path to your local sellwild-sdk checkout
const sellwildSdkRoot = path.resolve(__dirname, '../sellwild-sdk');

const config = {
  watchFolders: [
    sellwildSdkRoot,
  ],
  resolver: {
    // Ensure Metro does not resolve duplicate React/React Native copies
    // from the SDK's own node_modules.
    nodeModulesPaths: [
      path.resolve(__dirname, 'node_modules'),
    ],
    // Redirect @sellwild/* imports to the local source
    extraNodeModules: {
      '@sellwild/sdk-core': path.resolve(sellwildSdkRoot, 'core'),
      '@sellwild/react-native-sdk': path.resolve(sellwildSdkRoot, 'react-native'),
    },
    // Block duplicate copies of these packages from the SDK workspace
    blockList: [
      new RegExp(
        path.resolve(sellwildSdkRoot, 'node_modules', 'react-native') + '/.*',
      ),
      new RegExp(
        path.resolve(sellwildSdkRoot, 'node_modules', 'react') + '/.*',
      ),
    ],
  },
};

module.exports = mergeConfig(getDefaultConfig(__dirname), config);
```

### Common Metro issues

| Symptom | Cause | Fix |
|---------|-------|-----|
| `Unable to resolve module @sellwild/sdk-core` | Missing `extraNodeModules` entry | Add the path mapping shown above |
| `Duplicate module name: react` | SDK workspace has its own `react` copy | Add `blockList` entries |
| `EMFILE: too many open files` | Watchman watching too many directories | Add `.watchmanconfig` with `"ignore_dirs"` |

---

## GDPR and Privacy

The Sellwild SDK supports GDPR consent signaling through the Prebid Server auction flow. When `prebidServer` is configured, Prebid Mobile attaches `regs.ext.gdpr` and `user.ext.consent` to every OpenRTB request, and the Google Mobile Ads SDK consumes the same TCF values for its own EU User Consent enforcement.

### Configuration

Pass GDPR parameters through the `SellwildConfig`:

```ts
const config: PartialSellwildConfig = {
  partnerCode: 'acme',

  // GDPR consent signals
  gdprApplies: true,
  tcString: 'CPXxRfAPXxRfAAfKABENB-CgAAAAAAAAAAYgAAAAAAAA',

  // IAB TCF version (2 = TCF v2.x)
  tcfVersion: 2,

  // GPP (Global Privacy Platform) support
  gppEnabled: true,

  prebidServer: {
    accountId: 'acme',
    endpoint: 'https://prebid.sellwild.com/openrtb2/auction',
    bidders: ['appnexus', 'rubicon', 'ix', 'openx'],
    timeout: 1500,
  },
};
```

### How Consent Flows Through the SDK

1. The host app collects consent through its own CMP (OneTrust, Didomi, etc.). Per the IAB TCF v2.x specification, the CMP writes `IABTCF_TCString` and `IABTCF_gdprApplies` to `UserDefaults` (iOS) and `SharedPreferences` (Android).
2. Prebid Mobile reads those keys directly when building each OpenRTB request and attaches them as `regs.ext.gdpr` and `user.ext.consent`.
3. Prebid Server forwards the consent string to all bidders. Bidders that lack consent for required purposes are excluded from the auction.

You can also pass `gdprApplies` and `tcString` explicitly through `SellwildConfig` if your app does not write the standard IAB keys.

### Direct Auction Requests

When calling the Prebid Server auction endpoint directly via `fetch()`, include GDPR signals in the OpenRTB request body:

```ts
const request = {
  // ...imp, app, device...
  regs: {
    ext: { gdpr: 1 },
  },
  user: {
    ext: {
      consent: 'CPXxRfAPXxRfAAfKABENB-CgAAAAAAAAAAYgAAAAAAAA',
    },
  },
  tmax: 1500,
};
```

### Important Notes

- **Prebid Server defaults to `gdpr=1`** (GDPR applies). If no consent string is present, all bidder calls are suppressed. Always explicitly set `gdprApplies: false` for non-GDPR traffic.
- **Native CMP bridging is not automatic.** If the host app uses a native CMP, it must read the consent string from `NSUserDefaults` (key: `IABTCF_TCString`) or `SharedPreferences` and pass it through `SellwildConfig`.
- **CCPA/US Privacy** is supported through the GPP framework when `gppEnabled: true`.

---

## TypeScript Reference

The SDK exports all types from `@sellwild/react-native-sdk` for convenience. The canonical definitions live in `@sellwild/sdk-core`.

### Exported Types

```ts
// Configuration
import type {
  SellwildConfig,
  PartialSellwildConfig,
  PrebidServerConfig,
} from '@sellwild/react-native-sdk';

// Listings
import type {
  SellwildListing,
  SellwildPhoto,
  SellwildUser,
  SellwildListingsResponse,
} from '@sellwild/react-native-sdk';

// Ads
import type {
  AdSize,            // '300x250' | '320x50' | '728x90' | '160x600' | '300x600' | '1x1'
  AdPlacement,
  AdPlacementType,   // 'banner_top' | 'banner_bottom' | 'inline' | 'interstitial'
} from '@sellwild/react-native-sdk';

// Component props
import type {
  SellwildFeedProps,
  SellwildBannerProps,
  SellwildListingCardProps,
  UseSellwildListingsResult,
} from '@sellwild/react-native-sdk';
```

### Key Interfaces

#### SellwildConfig (abridged)

```ts
interface SellwildConfig {
  // Required
  partnerCode: string;

  // App identity
  appBundleId?: string;
  appStoreUrl?: string;

  // Prebid Server
  prebidServer?: PrebidServerConfig;

  // Display
  titleColor: string;
  priceColor: string;
  priceFontColor: string;
  fontSize: number;
  fontFamily: string;
  fontColor: string;
  cardWidth: string;
  cardHeight: string;
  colors: string[];

  // Ads
  bannerZid: number | string;
  gamTag: string;
  adRefreshMax: number;
  adRefreshMaxMobile: number;
  adRefreshInterval: number;

  // Privacy
  gppEnabled: boolean;
  tcfVersion: number;

  // Debug
  debug: boolean;
}
```

#### SellwildListing

```ts
interface SellwildListing {
  id: string;
  status: string;
  title: string;
  text: string;
  url: string;
  categoryId: string;
  categoryGroupId: string;
  currency: string;
  price: string;
  strikePrice: string;
  has_photo: boolean;
  photo_count: number;
  photos: SellwildPhoto[];
  createdDate: string;
  videoUrl: string;
  shippable: string;
  listingType: string;
  dataSourceId: string;
  user: SellwildUser;
  distance?: number;
}
```

#### SellwildPhoto

```ts
interface SellwildPhoto {
  url: string;
  thumbUrl: string;
  background?: string;
}
```

#### SellwildUser

```ts
interface SellwildUser {
  id: string;
  firstName: string;
  lastName: string;
  username: string;
  membershipType: string;
  trustLevel: string;
  has_photo: string;
  photos: SellwildPhoto[];
  isPhoneVerified: boolean;
}
```

### Utility Functions

```ts
import {
  buildConfig,
  currencyToSymbol,
  type SellwildConfig,
} from '@sellwild/react-native-sdk';

// Build a full SellwildConfig from partial input with defaults applied
const config: SellwildConfig = buildConfig({
  partnerCode: 'acme',
});

// Convert ISO currency code to symbol
currencyToSymbol('USD'); // '$'
currencyToSymbol('EUR'); // '\u20ac'
currencyToSymbol('GBP'); // '\u00a3'
```

---

## Troubleshooting

### Metro bundler cannot resolve `@sellwild/sdk-core`

**Symptom:** `error: Error: Unable to resolve module @sellwild/sdk-core`

**Cause:** The core package is not installed or Metro cannot locate it.

**Fix:**

```bash
# Verify the package is installed
npm ls @sellwild/sdk-core

# If missing, reinstall
npm install @sellwild/react-native-sdk

# Clear Metro cache and restart
npx react-native start --reset-cache
```

If developing against a local SDK checkout, ensure `extraNodeModules` is configured in `metro.config.js` (see [Metro Configuration](#metro-configuration)).

---

### Android build fails after installing the package

- `Could not find com.sellwild:sdk:<version>`: add `https://maven.sellwild.com/releases` to the repositories in your root `android/build.gradle`. See [step 3 of Installation](#_3-android-gradle-setup).
- `was compiled with an incompatible version of Kotlin. The actual metadata version is 2.1.0`: your app uses Kotlin 1.9. Add the `kotlin-stdlib` pin from the same step.
- `Java type mismatch ... Use explicit cast` in `SellwildBannerViewManager.kt` or `SellwildFeedViewManager.kt`: upgrade to `@sellwild/react-native-sdk` 1.10.1 or later.

---

### `pod install` fails on iOS

**Symptom:** `[!] CocoaPods could not find compatible versions for pod "SellwildSDK"` .

**Fix:** from 1.10.0, first check that `ios/Podfile` has the `pod 'SellwildSDK', :git => ..., :tag => '<version>'` line from [step 2 of Installation](#_2-ios-install-native-dependencies), with the same version as the npm package. Without it CocoaPods looks on trunk, where the newest version is 1.9.0. If the line is there:

```bash
cd ios
pod deintegrate
pod cache clean --all
pod install --repo-update
cd ..
```

If using Xcode 15+, ensure your deployment target is iOS 13.0 or later in `ios/Podfile`:

```ruby
platform :ios, '13.0'
```

---

### App Transport Security (ATS) blocks network requests

**Symptom:** iOS console shows `App Transport Security has blocked a cleartext HTTP resource load`.

**Cause:** The SDK endpoints use HTTPS, but a misconfigured proxy or redirect may downgrade to HTTP.

**Fix:** Add the ATS exception domains listed in [iOS Configuration](#ios-configuration). For development with a local Prebid Server over HTTP, temporarily allow arbitrary loads:

```xml
<key>NSAppTransportSecurity</key>
<dict>
  <key>NSAllowsArbitraryLoads</key>
  <true/>
</dict>
```

Remove this before submitting to the App Store.

---

### No fill -- banner renders blank

**Symptom:** `<SellwildBanner>` mounts but no ad creative appears, or `onAdFailed` fires with a "no fill" reason.

**Cause:** No bidder returned a bid above floor price, the configured GAM ad unit is empty, or the bidder configuration is incorrect.

**Diagnostic steps:**

1. Enable debug mode:

```ts
const config = buildConfig({
  partnerCode: 'acme',
  debug: true,
});
```

2. Inspect Prebid Mobile and GMA logs natively. On iOS, run the app under Xcode and filter the console by `Sellwild`, `PrebidMobile`, and `Google`. On Android, run `adb logcat` and filter by the same tags.

3. Verify the Prebid Server is responding:

```bash
curl -X POST https://prebid.sellwild.com/openrtb2/auction \
  -H "Content-Type: application/json" \
  -d '{
    "id": "test-1",
    "imp": [{
      "id": "imp-1",
      "banner": { "format": [{ "w": 320, "h": 50 }] },
      "ext": {
        "prebid": {
          "bidder": {
            "appnexus": { "placement_id": 13144370 }
          }
        }
      }
    }],
    "app": {
      "bundle": "com.acme.app",
      "publisher": { "id": "acme" }
    },
    "tmax": 1500
  }'
```

4. Check the response for `ext.errors` or `ext.responsetimemillis` to identify bidder-level issues.

---

### Banner re-mounts on every parent render

**Symptom:** The banner resets or re-runs the auction when unrelated state changes in the parent component.

**Cause:** A new `config` object reference is created on each render, causing the native bridge to tear down and rebuild the underlying ad view.

**Fix:** Memoize the `config` object so it has a stable identity across renders:

```tsx
const sdkConfig = useMemo(
  () => buildConfig({ partnerCode: 'acme' }),
  [],
);
```

---

### Android cleartext traffic error

**Symptom:** `java.io.IOException: Cleartext HTTP traffic to prebid.sellwild.com not permitted`

**Cause:** Android 9+ blocks cleartext HTTP by default. The Sellwild production endpoints use HTTPS, so this error indicates either a redirect issue or a local development server.

**Fix:** See [Android Configuration](#android-configuration) for network security config setup.

---

### `useSellwildListings` refresh returns stale data

**Symptom:** Calling `refresh()` does not fetch new listings.

**Cause:** This was a known issue in earlier SDK versions where the listing cache was not cleared on refresh. Current versions start a new feed load on every `refresh()`.

**Fix:** Update to the latest version of `@sellwild/react-native-sdk`:

```bash
npm install @sellwild/react-native-sdk@latest
```

---

## Further Reading

- [Prebid Server OpenRTB Auction Endpoint](https://docs.prebid.org/prebid-server/endpoints/openrtb2/pbs-endpoint-auction.html)
- [OpenRTB 2.6 Specification](https://www.iab.com/wp-content/uploads/2022/04/OpenRTB-2-6_FINAL.pdf)
- [IAB TCF v2.2](https://iabeurope.eu/tcf-2-0/)
- [Prebid Server Configuration](/guide/prebid-server)
