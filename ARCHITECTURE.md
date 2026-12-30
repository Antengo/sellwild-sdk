# Sellwild SDK architecture

How the SDK works inside, for contributors. Current as of 1.15.0. For how to integrate the SDK in an app, see [docs.sellwild.com](https://docs.sellwild.com).

---

## Summary

- **Config** is fetched as JSON from `widget.sellwild.com`. The flow is the same on every platform.
- **Ads render natively** on iOS, Android and React Native: `SellwildAdView` / `SellwildBanner` runs a **Prebid Mobile** auction against Sellwild's Prebid Server and renders through Prebid Mobile or **Google Mobile Ads**. There is **no WebView in the ad path**.
- **Listings render natively** too: `SellwildFeedView` / `SellwildFeed` mixes native listing cards with native ad rows. Apps can also build their own UI over `fetchListings` / `useSellwildListings`.
- **`config.remote`** carries the raw config JSON, so new settings reach native code without an SDK release.

---

## High-level flow

```mermaid
flowchart TD
    subgraph CMS["Sellwild CMS"]
        CDN["widget.sellwild.com/app/{partnerCode}/{slug}.json<br/>(CONSTANT_CASE keys)"]
    end

    subgraph App["Host app"]
        direction TB
        Configure["SellwildSDK.configure(partnerCode, slug)"]
        Config["SellwildConfig<br/>(typed fields + config.remote)"]
        AdView["SellwildAdView / SellwildBanner<br/>(banner placements, native)"]
        Feed["SellwildFeedView / SellwildFeed<br/>(listings + ad rows, native)"]
    end

    subgraph NativeAds["Native ad stack (iOS / Android / RN)"]
        PrebidMobile["Prebid Mobile SDK<br/>(native auction)"]
        GMA["Google Mobile Ads"]
    end

    subgraph ListingsAPI["Sellwild listings API"]
        Listings["listings JSON"]
    end

    subgraph Auction["Auction"]
        PBS["prebid.sellwild.com<br/>(Prebid Server)"]
        Demand["demand partners"]
    end

    Configure -->|"HTTPS GET"| CDN
    CDN -->|"raw JSON"| Configure
    Configure -->|"map CONSTANT_CASE → typed fields<br/>+ keep raw under .remote"| Config

    Config --> AdView
    Config --> Feed

    AdView -->|"fetchDemand()"| PrebidMobile
    PrebidMobile -->|"OpenRTB 2 (HTTPS)"| PBS
    PBS --> Demand
    Demand -->|"bids"| PBS
    PBS -->|"bids + targeting"| PrebidMobile
    PrebidMobile --> GMA
    GMA -->|"creative (native)"| AdView

    Feed -->|"fetchListings (HTTPS)"| Listings
    Feed -->|"ad rows"| AdView
```

> The `.prebidOnly` ad stack (the default, see below) skips Google Mobile Ads and renders through Prebid Mobile's own `BannerView`.

---

## What `configure()` does

```mermaid
sequenceDiagram
    participant App as Host app
    participant SDK as SellwildSDK.configure
    participant CDN as widget.sellwild.com
    participant Config as SellwildConfig

    App->>SDK: configure(partnerCode, slug)
    Note over SDK: downloaded in the last 5 minutes: return it from memory
    SDK->>CDN: GET /app/{partnerCode}/{slug}.json
    alt 200 OK
        CDN-->>SDK: { CODE, LISTINGS, BANNER_ZID, ... }
        SDK->>SDK: map typed fields → camelCase
        SDK->>SDK: keep raw JSON in .remote
        SDK->>SDK: apply defaults
        SDK->>SDK: save as last good copy
        SDK->>SDK: bootstrap Prebid Mobile + Google Mobile Ads
    else network error / timeout
        SDK->>SDK: last saved config, else defaults
    else 404 / 410, or the third 403 in a row
        SDK->>SDK: delete saved copy, use defaults
    else first or second 403 in a row
        SDK->>SDK: last saved config, else defaults
    end
    SDK-->>App: SellwildConfig
```

**Invariants**
- `configure(partnerCode, slug)` never throws. On a network failure it returns the last config saved on the device, else defaults with no ad zones. A 404 or 410 means the config was removed: the saved copy is deleted and defaults are used. The CDN answers 403 for a missing file, but so can a network filter, so one 403 keeps the saved copy and only three in a row, counted across launches, delete it. To stop ads at once, publish a config without ad zones instead of deleting the file. React Native gets its config JSON from the native SDK, so it follows the same rules; the TS core on its own keeps the last good config in memory only.
- A downloaded config is reused for 5 minutes (`SellwildConfigLoader` on iOS and Android, `remote-config.ts` in the core), calls made together share one download, and only a good download is reused. After 5 minutes the call waits for a new download instead of returning the old config: most visits last seconds, so returning it would run whole visits on hours-old settings. `clearRemoteConfigCache()` forces a download.
- `configure(..., useCachedConfigFirst: true)` with nothing recent in memory returns the saved config without waiting and downloads the current one in the background; the next `configure` call returns that one.
- `config.remote` is filled whenever the fetch succeeds and holds every key, including ones without a typed field.
- TS core, React Native, iOS and Android each have a `configure()` of the same shape. The React Native one also prewarms the native ad stack.
- On the native platforms `configure()` bootstraps Prebid Mobile and the Google Mobile Ads SDK (idempotent), so the first ad load doesn't race an uninitialised auction.
- If the config names no Prebid Server settings, the SDK uses `https://prebid.sellwild.com/openrtb2/auction` with the partner code as account ID.

---

## Ad rendering

This runs when an app adds a `SellwildAdView` (iOS/Android) or `SellwildBanner` (RN) and calls `load()`. Prebid Mobile is bundled, and the view drives the auction itself.

```mermaid
sequenceDiagram
    participant App as Host app
    participant AdView as SellwildAdView / SellwildBanner
    participant Prebid as Prebid Mobile (bundled)
    participant PBS as prebid.sellwild.com
    participant GAM as Google Mobile Ads

    App->>AdView: init(config:, adSize:, zoneId:)
    App->>AdView: addSubview / layout
    App->>AdView: load()
    AdView->>Prebid: fetchDemand(configId = zoneId, size)
    Prebid->>PBS: OpenRTB 2 auction (HTTPS)
    PBS-->>Prebid: bid responses
    Prebid->>GAM: setCustomTargeting(hb_*)  (.both only)
    AdView->>GAM: load(GAMRequest())  (.both / .gamOnly)
    GAM-->>AdView: native creative (no WebView)
    AdView->>App: delegate / listener impression callback
```

**Ad stacks**, chosen per placement from the `AD_STACK` / `AD_STACK_BY_ZONE` config keys:

| Stack | Behaviour |
|---|---|
| `.both` | Prebid Mobile auction, then Google Mobile Ads renders the winner. Refresh is driven by the SDK's timer. |
| `.gamOnly` | Plain Google Mobile Ads request, no Prebid auction. |
| `.prebidOnly` (default) | Prebid Mobile's own `BannerView` renders the winner, with no Google Mobile Ads request. Prebid refreshes internally; the SDK applies the configured interval and cap. |

Refresh: a cap of 0 means no refresh. The interval defaults to 30 s with a 10 s minimum. Refresh pauses while the view is hidden or paused, and while the app is in the background. On Android, `SellwildAppState` tracks that, and an empty slot asks again when the app returns; `MOBILE_PAUSE_IN_BACKGROUND: false` in the remote config turns it off.

On the `.both` stack the SDK registers the Google view with Prebid's impression tracker, so a Prebid win that Google draws still sends its billing notice.

A feed row view that is reused for another row of the same zone starts as a new placement on both platforms: full refresh cap, no failure streak, its own GPID.

Switches in the remote config, all off unless set, with the same name and meaning on iOS and Android (rules in `SellwildAdRules`, row diff in `SellwildFeedDiff`):

| Key | Type | Effect when set |
|---|---|---|
| `MOBILE_REFRESH_BUDGET_RESET_MINUTES` | number, 0 = off | A banner whose last ad rendered at least this many minutes ago gets its full refresh cap back when it returns to the screen or the app reopens. |
| `MOBILE_RETRY_NOFILL_ON_REATTACH` | true/false | With a refresh cap of 0, a slot left without an ad asks once more each time it comes back on screen. |
| `MOBILE_RENDER_RETRY` | true/false | A won ad that fails to draw is requested once more after 1 s, if the view is still on screen and, where a refresh cap applies, has budget left. A failed auction is not retried. |
| `MOBILE_LAZY_FIRST_LOAD` | true/false | A banner's first request waits until the view is within one screen height of the visible area. |
| `MOBILE_BANNER_POS` | true/false | Feed ad rows send `banner.pos`: above the fold for an ad directly under the feed header, below for the rest. Prebid-rendered stack only. |
| `MOBILE_FEED_ADS_BEFORE_LISTINGS` | true/false | The feed shows its first ad rows at setup, among blank stand-ins for listings, and inserts the listings around them when they arrive. |
| `MOBILE_EVENTS_DETAIL` | 0 to 100, or true | Percent of installs that also send the detailed events below, for looking into a problem for a few days; `true` is all of them. An install is always in or out for a given percent, on both platforms. Several events per ad slot, so turn it off again afterwards. |

The app's `adRenderSucceeded` event carries the winning bidder in `action`, the bid CPM in `amount` and the rendered size in `attributes.size`, as the web widget's does; an ad `click` carries the bidder.

The app sends the web widget's events under the same names, so the two can be counted together. Once-only events belong to a *surface*: one feed, or one banner used on its own (`SellwildFirstAdViewedGuard`).

| Event | Sent when | Fields |
|---|---|---|
| `view` | A feed or a standalone banner is asked to load for the first time. Once per surface; needs no ad request, listings or network. Ad rows inside a feed send none. | `attributes.surface` (`feed` or `ad`), `attributes.view_id` |
| `firstAdViewed` | The surface's first ad request goes out: the Prebid auction, or the plain Google request on `.gamOnly`. Once per surface. It doesn't mean an ad was drawn or seen. Up to and including 1.13.0 it was sent when the first ad was drawn. | the same `surface` and `view_id` as its `view` |
| `viewSeen` | The feed or standalone banner was on screen for a second: half of it, or, if it is bigger than the screen, half the screen covered by it. Once per surface. The check can't tell when another view covers it. | the same `surface` and `view_id` |
| `listingsError` | The feed's listings could not be fetched. Once per surface. | error in `action`; the same `surface` and `view_id` |
| `adRenderSucceeded` | An ad was drawn, on every load and refresh. | above |
| `click` | A tap on an ad or on a listing; `attributes.target` says which (`ad`, `listing`). | ad: bidder in `action`, zone in `label`. Listing: listing ID in `label`, as on web, and `attributes.dataSourceId` |

Detailed events, sent only while `MOBILE_EVENTS_DETAIL` is on for the install. All carry `surface` and `view_id`; those about one slot also carry the zone in `label`, `slot` (one ad view) and, in a feed, `row`.

| Event | Sent when | Fields |
|---|---|---|
| `adRequest` | The SDK asks for an ad. Refreshes that Prebid runs by itself send none. | `action`: `load`, `refresh`, `reattach` (back on screen), `retry`, `new_row` (a reused feed cell); `attributes.stack` |
| `adSeen` | A drawn ad was on screen for a second, by the `viewSeen` rule. Once per drawn ad. Not a billing or viewability count. | bidder in `action` |
| `houseAdImpression` | A slot with no paid ad shows a listing, or the house image. Once per feed row (or banner) and listing. The callbacks fire on every no-fill, with or without the setting. | `action` `listing` or `image`, `attributes.size`, `attributes.listingId`; no `slot` |
| `listingsLoaded` | The feed's listings arrived. | `attributes.count`, `attributes.ms` |

The setting also adds `surface`, `view_id`, `slot`, `row` and `ms` (since the request, unless Prebid started it) to `adRenderSucceeded` and `adError`.

Also sent: `adError`, `adSizeMissing`, `adBlocked`, `placementMismatch`. Builders: `SellwildSurfaceEvents.swift` and `SellwildSurfaceEvents.kt`; the on-screen check is `SellwildSeenWatch`.

The app sends no `adWinningBid`: Prebid Mobile names the winner only when it draws the ad, which `adRenderSucceeded` already reports.

The "impression" callbacks fire when a creative renders. They are not billing or viewability counts. When there is no fill, the SDK can show a house ad (unpaid; separate callback). A creative blocked by ad-quality scanning is replaced and reported through the blocked callback.

**SDK events.** The native SDKs send events to `events.sellwild.com` in batches: the first event of the process at once, then every 10 s or 100 events, whichever comes first, and when the app goes to the background. Android also sends events that arrive in the background at once. A batch that fails on the network, a 5xx, a 408 or a 429 is sent again; at most 1,000 events are kept, in memory only. Code: `SellwildAPIClient` in `SellwildAPI.swift` (iOS), `SellwildEventBatcher.kt` and `SellwildEventQueue` in `SellwildAPI.kt` (Android).

**What lives where**

| Layer | iOS | Android | RN |
|---|---|---|---|
| Native ad view | `SellwildAdView: UIView` | `SellwildAdView: FrameLayout` | `SellwildBanner` (bridges the native view) |
| Auction + render | Prebid Mobile → Google Mobile Ads | Prebid Mobile → Google Mobile Ads | native |
| Click / impression | delegate | listener | RN events |

Code:
- iOS: `ios/Sources/SellwildSDK/SellwildAdView.swift`, `SellwildPrebidMobile.swift`
- Android: `android/src/main/kotlin/com/sellwild/sdk/SellwildAdView.kt`, `SellwildPrebidMobile.kt`
- RN: `react-native/src/SellwildBanner.tsx` (`requireNativeComponent`)

---

## Listings: the native feed

`SellwildFeedView` (iOS/Android), SwiftUI `SellwildFeed`, Compose `SellwildFeed` and RN `SellwildFeed` are the all-in-one listings surface. The `COL1` config string schedules the rows; listing cards and ad rows are native views, and each ad row runs the same auction as `SellwildAdView`. Listing taps go to the delegate / listener first; taps it doesn't consume open `listing.url` in `SFSafariViewController` (iOS) or Chrome Custom Tabs (Android).

```mermaid
sequenceDiagram
    participant App as Host app
    participant Feed as SellwildFeedView / SellwildFeed
    participant API as Sellwild listings API
    participant Ad as SellwildAdView (ad row)

    App->>Feed: init(config:) + load()
    Feed->>API: fetchListings (HTTPS)
    API-->>Feed: listings
    Feed->>Ad: schedule ad rows from COL1
    Ad->>Ad: auction + render
    Feed->>App: onFeedReady(listingCount)
    Feed->>App: onListingTap(listing) → consume or open in-app browser
```

On iOS the feed shows the same listings as the web widget and sends the same events ([`spec/FEED-PARITY.md`](./spec/FEED-PARITY.md); its tests read `spec/feed-vectors.json`, made by the web widget's own functions). The view stays thin; the logic is pure and tested:

- `SellwildFeedRun`: the steps of one load and their clocks. It says what to draw and holds no view. `SellwildSlicesAsk` asks for the slices.
- `SellwildFeedLoader`: the pub's slices (`SLICES`, for the share of readers in `SLICES_SHARE`) or the feed file, then the reader's state's sports listings and local cars (`LOCALIZED_LISTINGS`, `LOCAL_CAR_LANES`), each failing open to the feed.
- `SellwildFeedSlices`, `SellwildStateSlices`, `SellwildSliceSteps`, `SellwildFeedHash`: picks, the reader's place in each list of slices (`_sw_slice_step:*` in `UserDefaults`), and the mixes (inserted, never replacing).
- `SellwildHouseCars`: an empty card ad slot shows a car from the lane's 2 extra files (web house ads).
- `SellwildListingLinks`: the link a tap opens, under the remote config's `linkRules` (dealer and shop links; with none, links open as given). `SellwildFeedEvents`: `click` (or the dealer rule's `clickEvent`) and `feedView`; `SellwildSurfaceEvents`: `view` and the ad events. `SellwildViewableTracker`: 50% on screen for 1 s.
- Feed failures go through the platform's logFailure (`contracts/FAILURES.md`): `clientFailure` events on the events queue; never thrown or printed.

To build a custom listings UI, use `SellwildAPIClient.fetchListings` (iOS/Android) or `useSellwildListings` (RN) and `SellwildListingCard`.

Every platform loads in the same order. With slices on, the pub's slices are asked for first; the feed file is asked for only when they miss or take over 1.5 seconds, and shown when they miss or take over 3. The cards are drawn as soon as they are in. Sports and local cars are asked for next, together, and mixed in once, at most 2 seconds later, below what the reader has already seen.

In core (`core/src/feed/`), `loadSellwildFeed` does the same for JS hosts with storage, fetch and the event sink injected: `FeedLoader` builds the load, `FeedSession` resolves tap URLs under the remote config's `linkRules` (`parseLinkRules`), counts viewable cards the host reports (`ViewabilityTracker`) and sends the events. It returns `listings` to draw at once and `mixed`, a promise of the list with local listings in it (`FeedSession.mixIn` keeps the cards the reader has seen in place). Storage and a location callback are the app's own code, so a load waits for them one second at most (`wait.ts`). A load that is dropped (`signal`, or `finish()`) aborts its requests and reports nothing more. React Native's `useSellwildListings` runs on it. The hook keeps a load's session until the next load succeeds, and loads again when the values in `feedRemoteKey` change. Core's tests read `spec/feed-vectors.json`.

On Android, `SellwildFeedLoader` builds each load the way the web widget does (`spec/FEED-PARITY.md`): feed slices or the feed file, then sports listings and local cars from remote config, each with its own timeout and a fall back to the plain feed. `SellwildFeedSession` resolves tap URLs with `SellwildListingLinks` under the remote config's `linkRules` (`SellwildLinkRules`) and sends `click` (or the dealer rule's `clickEvent`) and `feedView`; `SellwildSurfaceEvents` sends `view` and the ad events; failures go out as `clientFailure` events through Android's logFailure. The pure parts are JVM unit tests that read `spec/feed-vectors.json`.

