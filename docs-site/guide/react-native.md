# React Native

The React Native package wraps the native iOS and Android SDKs. The feed and banner are native views, not WebViews, so a React Native app gets the same ads and listings as a native app.

## Requirements

| Item | Minimum |
|---|---|
| React Native | 0.70 (tested on 0.74). 0.76 and later need SDK 1.10.1 or later |
| React | 17 |
| iOS deployment target | 15.0 |
| Android `minSdk` | 23 (`compileSdk` 36 recommended) |
| JDK | 17 |

You also need the **partner code** and **slug** that Sellwild gives you. See [Before you start](/guide/before-you-start).

## Install

```bash
npm install @sellwild/react-native-sdk
```

This also installs `@sellwild/sdk-core`. Autolinking adds the native bridge on both platforms.

### iOS

The native iOS SDK is not on the CocoaPods trunk, so add these lines inside your app target in `ios/Podfile`, with the same SDK version as the npm package:

```ruby
platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static

  pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.2'
  pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
  pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'

  # ...the rest of your React Native target
end
```

Then run:

```bash
cd ios && pod install && cd ..
```

### Android

The native Android SDK is published to Sellwild's Maven repository. Add it to the repositories in your root `android/build.gradle`:

```groovy
allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url "https://maven.sellwild.com/releases" }
    }
}
```

Without it the build fails with `Could not find com.sellwild:sdk:1.11.2`.

**If your app uses Kotlin 1.9** (`kotlinVersion = "1.9.x"` in `android/build.gradle`), pin the Kotlin standard library to your own Kotlin version, in the same file:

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

The SDK is built with Kotlin 2.1 but can be read by Kotlin 1.9. Without the pin, Gradle raises your app's standard library to 2.1 and the 1.9 compiler fails with `was compiled with an incompatible version of Kotlin`. Apps on Kotlin 2.x don't need this.

To confirm autolinking found the package, run `npx react-native config` and look for `@sellwild/react-native-sdk` under `dependencies`.

## Native setup

The SDK renders ads with Google Mobile Ads, which needs an app ID on each platform. Use the AdMob or Ad Manager app ID you already have, or the one Sellwild gives you.

**iOS**, in `ios/MyApp/Info.plist`:

```xml
<key>GADApplicationIdentifier</key>
<string>ca-app-pub-0000000000000000~0000000000</string>
```

**Android**, in `android/app/src/main/AndroidManifest.xml`, inside `<application>`:

```xml
<meta-data
    android:name="com.google.android.gms.ads.APPLICATION_ID"
    android:value="ca-app-pub-0000000000000000~0000000000" />
```

