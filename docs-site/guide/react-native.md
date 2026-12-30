# React Native

Add the Sellwild SDK to a React Native app. The package wraps the native iOS and Android SDKs: the feed and banner are native views, so your app gets the same ads and listings as a native app. For the shortest path, see [Quick start](/guide/quick-start).

## Requirements

| Item | Minimum |
|---|---|
| React Native | 0.70 (tested on 0.74) |
| React | 17 |
| iOS deployment target | 15.0 |
| Xcode, for iOS builds | 16.4, from the release after 1.15.0 |
| Android `minSdk` | 23 (`compileSdk` 36 recommended) |
| JDK | 17 |

You also need a partner code and slug from Sellwild, and a zone ID for each banner placement. See [Before you start](/guide/before-you-start).

## Install

```bash
npm install @sellwild/react-native-sdk
```

This also installs `@sellwild/sdk-core`. Autolinking adds the native bridge on both platforms.

### iOS

The native iOS SDK is not on the CocoaPods trunk. Add these lines inside your app target in `ios/Podfile`, with the same SDK version as the npm package:

```ruby
platform :ios, '15.0'

target 'MyApp' do
  use_frameworks! :linkage => :static

  pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.15.0'
  pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
  pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'

  # ...the rest of your React Native target
end
```

The SDK needs iOS 15.0 or later. If your Podfile already sets a later version, keep it: recent React Native versions set `platform :ios, min_ios_version_supported`, which is above 15.0, and lowering it makes `pod install` fail with "required a higher minimum deployment target".

Then run:

```bash
cd ios && pod install && cd ..
```

### Android

The native Android SDK is published only to Sellwild's Maven repository. Add it to the repositories in your root `android/build.gradle`:

```groovy
allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url "https://maven.sellwild.com/releases" }
    }
}
```

Without it the build fails with `Could not find com.sellwild:sdk:1.15.0`.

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

Without the pin, Gradle raises your app's standard library to Kotlin 2.1 and the 1.9 compiler fails with `was compiled with an incompatible version of Kotlin`. Apps on Kotlin 2.x don't need this.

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

**SKAdNetwork (iOS, recommended).** Add the `SKAdNetworkItems` list Sellwild gives you to `Info.plist`; see [Privacy and consent](/guide/privacy#skadnetwork).

All SDK traffic uses HTTPS, so you need no App Transport Security exceptions or Android cleartext settings.

## Configure

Call `configure()` once, early, and pass the result to every Sellwild component. It downloads your app's settings from Sellwild and starts the native ad SDKs, so the first ad loads faster. It never throws. If the download fails, it uses the last settings saved on the device (from 1.15.0), or default settings, which load no ads, when there are none.

```tsx
import { configure, type SellwildConfig } from '@sellwild/react-native-sdk';

const config: SellwildConfig = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG');
```

The optional third argument takes:

| Option | Type | Description |
|---|---|---|
| `overrides` | `Partial<SellwildConfig>` | Values your app controls. Supported: `appBundleId` (Android only), `appStoreUrl`, `geo`, `debug`. |
| `timeout` | `number` | Milliseconds to wait for the settings. Default `5000`. |
| `useCachedConfigFirst` | `boolean` | Default `false`. From 1.15.0: start from the settings saved by an earlier download without waiting, and download the current ones for the next call. |
| `signal` | `AbortSignal` | Stops waiting; the call resolves with default settings. |

```tsx
const config = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG', {
  overrides: { debug: __DEV__ },
});
```

Sellwild normally sets your bundle ID and store URL for each platform, so you rarely need to override them.

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

### Calling it more than once

From 1.15.0, `configure()` is safe to call on every screen. It returns settings downloaded in the last 5 minutes at once, and calls made at the same time share one download. After 5 minutes the next call downloads again and waits for it, so a change Sellwild makes reaches an open app within about 5 minutes. Your `overrides` run on every call. To force a new download, call `clearRemoteConfigCache()` first.

Before 1.15.0, React Native kept the first settings until the app was closed.

Keep the config object stable: store it in state or a context once. A new object on each render makes the native views reload.

## Feed

`<SellwildFeed>` is a scrolling list of marketplace listings with ads between them. It needs no zone ID.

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

Returning `true` from `onListingTap` can't stop the SDK, because React Native delivers the event after the tap is handled. In development builds the SDK warns if you try.

### Embedding in a ScrollView

To place the feed inside your own `ScrollView`, with other content above or below it, set `scrollEnabled={false}`:

```tsx
<ScrollView>
  <MyHeader />
  <SellwildFeed config={config} scrollEnabled={false} />
  <MyFooter />
</ScrollView>
```

With scrolling off, the feed sets its own height from its content, renders every row at once, and has no pull-to-refresh. Details: [Ad sizes and layout: Feed inside a scroll view](/guide/ad-sizes#feed-inside-a-scroll-view).

## Banner

`<SellwildBanner>` shows one ad in a fixed placement. Pass the zone ID Sellwild gave you for that placement.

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
| `zoneId` | `string \| number` | Required. The zone ID for this placement. Without one, nothing loads and `onError` fires. |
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
  const { listings, loading, error, refresh, onListingTap } = useSellwildListings(config);

  if (error && listings.length === 0) return <Text>Couldn't load listings.</Text>;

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
          onPress={(listing) => Linking.openURL(onListingTap(listing))}
        />
      )}
    />
  );
}
```

`onListingTap` is not in 1.15.0. There, open `listing.url` when the listing has one, else `https://sellwild.com/product/${listing.id}`.