---

## Config: typed fields and passthrough

```mermaid
flowchart LR
    subgraph CDN["Config JSON (CONSTANT_CASE)"]
        K1["CODE, SLUG, NAME"]
        K2["BANNER_ZID, MOBILE_ZID, GAM"]
        K3["AD_REFRESH_INTERVAL, IAB_CATS"]
        K4["AD_STACK, S2S_CONFIG, feature switches"]
    end

    subgraph SDK["SellwildConfig"]
        T1["partnerCode, slug, name"]
        T2["bannerZid, mobileZids, gamTag"]
        T3["adRefreshInterval, iabCats[]"]
        R["remote: raw JSON, every key"]
    end

    K1 --> T1
    K2 --> T2
    K3 --> T3
    K1 --> R
    K2 --> R
    K3 --> R
    K4 --> R

    R -->|"ad stack, S2S, feature switches"| Sink["auction + feed"]
    T1 --> Sink
    T2 --> Sink
    T3 --> Sink
```

**Why both**
- Typed fields exist where native code acts on a value (for example `adRefreshInterval` drives the refresh timer).
- `config.remote` lets new keys reach native code without an SDK release.
- Bidder setup lives server-side in Prebid Server, keyed by placement. The deprecated bidder-specific structs on `SellwildConfig` are not read by the auction.
- Settings in the config JSON are managed by Sellwild per app. Integrators only pass `partnerCode`, `slug` and, through `overrides`, `appBundleId`, `appStoreUrl`, `geo` and `debug`.

