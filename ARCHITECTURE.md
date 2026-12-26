# Sellwild SDK architecture

How the SDK works inside, for contributors. Current as of 1.12.1. For how to integrate the SDK in an app, see [docs.sellwild.com](https://docs.sellwild.com).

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
    SDK->>CDN: GET /app/{partnerCode}/{slug}.json
    alt 200 OK
        CDN-->>SDK: { CODE, LISTINGS, BANNER_ZID, ... }
        SDK->>SDK: map typed fields → camelCase
        SDK->>SDK: keep raw JSON in .remote
        SDK->>SDK: apply defaults
        SDK->>SDK: save as last good copy (iOS, Android)
        SDK->>SDK: bootstrap Prebid Mobile + Google Mobile Ads
    else network error / timeout
        SDK->>SDK: last saved config (iOS, Android), else defaults
    else 403 / 404 / 410
        SDK->>SDK: delete saved copy, use defaults
    end
    SDK-->>App: SellwildConfig
```

**Invariants**
- `configure(partnerCode, slug)` never throws. On a network failure it returns the last config saved on the device (iOS, Android), else defaults with no ad zones. A 403/404/410 means the config was removed: the saved copy is deleted and defaults are used. The TS core keeps its cache in memory only.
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

The "impression" callbacks fire when a creative renders. They are not billing or viewability counts. When there is no fill, the SDK can show a house ad (unpaid; separate callback). A creative blocked by ad-quality scanning is replaced and reported through the blocked callback.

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

- `SellwildFeedLoader`: after the feed file, the pub's slices (`SLICES`), then the reader's state's sports listings and local cars (`LOCALIZED_LISTINGS`, `LOCAL_CAR_LANES`), each failing open to the feed.
- `SellwildFeedSlices`, `SellwildStateSlices`, `SellwildSliceSteps`, `SellwildFeedHash`: picks, the reader's place in each list of slices (`_sw_slice_step:*` in `UserDefaults`), and the mixes (inserted, never replacing).
- `SellwildHouseCars`: an empty card ad slot shows a car from the lane's 2 extra files (web house ads).
- `SellwildListingLinks`: the link a tap opens, under the remote config's `linkRules` (dealer and shop links; with none, links open as given). `SellwildFeedEvents`: `view`, `click` (or the dealer rule's `clickEvent`), `feedView`. `SellwildViewableTracker`: 50% on screen for 1 s.
- Feed failures go through the platform's logFailure (`contracts/FAILURES.md`): `clientFailure` events on the events queue; never thrown or printed.

To build a custom listings UI, use `SellwildAPIClient.fetchListings` (iOS/Android) or `useSellwildListings` (RN) and `SellwildListingCard`.

In core (`core/src/feed/`), `loadSellwildFeed` does the same for JS hosts with storage, fetch and the event sink injected: `FeedLoader` builds the load, `FeedSession` resolves tap URLs under the remote config's `linkRules` (`parseLinkRules`), counts viewable cards the host reports (`ViewabilityTracker`) and sends the events. React Native's `useSellwildListings` runs on it. `node --test` in core reads `spec/feed-vectors.json`.

On Android, `SellwildFeedLoader` builds each load the way the web widget does (`spec/FEED-PARITY.md`): the feed (one retry after 1 s), then feed slices, sports listings and local cars from remote config, each with its own timeout and a fall back to the plain feed. `SellwildFeedSession` resolves tap URLs with `SellwildListingLinks` under the remote config's `linkRules` (`SellwildLinkRules`) and sends `view`, `click` (or the dealer rule's `clickEvent`) and `feedView`; failures go out as `clientFailure` events through Android's logFailure. The pure parts are JVM unit tests that read `spec/feed-vectors.json`.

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
| TS core | `@sellwild/sdk-core` | npm | 1.12.1 |
| React Native | `@sellwild/react-native-sdk` | npm | 1.12.1 |
| iOS | `SellwildSDK` | Swift Package Manager; CocoaPods from the git tag (trunk stops at 1.9.0) | 1.12.1 |
| Android | `com.sellwild:sdk` | `https://maven.sellwild.com/releases` | 1.12.1 |

How to release: [RELEASING.md](./RELEASING.md) and [DEPLOYMENT.md](./DEPLOYMENT.md).