`useSellwildListings(config)` returns:

| Field | Type | Description |
|---|---|---|
| `listings` | `SellwildListing[]` | The listings. |
| `loading` | `boolean` | `true` while a request is running. |
| `error` | `Error \| null` | Why the last load failed, or `null`. After a failed refresh the earlier listings stay. |
| `refresh` | `() => void` | Fetches the listings again from the network. |
| `config` | `Record<string, unknown>` | Display settings returned with the listings. |

Versions after 1.15.0 add these, so your list opens and counts listings as the feed does:

| Field | Type | Description |
|---|---|---|
| `onListingTap` | `(listing) => string` | Call it on every tap. It counts the tap and returns the URL to open. Some listings have no `url` of their own, so open this one. |
| `urlFor` | `(listing) => string` | The same URL, without counting a tap. |
| `onViewableItemsChanged`, `viewabilityConfig` | | Pass both to a `FlatList` of listings to count the cards that were seen. |
| `reportVisibility` | `(listing, visibleFraction) => void` | For other lists: how much of a card is on screen, 0 to 1. Report 0 when it leaves the screen, also when your app hides the list, for example while `loading`. |
| `cardLook` | `(listing) => { carLook, place }` | Pass `place` to `<SellwildListingCard place={...}>` to show where a local car is. |
| `uid` | `string \| null` | The random install ID the listings were loaded for. `null` until they load, and when your `storage` took over a second to give it. |
| `session` | `FeedSession \| null` | The loaded feed itself, for advanced use. |

They also take a second argument: `useSellwildListings(config, { storage: AsyncStorage })` keeps the install ID and the reader's place in the listings between app launches. `storage` is anything with `getItem` and `setItem`; without it both last until the app closes. See [Privacy](/guide/privacy#what-the-sdk-stores-on-the-device).

After 1.15.0 a load can set `listings` twice:

1. As soon as the listings are in, `loading` turns `false` and you can draw them.
2. When Sellwild has local listings turned on for your app, such as cars near the reader, `listings` changes once more, at most 2 seconds later, with those among the others.