---

## Integration steps per platform

```mermaid
flowchart TD
    subgraph RN["React Native"]
        RN1["import { configure, SellwildBanner }"]
        RN2["const config = await configure(partnerCode, slug)"]
        RN3["&lt;SellwildBanner config={config} size='300x250' zoneId={zoneId} /&gt;"]
        RN1 --> RN2 --> RN3
    end

    subgraph iOS["Swift"]
        iOS1["let config = await SellwildSDK.configure(partnerCode:, slug:)"]
        iOS2["let adView = SellwildAdView(config: config, adSize: .mrec300x250, zoneId: zoneId)"]
        iOS3["view.addSubview(adView)"]
        iOS4["adView.load()  (separate call)"]
        iOS1 --> iOS2 --> iOS3 --> iOS4
    end

    subgraph Android["Kotlin"]
        AND1["val config = SellwildSDK.configure(partnerCode, slug)"]
        AND2["val adView = SellwildAdView(context)"]
        AND3["adView.setup(config, AdSize.MREC_300x250, zoneId)"]
        AND4["adView.load()  (separate call)"]
        AND1 --> AND2 --> AND3 --> AND4
    end
```

**Known friction**
- iOS `load()` is separate from `init`, which is easy to forget.
- Android needs three calls (`new`, `setup`, `load`).
- `zoneId` is an optional parameter, but the default `.prebidOnly` stack loads nothing without it (`missingZoneIdForPrebidOnly`). The feed passes its own zones; standalone banners need one from Sellwild.

---

## What's published

| Platform | Package | Registry | Version |
|---|---|---|---|
| TS core | `@sellwild/sdk-core` | npm | 1.15.0 |
| React Native | `@sellwild/react-native-sdk` | npm | 1.15.0 |
| iOS | `SellwildSDK` | Swift Package Manager; CocoaPods from the git tag (trunk stops at 1.9.0) | 1.15.0 |
| Android | `com.sellwild:sdk` | `https://maven.sellwild.com/releases` | 1.15.0 |

How to release: [RELEASING.md](./RELEASING.md) and [DEPLOYMENT.md](./DEPLOYMENT.md).
