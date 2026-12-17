# API Reference

Per-platform reference for all public classes, methods, delegates, and types in the Sellwild SDK.

---

## Table of Contents

1. [iOS (Swift)](#ios-swift)
2. [Android (Kotlin)](#android-kotlin)
3. [React Native (TypeScript)](#react-native-typescript)
4. [Core Types](#core-types)

---

## iOS (Swift)

### SellwildConfig

Primary configuration struct. All ad views and feeds read from this object.

```swift
public struct SellwildConfig: Codable {
    // Required
    public var partnerCode: String

    // App identity
    public var appBundleId: String?
    public var appStoreUrl: String?

    // Prebid Server
    public var prebidServer: PrebidServerConfig?

    // GrowthCode Signal Resolve (identity) — local overrides; each set field
    // wins over the matching remote GROWTHCODE_* key. See GrowthCode below.
    public var growthCode: SellwildGrowthCodeConfig?

    // Ad refresh
    public var adRefreshMax: Int                 // default: 0
    public var adRefreshMaxMobile: Int           // default: 0
    public var adRefreshInterval: TimeInterval   // default: 30.0
    public var maxFailedAuctions: Int            // default: 3

    // Privacy
    public var gppEnabled: Bool                  // default: false
    public var tcfVersion: Int                   // default: 0

    // Debug
    public var debug: Bool                       // default: false
}
```

**Initializer:**

```swift
public init(partnerCode: String)
```

For the complete list of fields, see [Configuration Reference](/guide/configuration).

---

### SellwildAdView (UIKit)

A `UIView` subclass that renders a single banner ad. As of 1.3.0, it hosts a native `AdManagerBannerView` and runs a Prebid Mobile auction in-process. There is no `WKWebView` in the ad path.

**Initializer:**

```swift
public init(config: SellwildConfig, adSize: AdSize, zoneId: String? = nil)
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `config` | `SellwildConfig` | SDK configuration. |
| `adSize` | `AdSize` | Ad dimensions (e.g., `.mrec300x250`). |
| `zoneId` | `String?` | Optional zone identifier for the ad slot. |

**Properties:**

| Property | Type | Description |
|----------|------|-------------|
| `delegate` | `SellwildAdViewDelegate?` | Delegate for ad lifecycle callbacks. |
| `houseFallbackListing` | `SellwildListing?` | House-ad fallback listing for the backdrop. Used in the feed for MREC (300×250) slots only; `SellwildFeedView` sets it automatically. Public, but external callers rarely need it. |

**Methods:**

| Method | Description |
|--------|-------------|
| `load()` | Start or reload the ad auction. Call after the view is in the view hierarchy. |
| `pause()` | Stop the refresh timer and pause the underlying `AdManagerBannerView`. Call in `viewDidDisappear`. |
| `resume()` | Resume the underlying `AdManagerBannerView` and refresh timer. |

**Lifecycle notes:**
- The view hosts a single `AdManagerBannerView` internally. Do not add subviews or modify its frame directly.
- In `deinit`, the view invalidates its refresh timer and tears down the GMA banner to break retain cycles.

---

### SellwildAdViewDelegate

```swift
@objc public protocol SellwildAdViewDelegate: AnyObject {
    @objc optional func sellwildAdViewDidLoad(_ adView: SellwildAdView)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didReceiveImpressionForZoneId zoneId: String)
    @objc optional func sellwildAdViewDidRecordClick(_ adView: SellwildAdView)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didFailWithError error: Error)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didRecordHouseImpressionForZoneId zoneId: String)
    @objc optional func sellwildAdView(_ adView: SellwildAdView,
                                       didBlockAdForZoneId zoneId: String)
}
```

| Callback | When It Fires |
|----------|---------------|
| `sellwildAdViewDidLoad(_:)` | Creative has been loaded into the underlying `AdManagerBannerView`. |
| `sellwildAdView(_:didReceiveImpressionForZoneId:)` | A viewable impression has been recorded (MRC standard). |
| `sellwildAdViewDidRecordClick(_:)` | The user tapped the ad creative. |
| `sellwildAdView(_:didFailWithError:)` | The auction returned no fill, or an error occurred during rendering. |
| `sellwildAdView(_:didRecordHouseImpressionForZoneId:)` | A house ad backfilled an empty slot (a no-fill). **Not** a paid impression — report it separately. See [House ads](/guide/ios#house-ads). |
| `sellwildAdView(_:didBlockAdForZoneId:)` | Boltive blocked the rendered creative (only with `MOBILE_BOLTIVE_ENABLED` on). The SDK already shows the house ad and re-auctions within the refresh cap. See [Boltive](/guide/prebid-server#boltive-ad-quality-blocking). |

All callbacks are dispatched on the main thread. All methods are optional (`@objc optional`).

---

### SellwildAdBanner (SwiftUI)

A `UIViewRepresentable` wrapper around `SellwildAdView` for use in SwiftUI. Requires iOS 14+.

```swift
SellwildAdBanner(
    config: config,
    adSize: .mrec300x250,
    zoneId: nil,
    onImpression: { /* ... */ },
    onError: { error in /* ... */ }
)
.frame(width: 300, height: 250)
```

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `config` | `SellwildConfig` | Yes | SDK configuration. |
| `adSize` | `AdSize` | Yes | Ad dimensions. |
| `zoneId` | `String?` | No | Optional zone identifier. |
| `onImpression` | `(() -> Void)?` | No | Impression callback. |
| `onError` | `((Error) -> Void)?` | No | Error callback. |

The view calls `load()` automatically when it appears. Refresh timers are managed internally.

---

### Marketplace feed

`SellwildWidgetView`, `SellwildWidgetViewDelegate`, and the SwiftUI `SellwildWidget` have been removed. Use the native feed instead: `SellwildFeedView` (UIKit) or `SellwildFeed` (SwiftUI). See [Native Marketplace Feed](/guide/ios#native-marketplace-feed-1-3-5).

---

### SellwildAPIClient

Singleton HTTP client for fetching marketplace listing data.

```swift
// Singleton access
SellwildAPIClient.shared

// Callback-based (iOS 13+)
SellwildAPIClient.shared.fetchListings(config: config) { result in
    switch result {
    case .success(let response):
        // response.listings: [SellwildListing]
    case .failure(let error):
        // handle error
    }
}

// Async/await (iOS 15+)
let response = try await SellwildAPIClient.shared.fetchListings(config: config)

// Clear cached responses
SellwildAPIClient.shared.clearCache()
```

| Method | Return Type | Description |
|--------|-------------|-------------|
| `fetchListings(config:completion:)` | `Result<SellwildListingsResponse, Error>` | Fetch listings with completion handler. |
| `fetchListings(config:)` (async) | `SellwildListingsResponse` | Fetch listings with async/await. Throws on error. |
| `clearCache()` | `Void` | Clear the internal response cache. |

Responses are cached by URL. Subsequent calls with the same config return the cached result. Call `clearCache()` before re-fetching for fresh data.

---

### SellwildPrebidMobile.setExternalUserIds(_:) — External User IDs (eids)

```swift
static func setExternalUserIds(_ eids: [SellwildEid])
```

Sets authenticated universal IDs (UID2, ID5, LiveRamp RampID, …) as OpenRTB `user.ext.eids`. Build `SellwildEid(source:uids:)` from `SellwildEidUID(id:atype:ext:)`. Set once per session; not persisted across app restarts; pass `[]` to clear.

See **[External User IDs (eids)](./prebid-server.md#external-user-ids-eids)** for full wiring and server-side eid permissions.

### SellwildGrowthCodeConfig — GrowthCode Signal Resolve (identity)

```swift
public struct SellwildGrowthCodeConfig: Codable {
    public var enabled: Bool?      // wins over remote GROWTHCODE_ENABLED
    public var partnerId: String?  // the `pid`; required for the sync to run
    public var endpoint: String?   // default: GrowthCode hosted endpoint
    public var syncUrl: String?    // publisher domain sent as `u`/`h`
    public var sendMaid: Bool?     // default true; false = skip signal-less calls
    public var ttlHours: Int?      // default 48; min hours between billed syncs
}
```

Optional local overrides for the SDK-resolved GrowthCode identity. Each set field wins over the corresponding remote `GROWTHCODE_*` key; otherwise the remote value (or a default) applies. When enabled, the SDK syncs with GrowthCode, persists the GCID, and merges GrowthCode eids into the auction — your `setExternalUserIds` eids win on a source conflict. Same type name on Android (`SellwildGrowthCodeConfig`); React Native passes a `growthCode` object on the config prop. See **[GrowthCode Signal Resolve](./prebid-server.md#growthcode-signal-resolve)**.

## Android (Kotlin)

### SellwildConfig

Data class for SDK configuration.

```kotlin
data class SellwildConfig(
    val partnerCode: String,
    val appBundleId: String? = null,
    val appStoreUrl: String? = null,
    val prebidServer: PrebidServerConfig? = null,
    val growthCode: SellwildGrowthCodeConfig? = null,  // GrowthCode identity overrides
    val adRefreshMax: Int = 0,
    val adRefreshMaxMobile: Int = 0,
    val adRefreshIntervalMs: Long = 30_000L,
    val maxFailedAuctions: Int = 3,
    val gppEnabled: Boolean = false,
    val tcfVersion: Int = 0,
    val debug: Boolean = false,
    // ... additional fields
)
```

For the complete list of fields, see [Configuration Reference](/guide/configuration).

---

### SellwildAdView

A `FrameLayout` subclass that renders a single ad unit.

**Constructor:**

```kotlin
SellwildAdView(context: Context)
```

**Setup:**

```kotlin
adView.setup(config: SellwildConfig, adSize: AdSize, zoneId: String? = null)
```

**Properties:**

| Property | Type | Description |
|----------|------|-------------|
| `listener` | `SellwildAdView.Listener?` | Listener for ad lifecycle callbacks. |
| `houseFallbackListing` | `SellwildListing?` | House-ad fallback listing for the backdrop (`var`). Used in the feed for MREC (300×250) slots only; `SellwildFeedView` sets it automatically. Public, but external callers rarely need it. |

**Methods:**

| Method | Description |
|--------|-------------|
| `setup(config, adSize, zoneId?)` | Configure the ad view. Must be called before `load()`. |
| `load()` | Start or reload the ad auction. |
| `pause()` | Pause the underlying `AdManagerAdView` and stop refresh timer. Call in `onPause()`. |
| `resume()` | Resume the underlying `AdManagerAdView`. Call in `onResume()`. |
| `destroy()` | Release the underlying `AdManagerAdView`. Call in `onDestroy()`. The instance must not be used after this call. |

---

### SellwildAdView.Listener

```kotlin
interface Listener {
    fun onAdLoaded(adView: SellwildAdView) {}
    fun onAdImpression(adView: SellwildAdView, zoneId: String) {}
    fun onAdClicked(adView: SellwildAdView) {}
    fun onAdFailed(adView: SellwildAdView, message: String) {}
    fun onHouseAdImpression(adView: SellwildAdView, zoneId: String) {}
    fun onAdBlocked(adView: SellwildAdView, zoneId: String) {}
}
```

| Callback | When It Fires |
|----------|---------------|
| `onAdLoaded(adView)` | Creative loaded into the underlying `AdManagerAdView`. |
| `onAdImpression(adView, zoneId)` | Viewable impression recorded. |
| `onAdClicked(adView)` | User tapped the ad. |
| `onAdFailed(adView, message)` | No fill or render error. |
| `onHouseAdImpression(adView, zoneId)` | A house ad backfilled an empty slot (a no-fill). **Not** a paid impression — report it separately. See [House ads](/guide/android#house-ads). |
| `onAdBlocked(adView, zoneId)` | Boltive blocked the rendered creative (only with `MOBILE_BOLTIVE_ENABLED` on). The SDK already shows the house ad and re-auctions within the refresh cap. See [Boltive](/guide/prebid-server#boltive-ad-quality-blocking). |

All callbacks are dispatched on the main thread. All methods have default (empty) implementations -- override only what you need.

---

### Marketplace feed

`SellwildWidgetView` and its `Listener` have been removed. Use `SellwildFeedView` instead. See [Native Marketplace Feed](/guide/android#native-marketplace-feed-1-3-5).

---

### SellwildAPIClient

Singleton HTTP client using Kotlin coroutines.

```kotlin
val client = SellwildAPIClient.getInstance(context)

// Suspend function -- call from a coroutine scope
val result: Result<SellwildListingsResponse> = client.fetchListings(config)

result.onSuccess { response ->
    // response.listings: List<SellwildListing>
}
result.onFailure { error ->
    // handle error
}

// Clear cache
client.clearCache()
```

| Method | Return Type | Description |
|--------|-------------|-------------|
| `fetchListings(config)` | `Result<SellwildListingsResponse>` | Suspend function. Switches to `Dispatchers.IO` internally. |
| `clearCache()` | `Unit` | Clear the response cache. |

---

### SellwildPrebidMobile.setExternalUserIds — External User IDs (eids)

```kotlin
fun setExternalUserIds(eids: List<SellwildEid>)
```

Sets authenticated universal IDs (UID2, ID5, LiveRamp RampID, …) as OpenRTB `user.ext.eids`. Build `SellwildEid(source, uids)` from `SellwildEidUid(id, atype, ext?)`. Set once per session; not persisted across app restarts; pass `emptyList()` to clear.

See **[External User IDs (eids)](./prebid-server.md#external-user-ids-eids)** for full wiring and server-side eid permissions.

For SDK-resolved identity via `SellwildGrowthCodeConfig` (`config.growthCode`), see **[GrowthCode Signal Resolve](./prebid-server.md#growthcode-signal-resolve)** — its eids merge with these, and these win on a source conflict.

## React Native (TypeScript)

### SellwildBanner

Native banner component. Bridges to `SellwildAdView` on iOS and Android (Prebid Mobile + Google Mobile Ads). No WebView is involved in the ad path.

```tsx
import { SellwildBanner, buildConfig } from '@sellwild/react-native-sdk';

<SellwildBanner
  config={buildConfig({ partnerCode: 'acme' })}
  size="300x250"
  zoneId={12345}
  onImpression={() => {}}
  onError={(error) => {}}
  style={{ alignSelf: 'center' }}
/>
```

| Prop | Type | Required | Description |
|------|------|----------|-------------|
| `config` | `SellwildConfig` | Yes | Full config (call `buildConfig()` first). |
| `size` | `AdSize` | Yes | Ad dimensions string: `"320x50"`, `"300x250"`, `"728x90"`, `"160x600"`, `"300x600"`, `"1x1"`. |
| `zoneId` | `number` | No | Ad zone identifier. |
| `onImpression` | `() => void` | No | Impression callback. |
| `onError` | `(error: Error) => void` | No | Error callback. |
| `style` | `ViewStyle` | No | React Native style object. |

---

### SellwildFeed

`<SellwildWidget>` and `SellwildWidgetProps` have been removed. Use `<SellwildFeed>`, the native all-in-one feed. See [Native Feed](/guide/react-native#native-feed-1-3-5) and the [migration guide](/guide/migration-widget-to-feed).

---

### SellwildListingCard

Native listing card component for custom listing layouts.

```tsx
import { SellwildListingCard } from '@sellwild/react-native-sdk';

<SellwildListingCard
  listing={listing}
  config={config}
  onPress={(listing) => {}}
  style={{ flex: 1 }}
/>
```

| Prop | Type | Required | Description |
|------|------|----------|-------------|
| `listing` | `SellwildListing` | Yes | Listing data to render. |
| `config` | `SellwildConfig` | Yes | Used for styling (colors, fonts). |
| `onPress` | `(listing: SellwildListing) => void` | No | Tap callback. |
| `style` | `ViewStyle` | No | React Native style object. |
| `place` | `string \| null` | No | A local car's place, shown on the price line (`useSellwildListings` `cardLook(listing).place`). |

---

### useSellwildListings

React hook for the listings feed, with the web widget's listings, links and events.

```ts
import { useSellwildListings } from '@sellwild/react-native-sdk';

function ListingsScreen() {
  const { listings, loading, error, refresh, onListingTap, reportVisibility } =
    useSellwildListings(config, { storage: AsyncStorage });
  // ...
}
```

**Options:** `storage` (AsyncStorage or any `getItem` / `setItem`; keeps the reader id and slice place), `geoState` (the reader's state, when the app knows it).

**Return type:**

```ts
interface UseSellwildListingsResult {
  listings: SellwildListing[];     // The feed, as the web widget shows it
  config: Record<string, unknown>; // The feed file's own config
  loading: boolean;                // True during a load or refresh
  error: Error | null;             // Set when the feed could not be read
  refresh: () => void;             // Load the feed again
  onListingTap: (listing: SellwildListing) => string; // Sends the click; returns the URL to open
  urlFor: (listing: SellwildListing) => string;       // The URL, without a click
  reportVisibility: (listing: SellwildListing | string, visibleFraction: number) => void;
  onViewableItemsChanged: (info) => void;              // For a FlatList of listings
  viewabilityConfig: { itemVisiblePercentThreshold: number };
  cardLook: (listing: SellwildListing) => { carLook: boolean; place: string | null };
  uid: string | null;              // The reader id the feed used
}
```

See [React Native: useSellwildListings](/guide/react-native#usesellwildlistings-hook-api) for what each does.

---

### loadSellwildFeed (core)

The same feed for any JS app on `@sellwild/sdk-core`. Never rejects.

```ts
import { loadSellwildFeed } from '@sellwild/sdk-core';

const feed = await loadSellwildFeed(config, { storage });
if (feed.ok) {
  render(feed.listings);
  const url = feed.session.tap(listing);              // click event + the URL to open
  feed.session.reportVisibility(listing, 0.8);        // 50% for 1 s = viewable, once per load
  feed.session.tick();                                // on a timer while feed.session.viewability.pending()
  feed.session.setForeground(false);                  // app to background: sends feedView once
}
```

**Options:** `storage`, `geoState`, `sink` (where events go; default the SDK events queue), `fetcher`, `client` (`clientFailure` client name, default `rn`).

---

### buildConfig

Utility function that applies default values to a partial configuration object.

```ts
import { buildConfig, type SellwildConfig, type PartialSellwildConfig } from '@sellwild/react-native-sdk';

const config: SellwildConfig = buildConfig({
  partnerCode: 'acme',
});
```

`SellwildBanner` requires a full `SellwildConfig`. Call `buildConfig()` first.

---

### configure

**The first-class entry point.** Fetches partner config from the Sellwild CDN and returns a fully-built `SellwildConfig`. Two strings — `partnerCode` and `slug` — and the SDK is ready.

```ts
import { configure } from '@sellwild/react-native-sdk';

const config = await configure('acme', 'acme-acme');
```

The remote config is fetched from `https://widget.sellwild.com/app/{partnerCode}/{slug}.json`. Merge order:

1. SDK defaults
2. Remote CDN config (overrides defaults)
3. Optional `overrides` callback (overrides everything)

**Failure handling.** If the fetch fails (network error, timeout, non-2xx), `configure()` returns a `SellwildConfig` with `partnerCode` set and defaults. It never throws. The defaults contain no ad zones, so no ads load until a later `configure()` succeeds. The native iOS and Android SDKs first fall back to the last config saved on the device, unless the CDN answers 403, 404 or 410, which means the config was removed and the saved copy is deleted; the JavaScript `configure()` does not keep one.

**Options:**

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `timeout` | `number` | `5000` | Request timeout in milliseconds. |
| `baseUrl` | `string` | `https://widget.sellwild.com` | Override the CDN base URL. |
| `signal` | `AbortSignal` | — | Optional abort signal to cancel the fetch. |
| `overrides` | `PartialSellwildConfig` | — | App-controlled values that win over CDN values. |

```ts
const config = await configure('acme', 'acme-acme', {
  timeout: 1500,
  overrides: { debug: __DEV__ },
});
```

Results are cached in-memory per `(partnerCode, slug)` for the lifetime of the process. Call `clearRemoteConfigCache()` to force a re-fetch.

**Platform parity.** Native consumers get the same surface via `SellwildSDK.configure(partnerCode:slug:)` (iOS) and `SellwildSDK.configure(partnerCode, slug)` (Android).

---

### buildConfigWithRemote (deprecated)

Async helper that merges remote config onto a static base config. Superseded by [`configure()`](#configure) in 1.2.0; kept for backward compatibility.

```ts
import { buildConfigWithRemote } from '@sellwild/react-native-sdk';

const config = await buildConfigWithRemote(
  { partnerCode: 'acme' },
  'acme-acme',
);
```

---

### currencyToSymbol

```ts
import { currencyToSymbol } from '@sellwild/react-native-sdk';

currencyToSymbol('USD'); // '$'
currencyToSymbol('EUR'); // '\u20ac'
currencyToSymbol('GBP'); // '\u00a3'
```

---

## Geo & debug flags (all platforms)

### `SellwildGeo`

Partner-supplied location, emitted as OpenRTB `device.geo` on native Prebid
auctions and stored in `SellwildGeoStore` for non-ad consumers. All fields
optional; `state` maps to OpenRTB `region`.

| field | type | OpenRTB |
|---|---|---|
| `country` | string | `geo.country` (ISO-3, e.g. `USA`) |
| `state` | string | `geo.region` |
| `city` | string | `geo.city` |
| `zip` | string | `geo.zip` |
| `metro` | string | `geo.metro` |
| `lat` / `lon` | number | `geo.lat` / `geo.lon` |
| `type` | int | `geo.type` (1 = GPS, 2 = IP, 3 = user) |

### Setting geo

- **Configure time** — set `config.geo` (iOS `SellwildConfig.geo`, Android
  `SellwildConfig(geo = …)`, RN `config.geo` prop). Seeds the auction and store.
- **Runtime** — `SellwildPrebidMobile.setGeo(_:)` (iOS / Android) or
  `setGeo(geo)` from `@sellwild/react-native-sdk`. Pass `nil` / `null` / `{}` to clear.

```swift
SellwildPrebidMobile.setGeo(SellwildGeo(state: "NY", zip: "10001"))
```
```kotlin
SellwildPrebidMobile.setGeo(SellwildGeo(state = "NY", zip = "10001"))
```
```ts
import { setGeo } from '@sellwild/react-native-sdk'
setGeo({ state: 'NY', zip: '10001' })
```

### Reading geo outside the ad path

`SellwildGeoStore.current` — process-wide, thread-safe (iOS / Android).

```swift
let state = SellwildGeoStore.current?.state
```
```kotlin
val state = SellwildGeoStore.current?.state
```

### Debug flags

Both are locally settable on `SellwildConfig` and remotely via CDN keys
(`DEBUG` / `PBS_DEBUG`):

| flag | effect |
|---|---|
| `debug` | Prebid Mobile log verbosity + the SDK's render/auction diagnostics. |
| `pbsDebug` | Adds `ext.prebid.debug=1` + `returnallbidstatus` to the auction so the response carries the full server debug block (per-bidder status, `resolvedrequest`, cache calls). Heavier responses — off in production. |

## Core Types

These types are shared across all platforms. Field names may vary slightly per platform convention (camelCase vs snake_case).

### SellwildListing

Represents a marketplace listing.

| Field | Type | Description |
|-------|------|-------------|
| `id` | `String` | Unique listing identifier. |
| `status` | `String` | Listing status (e.g., `"active"`). |
| `title` | `String` | Listing title. |
| `text` | `String?` | Description body text. |
| `url` | `String?` | Deep link to the listing detail page. |
| `categoryId` | `String?` | Category identifier. |
| `categoryGroupId` | `String?` | Category group identifier. |
| `currency` | `String?` | ISO 4217 currency code (`USD`, `EUR`, `GBP`, etc.). |
| `price` | `String?` | Raw price string. |
| `strikePrice` | `String?` | Original price before discount. |
| `has_photo` | `Bool` | Whether the listing has at least one photo. |
| `photo_count` | `Int` | Number of photos. |
| `photos` | `[SellwildPhoto]` | Array of photo objects. |
| `createdDate` | `String?` | ISO 8601 creation timestamp. |
| `videoUrl` | `String?` | Video URL, if available. |
| `shippable` | `String?` | Shipping availability flag. |
| `listingType` | `String?` | Listing type identifier. |
| `dataSourceId` | `String?` | Source identifier for multi-feed integrations. |
| `user` | `SellwildUser?` | Seller information. |
| `distance` | `Double?` | Distance from the user (when geo-sorted). |

**Computed properties:**

| Property | Type | Description |
|----------|------|-------------|
| `displayPrice` | `String?` | Formatted price string, or `null` if price is zero or unparseable. |
| `primaryPhoto` | `SellwildPhoto?` | First photo, or `null` if no photos exist. |

---

### SellwildPhoto

| Field | Type | Description |
|-------|------|-------------|
| `url` | `String` | Full-size image URL. |
| `thumbUrl` | `String` | Thumbnail image URL. |
| `background` | `String?` | Background color hint (CSS hex). |

---

### SellwildUser

| Field | Type | Description |
|-------|------|-------------|
| `id` | `String` | User identifier. |
| `firstName` | `String` | First name. |
| `lastName` | `String` | Last name. |
| `username` | `String` | Username. |
| `membershipType` | `String` | Membership tier. |
| `trustLevel` | `String` | Trust level. |
| `has_photo` | `String` | Whether the user has a profile photo. |
| `photos` | `[SellwildPhoto]` | User profile photos. |
| `isPhoneVerified` | `Bool` | Phone verification status. |

---

### AdSize

Ad dimensions. See [Ad Size Reference](/guide/configuration#ad-size-reference) for the full table.

| Value | Dimensions | IAB Name |
|-------|-----------|----------|
| `banner320x50` / `"320x50"` | 320 x 50 | Mobile Banner |
| `mrec300x250` / `"300x250"` | 300 x 250 | Medium Rectangle |
| `leaderboard728x90` / `"728x90"` | 728 x 90 | Leaderboard |
| `halfPage300x600` / `"300x600"` | 300 x 600 | Half Page |
| `wideSkyscraper160x600` / `"160x600"` | 160 x 600 | Wide Skyscraper |

---

### AdPlacement

Describes a single ad placement within a listings layout.

| Field | Type | Description |
|-------|------|-------------|
| `type` | `AdPlacementType` | Placement position: `"banner_top"`, `"banner_bottom"`, `"inline"`, `"interstitial"`. |
| `zoneId` | `String?` | Zone identifier for the placement. |
| `size` | `AdSize` | Ad dimensions for this placement. |

---

### SellwildListingsResponse

Response from `fetchListings`.

| Field | Type | Description |
|-------|------|-------------|
| `listings` | `[SellwildListing]` | Array of listing objects. |
| `config` | `Map<String, Any>` | Server-side widget configuration overrides. |
| `widgetCacheVersionId` | `String?` | Cache version for conditional refresh. |