The second list does not move a card the reader has seen. For that, the hook has to know what is on screen: pass `onViewableItemsChanged` and `viewabilityConfig` to your `FlatList`, or call `reportVisibility`. Every card you reported, and all the cards above it, keep their place. A `FlatList` reports a card once half of it is on screen, so one that only peeks in at the bottom may still move. If you report nothing, any card may move. Use `keyExtractor` with the listing's `id`, as below, so cards that stay are not drawn again.

The hook waits at most one second for `storage`, then loads without it. The install ID already stored is kept for the next load. The same limit holds for `geoState`, a second option that takes the reader's two-letter state or a function that returns it.

The hook loads again when you call `refresh`, and when a new `config` changes the listings URL, the partner code, your own `localizedListings` or the listing settings Sellwild manages. A new `slug` or `bhTag` needs no new load: the next tap uses it. Until the new listings arrive, the old ones stay on screen and their taps still count. A load that is replaced, or whose screen closes, before its listings arrive is cancelled.

```tsx
const feed = useSellwildListings(config, { storage: AsyncStorage });

<FlatList
  data={feed.listings}
  keyExtractor={(item) => item.id}
  onViewableItemsChanged={feed.onViewableItemsChanged}
  viewabilityConfig={feed.viewabilityConfig}
  renderItem={({ item }) => (
    <SellwildListingCard
      listing={item}
      config={config}
      place={feed.cardLook(item).place}
      onPress={(listing) => Linking.openURL(feed.onListingTap(listing))}
    />
  )}
/>
```

`<SellwildListingCard>` props: `listing` and `config` (required), `onPress?: (listing) => void`, `style?: ViewStyle`, and after 1.15.0 `place?: string`. The card does nothing on tap unless you pass `onPress`.

## Audience signals

Pass your own identity and location signals to the auction. See [Audience signals](/guide/audience-signals) for the fields and when to call them.

```tsx
import { setExternalUserIds, setGeo } from '@sellwild/react-native-sdk';

setExternalUserIds([{ source: 'example.com', uids: [{ id: 'abc123', atype: 1 }] }]);
setGeo({ country: 'USA', state: 'CA', zip: '94103' });
```

## Events

Impression callbacks fire when an ad creative renders; they are not billing or viewability counts. House-ad callbacks mean an unpaid Sellwild fill. When each callback fires on every platform: [Ad events](/guide/ad-events).

## TypeScript types

Every type is exported from `@sellwild/react-native-sdk`, including `SellwildConfig`, `SellwildListing`, `SellwildPhoto`, `SellwildUser`, `SellwildGeo`, `SellwildEid`, `AdSize`, `ConfigureOptions` and the props types (`SellwildFeedProps`, `SellwildBannerProps`, `SellwildListingCardProps`). Listing prices are numeric strings; `currencyToSymbol('USD')` returns `'$'`. Listing fields: [API reference](/guide/api-reference#sellwildlisting).

## Troubleshooting

**`Could not find com.sellwild:sdk:1.15.0`.** Add the Maven repository from [Install, Android](#android) to your root `android/build.gradle`.

**`was compiled with an incompatible version of Kotlin`.** Your app is on Kotlin 1.9. Add the Kotlin pin from [Install, Android](#android).

**`CocoaPods could not find compatible versions for pod "SellwildSDK"`.** Check that `ios/Podfile` has the three `:git`/`:tag` lines from [Install, iOS](#ios), with the same version as the npm package, and `platform :ios, '15.0'` or higher. Then run `pod install --repo-update`.

**"Sellwild native feed (or banner) not available" placeholder.** The native bridge isn't in your build. Run `pod install` and rebuild the app; a JavaScript reload isn't enough.

**Banner stays empty.** Check `zoneId` and the Google Mobile Ads app ID (see [Native setup](#native-setup)). Set `overrides: { debug: true }` and watch the Xcode console or `adb logcat`. An occasional `onError` for no fill is normal.

**The banner or feed reloads on every render.** Create the config once and keep it in state; see [Configure](#configure).

More: [Troubleshooting](/guide/troubleshooting). Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