**SKAdNetwork (iOS, recommended).** Add the `SKAdNetworkItems` list Sellwild gives you to `Info.plist`. Advertisers who buy app installs need it. See [Privacy and consent](/guide/privacy#skadnetwork).

All SDK traffic uses HTTPS. You don't need App Transport Security exceptions or Android cleartext settings for the SDK.

## Configure

Call `configure()` once, early, and pass the result to every Sellwild component. It downloads your app's settings from Sellwild and starts the native ad SDKs, so the first ad loads faster.

```tsx
import { configure, type SellwildConfig } from '@sellwild/react-native-sdk';

const config: SellwildConfig = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG');
```

The optional third argument takes:

| Option | Type | Description |
|---|---|---|
| `overrides` | `Partial<SellwildConfig>` | Values your app controls. Supported: `appBundleId` (Android only), `appStoreUrl`, `geo`, `debug`. |
| `timeout` | `number` | Milliseconds to wait for the settings. Default `5000`. |
| `signal` | `AbortSignal` | Cancels the request. |

```tsx
const config = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG', {
  overrides: { debug: __DEV__ },
});
```

Sellwild normally sets your bundle ID and store URL for each platform, so you rarely need to override them. If the download fails, `configure()` still resolves, with default settings, instead of throwing.

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

Keep the config object stable. Store it in state or a context once, rather than creating a new one on each render, or the native views reload.

## Feed

`<SellwildFeed>` is a native, scrolling list of marketplace listings with ads placed between them.

```tsx
import React, { useEffect, useState } from 'react';
import { ActivityIndicator, SafeAreaView } from 'react-native';
import { configure, SellwildFeed, type SellwildConfig } from '@sellwild/react-native-sdk';

export default function MarketplaceScreen() {
  const [config, setConfig] = useState<SellwildConfig | null>(null);

  useEffect(() => {
    configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG').then(setConfig);
  }, []);

  if (!config) return <ActivityIndicator />;

  return (
    <SafeAreaView style={{ flex: 1 }}>
      <SellwildFeed
        config={config}
        onFeedReady={(count) => console.log('Listings:', count)}
        onError={(err) => console.warn('Feed error:', err.message)}
      />
    </SafeAreaView>
  );
}
```

### Props

| Prop | Type | Description |
|---|---|---|
| `config` | `SellwildConfig` | Required. The result of `configure()`. |
| `style` | `ViewStyle` | Optional. The feed fills its container by default. |
| `scrollEnabled` | `boolean` | Default `true`. Set `false` to [embed the feed in a ScrollView](#embedding-in-a-scrollview). |
| `consumeListingTaps` | `boolean` | Default `false`: the SDK opens a tapped listing in an in-app browser (SFSafariViewController or Custom Tabs). Set `true` to handle navigation yourself in `onListingTap`. |
| `onListingTap` | `(listing: SellwildListing) => void` | A listing was tapped. Notification only: the return value is ignored. To stop the SDK opening the listing, set `consumeListingTaps`. |
| `onLoad` | `() => void` | The first listings request finished. Also fires when it returned no listings. |
| `onFeedReady` | `(listingCount: number) => void` | Listings are in the feed. `0` means an empty feed. Prefer this to `onLoad`. |
| `onAdImpression` | `(zoneId: string) => void` | An ad creative rendered in a feed row. |
| `onHouseAdImpression` | `(zoneId: string) => void` | A house ad filled an empty ad row. Not a paid ad. |
| `onAdClicked` | `(zoneId: string) => void` | An ad in a feed row was tapped. |
| `onContentSizeChange` | `(e: { width?: number; height: number }) => void` | The feed's content height changed, in points (iOS) or dp (Android). |
| `onError` | `(error: Error) => void` | The listings request failed, or a row failed to render. |

### Handling listing taps yourself

To open listings in your own screen, set `consumeListingTaps`:

```tsx
<SellwildFeed
  config={config}
  consumeListingTaps
  onListingTap={(listing) => navigation.navigate('Listing', { id: listing.id })}
/>
```

React Native delivers native events to JavaScript after the tap has been handled, so returning `true` from `onListingTap` can't stop the SDK. In development builds the SDK logs a warning if you try.

### Embedding in a ScrollView

To place the feed inside your own `ScrollView`, with other content above or below it, set `scrollEnabled={false}`:

```tsx
<ScrollView>
  <MyHeader />
  <SellwildFeed config={config} scrollEnabled={false} />
  <MyFooter />
</ScrollView>
```

With scrolling off, the feed sets its own height from its content, so you don't set a height. Use `onContentSizeChange` if your layout needs the height too. Keep in mind:

- Pull-to-refresh is off, because your `ScrollView` owns the scroll gesture.
- The feed renders every row at once rather than only the visible ones.

See [Ad sizes](/guide/ad-sizes) for how slots and feed rows size themselves.

## Banner

`<SellwildBanner>` shows one ad in a fixed placement. Each banner needs a zone ID, which Sellwild provides (see [Before you start](/guide/before-you-start)). The feed doesn't need one: it supplies its own zones.

```tsx
import { SellwildBanner } from '@sellwild/react-native-sdk';

<SellwildBanner
  config={config}
  size="320x50"
  zoneId="YOUR_ZONE_ID"
  onImpression={() => console.log('Ad rendered')}
  onError={(err) => console.warn('No ad:', err.message)}
/>
```

### Props

| Prop | Type | Description |
|---|---|---|
| `config` | `SellwildConfig` | Required. The result of `configure()`. |
| `size` | `AdSize` | Required. One of `'320x50'`, `'300x250'`, `'728x90'`, `'300x600'`, `'160x600'`. |
| `zoneId` | `string \| number` | Required. The zone ID for this placement. Sellwild provides zone IDs; see [Before you start](/guide/before-you-start). Without one, nothing loads and `onError` fires. |
| `style` | `ViewStyle` | Optional. For margins and alignment. Don't set `width` or `height`: the banner sizes itself. |
| `onImpression` | `() => void` | An ad creative rendered. |
| `onHouseImpression` | `(zoneId: string) => void` | A house ad filled the slot because no paid ad won. Not a paid ad. |
| `onClick` | `() => void` | The ad was tapped. |
| `onError` | `(error: Error) => void` | No ad loaded (no fill, or an error). `error.message` says why. |
| `onBlocked` | `(zoneId: string) => void` | Ad-quality scanning blocked the creative. The SDK replaces it on its own; this is for reporting. |

The banner reserves room for the largest size the placement can show, then shrinks to the creative that renders. Banners may refresh on a schedule Sellwild sets, and pause refreshing while they are hidden. See [Ad sizes](/guide/ad-sizes).

## Your own listings layout

To lay out listings yourself, use the `useSellwildListings` hook with `<SellwildListingCard>`. These show listings only; add `<SellwildBanner>` rows where you want ads.

```tsx
import { FlatList, Linking, Text } from 'react-native';
import { SellwildListingCard, useSellwildListings, type SellwildConfig } from '@sellwild/react-native-sdk';

function Listings({ config }: { config: SellwildConfig }) {
  const { listings, loading, error, refresh } = useSellwildListings(config);

  if (error) return <Text>Couldn't load listings.</Text>;

  return (
    <FlatList
      data={listings}
      keyExtractor={(item) => item.id}
      refreshing={loading}
      onRefresh={refresh}
      renderItem={({ item }) => (
        <SellwildListingCard
          listing={item}
          config={config}
          onPress={(listing) => Linking.openURL(listing.url)}
        />
      )}
    />
  );
}
```

`useSellwildListings(config)` returns:

| Field | Type | Description |
|---|---|---|
| `listings` | `SellwildListing[]` | The listings. |
| `loading` | `boolean` | `true` while a request is running. |
| `error` | `Error \| null` | The last error, if any. |
| `refresh` | `() => void` | Fetches the listings again from the network. |
| `config` | `Record<string, unknown>` | Display settings returned with the listings. |

`<SellwildListingCard>` props: `listing` and `config` (required), `onPress?: (listing) => void`, `style?: ViewStyle`. The card does nothing on tap unless you pass `onPress`.

## Audience signals

Pass your own identity and location signals to the auction. See [Audience signals](/guide/audience-signals) for the fields and when to call them.

```tsx
import { setExternalUserIds, setGeo } from '@sellwild/react-native-sdk';

setExternalUserIds([{ source: 'example.com', uids: [{ id: 'abc123', atype: 1 }] }]);
setGeo({ country: 'USA', state: 'CA', zip: '94103' });
```

## Events

Each callback above maps to the same event on iOS and Android. An impression callback fires when an ad creative renders; it is not a billing or viewability count. House-ad callbacks mean the slot was filled with an unpaid Sellwild ad. See [Ad events](/guide/ad-events) for every callback and when it fires.

## TypeScript types

Every type is exported from `@sellwild/react-native-sdk`:

```ts
import type {
  SellwildConfig,
  SellwildListing,
  SellwildListingsResponse,
  SellwildPhoto,
  SellwildUser,
  SellwildGeo,
  SellwildEid,
  SellwildEidUid,
  AdSize,
  ConfigureOptions,
  SellwildFeedProps,
  SellwildBannerProps,
  SellwildListingCardProps,
  UseSellwildListingsResult,
} from '@sellwild/react-native-sdk';
```

The listing fields you are most likely to use:

```ts
interface SellwildListing {
  id: string;
  title: string;
  text: string;
  url: string;
  price: string;        // a number as a string
  strikePrice: string;  // the original price, if discounted
  currency: string;     // ISO code, e.g. "USD"
  photos: SellwildPhoto[];
  user: SellwildUser;
  // ...and more
}

interface SellwildPhoto {
  url: string;
  thumbUrl: string;
}
```

`currencyToSymbol('USD')` returns `'$'`, for showing prices.

## Troubleshooting

**`Could not find com.sellwild:sdk:1.11.2`.** Add the Maven repository from [Install, Android](#android) to your root `android/build.gradle`.

**`was compiled with an incompatible version of Kotlin`.** Your app is on Kotlin 1.9. Add the Kotlin pin from [Install, Android](#android).

**`Java type mismatch ... Use explicit cast` in `SellwildBannerViewManager.kt` or `SellwildFeedViewManager.kt`.** You're on React Native 0.76 or later with an older SDK. Upgrade to 1.10.1 or later.

**`CocoaPods could not find compatible versions for pod "SellwildSDK"`.** Check that `ios/Podfile` has the three `:git`/`:tag` lines from [Install, iOS](#ios), with the same version as the npm package, and `platform :ios, '15.0'` or higher. Then run `pod install --repo-update`.

**"Sellwild native feed (or banner) not available" placeholder.** The native bridge isn't in your build. Run `pod install`, then rebuild the app; a JavaScript reload isn't enough.

**Banner stays empty.** Check that `zoneId` is set to a zone ID Sellwild gave you (without one, nothing loads and `onError` fires) and that the Google Mobile Ads app ID is set (see [Native setup](#native-setup)). Set `overrides: { debug: true }` and watch the Xcode console or `adb logcat` for messages from Sellwild, Prebid and Google. An `onError` call with no fill is normal from time to time.

**The banner or feed reloads on every render.** Create the config once and keep it in state; see [Configure](#configure).

More: [Troubleshooting](/guide/troubleshooting). Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
