# API reference

The integration API of Sellwild SDK 1.15.0, by platform. What each callback means is in [Ad events](/guide/ad-events); sizing is in [Ad sizes and layout](/guide/ad-sizes).

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them. Public types and fields not listed here are for Sellwild's own use and can change without notice. Don't set them.

## configure

Call `configure` once at app start, before you show a feed or a banner. It downloads your app's settings from `https://widget.sellwild.com/app/{partnerCode}/{slug}.json`, starts the ad SDKs, and returns the `SellwildConfig` you pass to every view.

It never throws. From 1.15.0 it returns settings downloaded in the last 5 minutes without a new download. If the download fails, it uses the last copy saved on the device (React Native: from 1.15.0). With no saved copy, they return defaults with no ad placements, so no ads load until a later `configure` succeeds.

::: code-group

```swift [iOS]
public static func configure(
    partnerCode: String,
    slug: String,
    timeout: TimeInterval = 5.0,
    useCachedConfigFirst: Bool = false,
    overrides: ((inout SellwildConfig) -> Void)? = nil
) async -> SellwildConfig

// Example
let config = await SellwildSDK.configure(
    partnerCode: "YOUR_PARTNER_CODE",
    slug: "YOUR_APP_SLUG"
) { overrides in
    overrides.debug = true
}
```

```kotlin [Android]
suspend fun SellwildSDK.configure(
    partnerCode: String,
    slug: String,
    timeoutMs: Int = 5000,
    useCachedConfigFirst: Boolean = false,
    overrides: ((SellwildConfig) -> SellwildConfig)? = null,
): SellwildConfig

// Example, from a coroutine
val config = SellwildSDK.configure("YOUR_PARTNER_CODE", "YOUR_APP_SLUG") {
    it.copy(debug = BuildConfig.DEBUG)
}
```

```ts [React Native]
function configure(
  partnerCode: string,
  slug: string,
  options?: {
    timeout?: number              // ms, default 5000
    signal?: AbortSignal
    useCachedConfigFirst?: boolean  // 1.15.0 and later
    overrides?: Partial<SellwildConfig>
  },
): Promise<SellwildConfig>

// Example
import { configure } from '@sellwild/react-native-sdk'

const config = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG', {
  overrides: { debug: __DEV__ },
})
```

:::

| Parameter | Meaning |
|---|---|
| `partnerCode`, `slug` | The two strings Sellwild gives you. |
| `timeout` / `timeoutMs` | How long to wait for the download. Seconds on iOS, milliseconds on Android and React Native. |
| `useCachedConfigFirst` | Default `false`; React Native from 1.15.0. When `true` and settings are saved from an earlier download, `configure` returns them at once and downloads the current ones in the background. The download is saved and is what the next `configure` call returns, so a change Sellwild makes reaches your app one `configure` call later. With nothing saved yet, the call waits for the download. |
| `overrides` | Change the fields in the next section after the download. Your values win. |

`clearRemoteConfigCache()` makes the next `configure` download the settings again instead of reusing recent ones. On iOS and Android it is `SellwildSDK.clearRemoteConfigCache()`, from 1.15.0. Before 1.15.0, React Native kept the settings in memory until the app was closed.

## SellwildConfig

You read `SellwildConfig` from `configure` and pass it to views. Set only these fields, and only in `overrides`:

| Field | Type | What it does |
|---|---|---|
| `appBundleId` | String, optional | Android: your package name, for example `com.example.myapp`, sent with ad requests. Sellwild usually sets it for you. Not used on iOS, where ad requests carry the App Store ID from `appStoreUrl`, or your app's bundle ID. |
| `appStoreUrl` | String, optional | Your App Store or Google Play URL. On iOS, the numeric App Store ID in it identifies your app in ad requests and is used for SKAdNetwork. Sellwild usually sets it for you. |
| `geo` | `SellwildGeo`, optional | The user's location, if your app knows it. See [setGeo](#setgeo). |
| `debug` | Bool, default `false` | Turns on extra logging. See [Troubleshooting](/guide/troubleshooting#turn-on-debug-logging). Leave it off in release builds. |

On React Native, if Sellwild has set the bundle ID or store URL for the platform the app runs on, Sellwild's value is used instead of yours.

All other fields are set by Sellwild remotely. Don't change them in `overrides`.

## Feed

The feed is a scrolling list of marketplace listings with ad rows mixed in. Its ad placements come from your settings, so you don't pass zone IDs to it.

### iOS: SellwildFeedView (UIKit)

```swift
let feed = SellwildFeedView(config: config)
feed.delegate = self
view.addSubview(feed)   // add constraints
feed.load()
```

| Member | Description |
|---|---|
| `init(config: SellwildConfig)` | Creates the feed. |
| `delegate: SellwildFeedViewDelegate?` | Receives events (weak). |
| `load()` | Fetches listings and renders the feed. |
| `refresh()` | Fetches again. Pull-to-refresh calls it. |
| `update(config: SellwildConfig)` | Swaps the config without fetching. |
| `scrollEnabled: Bool` | Default `true`. Set `false` to embed the feed in your own scroll view. See [Ad sizes and layout](/guide/ad-sizes#feed-inside-a-scroll-view). |
| `contentHeight: CGFloat` | The rendered height in points. |
| `colorMode: SellwildColorMode` | 1.12.0 and later. `.unspecified` (default), `.system`, `.light` or `.dark`. Keeps the header text readable on light and dark screens. See [Dark mode](/guide/ios#dark-mode). |

`SellwildFeedViewDelegate` methods all have default implementations; add only the ones you need:

```swift
func sellwildFeed(_ feed: SellwildFeedView, didTapListing listing: SellwildListing) -> Bool
func sellwildFeed(_ feed: SellwildFeedView, didRecordAdImpressionForZoneId zoneId: String)
func sellwildFeed(_ feed: SellwildFeedView, didRecordHouseAdImpressionForZoneId zoneId: String)
func sellwildFeed(_ feed: SellwildFeedView, didRecordAdClickForZoneId zoneId: String)
func sellwildFeedDidLoad(_ feed: SellwildFeedView)
func sellwildFeed(_ feed: SellwildFeedView, didBecomeReadyWithListingCount count: Int)
func sellwildFeed(_ feed: SellwildFeedView, didFailWithError message: String)
func sellwildFeed(_ feed: SellwildFeedView, didChangeContentHeight height: CGFloat)
```

Return `true` from `didTapListing` to handle the tap yourself. Return `false` (the default) and the SDK opens the listing in `SFSafariViewController`.

### iOS: SellwildFeed (SwiftUI)

```swift
SellwildFeed(
    config: config,
    onListingTap: { listing in false },
    onAdImpression: { zoneId in },
    onAdClicked: { zoneId in },
    onLoad: { },
    onError: { message in }
)
```

All closures are optional, but the ones you pass must be in this order. The view calls `load()` for you. It has no house-ad, ready, content-height or scroll options; for those, wrap `SellwildFeedView` in your own `UIViewRepresentable`.

### Android: SellwildFeedView

```kotlin
val feed = SellwildFeedView(context).apply {
    listener = feedListener
    setup(config)
}
container.addView(feed)
feed.load()
```

| Member | Description |
|---|---|
| `SellwildFeedView(context)` | Creates the feed. Also inflatable from XML. |
| `setup(config: SellwildConfig)` | Attaches the config. Call before `load()`. |
| `load()` | Fetches listings and renders the feed. |
| `refresh()` | Fetches again. Pull-to-refresh calls it. |
| `destroy()` | Stops every ad row and releases the feed. Call from `onDestroy` or `onDestroyView`. The feed can't be reused afterwards. |
| `listener: SellwildFeedView.Listener?` | Receives events. |
| `scrollEnabled: Boolean` | Default `true`. Set `false` to embed the feed in your own scroll view. |
| `contentHeightDp: Int` | The rendered height in dp. |
| `colorMode: SellwildColorMode` | 1.12.0 and later. `UNSPECIFIED` (default), `SYSTEM`, `LIGHT` or `DARK`. Keeps the header text readable on light and dark screens. See [Dark mode](/guide/android#dark-mode). |

`SellwildFeedView.Listener` methods all have default implementations:

```kotlin
fun onListingTap(listing: SellwildListing): Boolean = false
fun onAdImpression(zoneId: String)
fun onHouseAdImpression(zoneId: String)
fun onAdClicked(zoneId: String)
fun onLoad()
fun onFeedReady(listingCount: Int)
fun onError(message: String)
fun onContentHeightChanged(feedView: SellwildFeedView, heightDp: Int)
```

Return `true` from `onListingTap` to handle the tap yourself. Return `false` and the SDK opens the listing in Custom Tabs.

### Android: SellwildFeed (Compose)

```kotlin
@Composable
fun SellwildFeed(
    config: SellwildConfig,
    modifier: Modifier = Modifier.fillMaxSize(),
    onListingTap: (SellwildListing) -> Boolean = { false },
    onAdImpression: (String) -> Unit = {},
    onAdClicked: (String) -> Unit = {},
    onLoad: () -> Unit = {},
    onError: (String) -> Unit = {},
)
```

The composable calls `setup` and `load` for you. For house-ad, ready or content-height events, host `SellwildFeedView` in an `AndroidView` instead.

### React Native: SellwildFeed

```tsx
<SellwildFeed
  config={config}
  onAdImpression={(zoneId) => {}}
  onError={(error) => {}}
/>
```

| Prop | Type | Description |
|---|---|---|
| `config` | `SellwildConfig` | Required. From `configure`. |
| `style` | `ViewStyle` | The feed fills its container by default. |
| `scrollEnabled` | `boolean` | Default `true`. Set `false` inside a `ScrollView`; the feed then sizes itself to its content. |
| `consumeListingTaps` | `boolean` | Default `false`, so the SDK opens tapped listings. Set `true` to handle navigation yourself in `onListingTap`. |
| `onListingTap` | `(listing) => void` | A listing was tapped. The return value is ignored; use `consumeListingTaps`. The listing carries `id`, `title`, `url`, `price`, `currency`, `remoteUrl` and `photoUrl` when present. |
| `onLoad` | `() => void` | The listings fetch finished, even if it returned no listings. |
| `onFeedReady` | `(listingCount: number) => void` | Listings are bound; `0` means an empty feed. After 1.15.0, the count leaves out local car and sports listings, which can join the feed a moment later. |
| `onAdImpression` | `(zoneId: string) => void` | An ad row rendered a creative. |
| `onHouseAdImpression` | `(zoneId: string) => void` | An ad row showed a house ad. |
| `onAdClicked` | `(zoneId: string) => void` | An ad row was tapped. |
| `onContentSizeChange` | `(e: { width?: number; height: number }) => void` | The content height changed. |
| `onError` | `(error: Error) => void` | The listings fetch failed, or another feed error. |

## Banner

A single ad slot. Every banner needs the `zoneId` Sellwild gives you for that slot (see [Before you start](/guide/before-you-start)). The parameter is optional in the native signatures, but without it the banner requests no ad and reports a failure at once.

### iOS: SellwildAdView (UIKit)

```swift
let banner = SellwildAdView(config: config, adSize: .mrec300x250, zoneId: "YOUR_ZONE_ID")
banner.delegate = self
container.addSubview(banner)   // add constraints, see Ad sizes and layout
banner.load()
```

| Member | Description |
|---|---|
| `init(config: SellwildConfig, adSize: AdSize, zoneId: String? = nil)` | Creates the banner. Pass your zone ID. |
| `delegate: SellwildAdViewDelegate?` | Receives events (weak). |
| `load()` | Requests an ad. Each call starts a new request. |
| `pause()` | Stops refresh. The ad on screen stays. |
| `resume()` | Restarts refresh after `pause()`. |

The banner pauses by itself when it leaves the window and resumes when it comes back. There is no `destroy()`; release the view and it cleans up.

`SellwildAdViewDelegate` is an `@objc` protocol; every method is optional:

```swift
@objc optional func sellwildAdViewDidLoad(_ adView: SellwildAdView)
@objc optional func sellwildAdView(_ adView: SellwildAdView, didReceiveImpressionForZoneId zoneId: String)
@objc optional func sellwildAdViewDidRecordClick(_ adView: SellwildAdView)
@objc optional func sellwildAdView(_ adView: SellwildAdView, didFailWithError error: Error)
@objc optional func sellwildAdView(_ adView: SellwildAdView, didRenderWithSize size: CGSize)
@objc optional func sellwildAdView(_ adView: SellwildAdView, didRecordHouseImpressionForZoneId zoneId: String)
@objc optional func sellwildAdView(_ adView: SellwildAdView, didBlockAdForZoneId zoneId: String)
```

### iOS: SellwildAdBanner (SwiftUI)

```swift
SellwildAdBanner(
    config: config,
    adSize: .mrec300x250,
    zoneId: "YOUR_ZONE_ID",
    onImpression: { },
    onError: { error in }
)
.frame(width: 300, height: 250)
```

The view calls `load()` for you. It has only these two callbacks; for the others, wrap `SellwildAdView` in your own `UIViewRepresentable`.

### Android: SellwildAdView

```kotlin
val banner = SellwildAdView(context).apply {
    listener = bannerListener
    setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
}
container.addView(banner)
banner.load()
```

| Member | Description |
|---|---|
| `SellwildAdView(context)` | Creates the banner. Also inflatable from XML. |
| `setup(config: SellwildConfig, adSize: AdSize, zoneId: String? = null)` | Call before `load()`. Pass your zone ID. |
| `load()` | Requests an ad. |
| `pause()` | Stops refresh. Call from `onPause`. |
| `resume()` | Restarts refresh. Call from `onResume`. |
| `updateConfig(config)` | Replaces the config of a banner that is already set up, without asking for a new ad. The new settings apply from its next request. For another zone or size, call `setup` and `load` again. |
| `destroy()` | Releases the ad. Call from `onDestroy`. Don't use the view afterwards. |
| `listener: SellwildAdView.Listener?` | Receives events. |

The banner also pauses when it is detached from the window and resumes when it is attached again.

`SellwildAdView.Listener` methods all have default implementations:

```kotlin
fun onAdLoaded(adView: SellwildAdView)
fun onAdImpression(adView: SellwildAdView, zoneId: String)
fun onAdClicked(adView: SellwildAdView)
fun onAdFailed(adView: SellwildAdView, message: String)
fun onAdResize(adView: SellwildAdView, width: Int, height: Int)   // dp
fun onHouseAdImpression(adView: SellwildAdView, zoneId: String)
fun onAdBlocked(adView: SellwildAdView, zoneId: String)
```

### Android: banners in Compose

There is no banner composable. Host `SellwildAdView` in an `AndroidView`:

```kotlin
AndroidView(
    factory = { ctx ->
        SellwildAdView(ctx).apply {
            setup(config, AdSize.BANNER_320x50, zoneId = "YOUR_ZONE_ID")
            load()
        }
    },
    onRelease = { it.destroy() },
)
```

### React Native: SellwildBanner

```tsx
<SellwildBanner
  config={config}
  size="300x250"
  zoneId="YOUR_ZONE_ID"
  onImpression={() => {}}
  onError={(error) => {}}
/>
```

| Prop | Type | Description |
|---|---|---|
| `config` | `SellwildConfig` | Required. From `configure`. |
| `size` | `AdSize` | Required. One of the five [sizes](#adsize). |
| `zoneId` | `string \| number` | Required. Your zone ID. |
| `style` | `ViewStyle` | Extra style for the slot. The SDK sets its width and height. |
| `onImpression` | `() => void` | A creative rendered. |
| `onHouseImpression` | `(zoneId: string) => void` | A house ad showed. |
| `onClick` | `() => void` | The ad was tapped. |
| `onError` | `(error: Error) => void` | No ad, or an error. |
| `onBlocked` | `(zoneId: string) => void` | A creative was blocked and replaced. |

The banner loads when it mounts, resizes itself to the ad that renders, and is released when it unmounts.

## AdSize

The five sizes and their names on each platform are in [Ad sizes and layout](/guide/ad-sizes#the-five-sizes). The React Native `AdSize` type also lists `'1x1'`; it is not supported, so don't use it.

## setExternalUserIds

Passes identity IDs your app already holds (for example from an identity provider) to the auction. Call it after `configure`, on every launch: IDs are not saved. Pass an empty list to clear them, for example at logout. See [Audience signals](/guide/audience-signals).

::: code-group

```swift [iOS]
SellwildPrebidMobile.setExternalUserIds(_ eids: [SellwildEid])

public struct SellwildEid {
    public init(source: String, uids: [SellwildEidUID])
}
public struct SellwildEidUID {
    public init(id: String, atype: Int, ext: [String: Any]? = nil)
}
```

```kotlin [Android]
SellwildPrebidMobile.setExternalUserIds(eids: List<SellwildEid>)

data class SellwildEid(val source: String, val uids: List<SellwildEidUid>)
data class SellwildEidUid(val id: String, val atype: Int, val ext: Map<String, Any>? = null)
```

```ts [React Native]
import { setExternalUserIds } from '@sellwild/react-native-sdk'

setExternalUserIds(eids: SellwildEid[]): void

interface SellwildEid { source: string; uids: SellwildEidUid[] }
interface SellwildEidUid { id: string; atype: number; ext?: Record<string, unknown> }
```

:::

| Field | Meaning |
|---|---|
| `source` | The ID provider's domain. |
| `id` | The ID value. |
| `atype` | OpenRTB agent type: `1` cookie or web ID, `2` in-app device ID, `3` person-based ID. |
| `ext` | Optional provider-specific fields. |

## setGeo

Sets the user's location for later ad requests. Use it when the location becomes known or changes after `configure`; for a value you know at start, set `geo` in `overrides`. Pass `nil`/`null` to clear. See [Audience signals](/guide/audience-signals).

::: code-group

```swift [iOS]
SellwildPrebidMobile.setGeo(_ geo: SellwildGeo?)

SellwildPrebidMobile.setGeo(SellwildGeo(state: "NY", zip: "10001"))
```

```kotlin [Android]
SellwildPrebidMobile.setGeo(geo: SellwildGeo?)

SellwildPrebidMobile.setGeo(SellwildGeo(state = "NY", zip = "10001"))
```

```ts [React Native]
import { setGeo } from '@sellwild/react-native-sdk'

setGeo(geo: SellwildGeo | null): void

setGeo({ state: 'NY', zip: '10001' })
```

:::

`SellwildGeo` fields are all optional. Only the ones you set are sent.

| Field | Type | Meaning |
|---|---|---|
| `country` | String | ISO 3166-1 alpha-3 code, for example `USA`. |
| `state` | String | State or region, for example `NY`. |
| `city` | String | City. |
| `zip` | String | Postal code. |
| `metro` | String | Metro (DMA) code. |
| `lat`, `lon` | Double | Latitude and longitude. |
| `type` | Int | Where the location came from: `1` GPS or location services, `2` IP address, `3` entered by the user. |

On iOS and Android you can read the current value back from `SellwildGeoStore.current`.

## Listings data

Use these to show marketplace listings in your own UI instead of the feed.

### iOS: SellwildAPIClient

```swift
// async
let response = try await SellwildAPIClient.shared.fetchListings(config: config)

// completion handler
SellwildAPIClient.shared.fetchListings(config: config) { result in
    if case .success(let response) = result { print(response.listings.count) }
}
```

| Member | Description |
|---|---|
| `SellwildAPIClient.shared` | Shared client. |
| `fetchListings(config:) async throws -> SellwildListingsResponse` | Fetches the listings for your app. |
| `fetchListings(config:completion:)` | The same, with a `Result<SellwildListingsResponse, Error>` completion. |
| `clearCache()` | Responses are cached in memory per URL; clear before fetching to get fresh data. |

### Android: SellwildAPIClient

```kotlin
val client = SellwildAPIClient(context)
client.fetchListings(config)               // suspend; returns Result<SellwildListingsResponse>
    .onSuccess { response -> show(response.listings) }
    .onFailure { error -> }
client.clearCache()
```

### React Native: useSellwildListings and SellwildListingCard

```tsx
import { Linking } from 'react-native'
import { useSellwildListings, SellwildListingCard } from '@sellwild/react-native-sdk'

function Listings({ config }) {
  const { listings, loading, error, refresh, onListingTap } = useSellwildListings(config)
  return listings.map((listing) => (
    <SellwildListingCard
      key={listing.id}
      listing={listing}
      config={config}
      onPress={(l) => Linking.openURL(onListingTap(l))}
    />
  ))
}
```

`useSellwildListings(config)` returns `{ listings, loading, error, refresh, config }`. `refresh()` fetches again.

Versions after 1.15.0 also return `onListingTap`, `urlFor`, `reportVisibility`, `onViewableItemsChanged`, `viewabilityConfig`, `cardLook`, `uid` and `session`, and take a second argument, `{ storage, geoState }`. They can set `listings` twice in a load: the main listings at once, then the same list with local listings among them. `uid` is `null` until the listings load, or when your `storage` is slow. See [Your own listings layout](/guide/react-native#your-own-listings-layout).

`SellwildListingCard` props: `listing` and `config` (required), `onPress(listing)` and `style` (optional), and `place` (optional, after 1.15.0). The card does nothing on tap unless you pass `onPress`.

### SellwildListingsResponse

| Field | Type |
|---|---|
| `listings` | Array of `SellwildListing` |

### SellwildListing

Most fields are optional and may be empty.

| Field | Type | Notes |
|---|---|---|
| `id` | String | |
| `title` | String | |
| `text` | String | Description. |
| `price`, `strikePrice` | String | Number as text. `strikePrice` is the earlier price, if any. |
| `currency` | String | ISO 4217 code, for example `USD`. |
| `photos` | Array of `SellwildPhoto` | Each has `url`, `thumbUrl` and an optional `background` colour. |
| `url` | String | Link to the listing. |
| `remoteUrl` (iOS, Android), `remote_url` (React Native, after 1.15.0) | String | Off-site link for some listings that have no `url`. |
| `locationText` | String | After 1.15.0. A place such as `Austin, TX`, on local car listings. |
| `user` | `SellwildUser` | The seller. |
| `distance` | Double | Distance from the user, when listings are sorted by location. |
| `status`, `createdDate`, `categoryId` | String | |
| `has_photo` (iOS, React Native), `hasPhoto` (Android) | Bool | |
| `shippable` | Bool on iOS, String on Android and React Native | |

Helpers on iOS and Android:

| Helper | Description |
|---|---|
| `displayPrice` | The price as a whole-number string, or `nil`/`null` when it is zero or not a number. |
| `primaryPhoto` (iOS), `primaryPhotoUrl` (Android) | The first photo, or its URL. |
| `tapURL(partnerCode:bhTag:)` (iOS), `tapUrl(partnerCode, bhTag)` (Android) | A link that opens the listing. Pass `config.partnerCode` and `config.bhTag`. |
| `tapURL(partnerCode:bhTag:linkRules:)` (iOS), `tapUrl(partnerCode, bhTag, remoteJson = …)` (Android) | After 1.15.0. The same, with the link rules Sellwild sets for your app, as the feed's own taps use. Pass `config.linkRules` on iOS and `config.remoteJson` on Android. |
| `SellwildFeedView.urlFor(listing)` (Android) | After 1.15.0. The exact link for the feed on screen, or `null` when the listing has none. |

### SellwildUser

| Field | Type | Notes |
|---|---|---|
| `id` | String | |
| `firstName` | String | |
| `lastName` | String | Only the initial is provided. |
| `trustLevel` | String | |

## Lifecycle

| | iOS | Android | React Native |
|---|---|---|---|
| Banner | `pause()`, `resume()`. Pauses itself when it leaves the window. Released with the view. | `pause()` in `onPause`, `resume()` in `onResume`, `destroy()` in `onDestroy`. Also pauses when detached. | Automatic: loads on mount, released on unmount. |
| Feed | `load()`, `refresh()`. Released with the view. | `load()`, `refresh()`, `destroy()` in `onDestroy` or `onDestroyView`. | Automatic. |

Banners may refresh on a schedule Sellwild sets. Refresh stops while a banner is paused or off screen, or while your app is in the background (Android: from 1.12.1).
