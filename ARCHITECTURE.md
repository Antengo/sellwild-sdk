# Sellwild SDK Architecture

A grounded, current-as-of-1.7.0 picture of what the SDK actually is, how data flows through it, and what renders where. No aspirational diagrams.

---

## TL;DR

- **Config** is fetched from a CDN as JSON. Identical flow on every platform.
- **Ad rendering is native** on iOS, Android, and React Native: `SellwildAdView` / `SellwildBanner` runs a **Prebid Mobile** auction and renders through **Google Mobile Ads** (GAM). There is **no WebView in the ad path** on those platforms.
- **Listings render natively** too: the all-in-one `SellwildFeedView` / `SellwildFeed` interleaves native listing cards with native ad rows, or partners render their own UI over `fetchListings` / `useSellwildListings`. The WebView marketplace widget (`SellwildWidgetView` / `SellwildWidget`) has been removed from iOS, Android, and React Native.
- **`config.remote`** is a passthrough bag of the raw CDN JSON. It exists so new fields the CMS adds (ad stack, video/native toggles, S2S config) reach native code without an SDK release.

---

## High-level flow

```mermaid
flowchart TD
    subgraph CMS["Sellwild CMS"]
        CDN["widget.sellwild.com/app/{partnerCode}/{slug}.json<br/>(CONSTANT_CASE keys)"]
    end

    subgraph App["Partner App"]
        direction TB
        Configure["SellwildSDK.configure(partnerCode, slug)"]
        Config["SellwildConfig<br/>(typed fields + config.remote)"]
        AdView["SellwildAdView / SellwildBanner<br/>(banner placements — native)"]
        Feed["SellwildFeedView / SellwildFeed<br/>(listings + ad rows — native)"]
    end

    subgraph NativeAds["Native ad stack (iOS / Android / RN)"]
        PrebidMobile["Prebid Mobile SDK<br/>(native auction)"]
        GMA["Google Mobile Ads<br/>(GAMBannerView render)"]
    end

    subgraph ListingsAPI["Sellwild listings API"]
        Listings["listings JSON"]
    end

    subgraph Auction["Auction Infra"]
        PBS["prebid.sellwild.com<br/>(Prebid Server, S2S)"]
        Bidders["IX, OpenX, Pubmatic,<br/>AppNexus, Rubicon,<br/>Medianet, Sovrn, ..."]
    end

    Configure -->|"HTTPS GET"| CDN
    CDN -->|"raw JSON"| Configure
    Configure -->|"map CONSTANT_CASE → typed fields<br/>+ stash raw under .remote"| Config

    Config --> AdView
    Config --> Feed

    AdView -->|"fetchDemand()"| PrebidMobile
    PrebidMobile -->|"OpenRTB2 (native HTTPS)"| PBS
    PBS --> Bidders
    Bidders -->|"bids"| PBS
    PBS -->|"targeting"| PrebidMobile
    PrebidMobile --> GMA
    GMA -->|"creative (native)"| AdView

    Feed -->|"fetchListings (native HTTPS)"| Listings
    Feed -->|"ad rows"| AdView
```

> The `.prebidOnly` ad stack (see below) skips GAM entirely and renders through Prebid Mobile's own `BannerView`.

---

## Step-by-step: what `configure()` actually does

```mermaid
sequenceDiagram
    participant App as Partner App
    participant SDK as SellwildSDK.configure
    participant CDN as widget.sellwild.com
    participant Config as SellwildConfig

    App->>SDK: configure("acme", "acme-acme")
    SDK->>CDN: GET /app/acme/acme-acme.json
    alt 200 OK
        CDN-->>SDK: { CODE, LISTINGS, BANNER_ZID, MEDIANET, ... }
        SDK->>SDK: mapRemoteConfig()<br/>typed fields → camelCase
        SDK->>SDK: stash raw JSON in .remote
        SDK->>SDK: coerceConfigValue(IAB_CATS)<br/>scalar → array
        SDK->>SDK: applyDefaults(merged)
        SDK->>SDK: bootstrap Prebid Mobile + GMA (native platforms)
    else 404 / network / timeout
        SDK->>SDK: last saved config (iOS, Android), else defaults
    end
    SDK-->>App: SellwildConfig
    App->>Config: read .partnerCode, .bannerZid, .remote["MEDIANET"]
```

**Key invariants**
- `configure(partnerCode, slug)` never throws. Network failure → the last config saved on the device (iOS, Android), else defaults with no ad zones. A 403/404/410 means the config was removed: the saved copy is deleted and defaults are used.
- `config.remote` always populated when fetch succeeds; contains *every* CDN key including ones the SDK doesn't have a typed field for.
- All four platforms (TS core, RN, iOS, Android) have their own `configure()` with the same shape.
- On the native platforms, `configure()` also bootstraps Prebid Mobile + the Google Mobile Ads SDK (idempotent) so the first ad load doesn't race an uninitialized auction.

---

## Ad rendering: the native path (default)

This is what runs when a partner drops a `SellwildAdView` (iOS/Android) or `SellwildBanner` (RN) into their app and calls `load()`. No opt-in, no extra dependency wiring — Prebid Mobile is bundled and the view drives the auction itself.

```mermaid
sequenceDiagram
    participant App as Partner App
    participant AdView as SellwildAdView / SellwildBanner
    participant Prebid as Prebid Mobile (bundled)
    participant PBS as prebid.sellwild.com
    participant GAM as GAMBannerView (native)

    App->>AdView: init(config:, adSize:, zoneId:)
    App->>AdView: addSubview / layout
    App->>AdView: load()
    AdView->>Prebid: bootstrap + fetchDemand(configId = zoneId, size)
    Prebid->>PBS: OpenRTB2 auction (native HTTPS)
    PBS-->>Prebid: bid responses
    Prebid->>GAM: setCustomTargeting(hb_*)
    AdView->>GAM: load(GAMRequest())
    GAM-->>AdView: native creative (no WebView)
    AdView->>App: delegate / listener onAdImpression
```

**Ad stacks** — resolved per placement from `AD_STACK` / `AD_STACK_BY_ZONE`:

| Stack | Behavior |
|---|---|
| `.both` | Prebid Mobile auction → GAM renders the winner. Manual refresh (capped + floored). |
| `.gamOnly` | Plain GAM request, no Prebid auction. |
| `.prebidOnly` (default) | Prebid Mobile's own rendering `BannerView`, **no GAM request** (no GAM serving fees). Auto-refresh is internal to Prebid, floored + capped by the SDK. |

**What lives where**
| Layer | iOS | Android | RN |
|---|---|---|---|
| Native ad view | `SellwildAdView: UIView` | `SellwildAdView: FrameLayout` | `SellwildBanner` (native view) |
| Auction + render | Prebid Mobile → GMA | Prebid Mobile → GMA | bridges the native view |
| Click/impression | delegate | listener | RN bridge |

Implementation:
- iOS: `ios/Sources/SellwildSDK/SellwildAdView.swift` + `SellwildPrebidMobile.swift`
- Android: `android/src/main/kotlin/com/sellwild/sdk/SellwildAdView.kt` + `SellwildPrebidMobile.kt`
- RN: `react-native/src/SellwildBanner.tsx` (`requireNativeComponent` — bridges the native iOS/Android view)

---

## Listings: the native feed

`SellwildFeedView` (iOS/Android), SwiftUI `SellwildFeed`, and RN `SellwildFeed` are the all-in-one listings surface. The CDN `COL1` token string schedules the rows; listing cards and ad rows are native views, and each ad row runs the same native auction as `SellwildAdView`. Listing taps go to the delegate / listener first; unconsumed taps open `listing.url` in `SFSafariViewController` (iOS) or Chrome Custom Tabs (Android).

```mermaid
sequenceDiagram
    participant App as Partner App
    participant Feed as SellwildFeedView / SellwildFeed
    participant API as Sellwild listings API
    participant Ad as SellwildAdView (ad row)

    App->>Feed: init(config:) + load()
    Feed->>API: fetchListings (native HTTPS)
    API-->>Feed: listings
    Feed->>Ad: schedule ad rows from COL1
    Ad->>Ad: Prebid Mobile auction → GMA render
    Feed->>App: onFeedReady(listingCount)
    Feed->>App: onListingTap(listing) → consume or open in-app browser
```

On iOS the feed shows the same listings as the web widget and sends the same events ([`spec/FEED-PARITY.md`](./spec/FEED-PARITY.md); its tests read `spec/feed-vectors.json`, made by the web widget's own functions). The view stays thin; the logic is pure and tested:

- `SellwildFeedLoader`: after the feed file, the pub's slices (`SLICES`), then the reader's state's sports listings and local cars (`LOCALIZED_LISTINGS`, `LOCAL_CAR_LANES`), each failing open to the feed.
- `SellwildFeedSlices`, `SellwildStateSlices`, `SellwildSliceSteps`, `SellwildFeedHash`: picks, the reader's place in each list of slices (`_sw_slice_step:*` in `UserDefaults`), and the mixes (inserted, never replacing).
- `SellwildHouseCars`: an empty card ad slot shows a car from the lane's 2 extra files (web house ads).
- `SellwildListingLinks`: the link a tap opens, under the remote config's `linkRules` (dealer and shop links; with none, links open as given). `SellwildFeedEvents`: `view`, `click` (or the dealer rule's `clickEvent`), `feedView`. `SellwildViewableTracker`: 50% on screen for 1 s.
- Feed failures go through the platform's logFailure (`contracts/FAILURES.md`): `clientFailure` events on the events queue; never thrown or printed.

To build your own listings UI, call `SellwildAPIClient.fetchListings` (iOS/Android) or `useSellwildListings` (RN) and render with `SellwildListingCard`.

In core (`core/src/feed/`), `loadSellwildFeed` does the same for JS hosts with storage, fetch and the event sink injected: `FeedLoader` builds the load, `FeedSession` resolves tap URLs under the remote config's `linkRules` (`parseLinkRules`), counts viewable cards the host reports (`ViewabilityTracker`) and sends the events. React Native's `useSellwildListings` runs on it. `node --test` in core reads `spec/feed-vectors.json`.

On Android, `SellwildFeedLoader` builds each load the way the web widget does (`spec/FEED-PARITY.md`): the feed (one retry after 1 s), then feed slices, sports listings and local cars from remote config, each with its own timeout and a fall back to the plain feed. `SellwildFeedSession` resolves tap URLs with `SellwildListingLinks` under the remote config's `linkRules` (`SellwildLinkRules`) and sends `view`, `click` (or the dealer rule's `clickEvent`) and `feedView`; failures go out as `clientFailure` events through Android's logFailure. The pure parts are JVM unit tests that read `spec/feed-vectors.json`.

---

## Config map: typed vs. passthrough

```mermaid
flowchart LR
    subgraph CDN["CDN JSON (CONSTANT_CASE)"]
        K1["CODE, SLUG, NAME"]
        K2["BANNER_ZID, MOBILE_ZID, GAM"]
        K3["AD_REFRESH_INTERVAL, IAB_CATS"]
        K4["IX, OPENX, PUBMATIC, RUBICON"]
        K5["MEDIANET, AMX, SOVRN, ONETAG, ..."]
        K6["S2S_CONFIG, GPP_ENABLED"]
    end

    subgraph SDK["SellwildConfig"]
        T1["partnerCode, slug, name"]
        T2["bannerZid, mobileZids, gamTag"]
        T3["adRefreshInterval, iabCats[]"]
        T4["ix, openx, pubmatic, rubicon<br/>(typed, @deprecated)"]
        R["remote: Record&lt;string, unknown&gt;<br/>(raw JSON, full bag)"]
    end

    K1 --> T1
    K2 --> T2
    K3 --> T3
    K4 --> T4
    K1 --> R
    K2 --> R
    K3 --> R
    K4 --> R
    K5 --> R
    K6 --> R

    R -->|"native: ad stack, S2S, format toggles"| Sink["auction + feed"]
    T1 --> Sink
    T2 --> Sink
    T3 --> Sink
    T4 --> Sink
```

**Why both?**
- Typed fields exist for native code that *behaves* on values (e.g. `config.adRefreshInterval` drives the refresh timer / floor).
- `config.remote` exists so new keys the CMS adds reach native code without an SDK release. Bidder params (one partner has 15 unmapped today: MEDIANET, AMX, SOVRN, etc.) are configured server-side in the Prebid Server stored request; the native SDKs send empty inline bidder params on iOS and Android.
- Typed bidder fields (`ix`, `openx`, `pubmatic`, `appnexus`) are `@deprecated`. Read from `config.remote["IX"]` etc. going forward.

---

## Per-platform integration ceremony

```mermaid
flowchart TD
    subgraph RN["React Native"]
        RN1["import { configure, SellwildBanner }"]
        RN2["const config = await configure(partnerCode, slug)"]
        RN3["&lt;SellwildBanner config={config} adSize='300x250' /&gt;"]
        RN1 --> RN2 --> RN3
    end

    subgraph iOS["Swift"]
        iOS1["let config = await SellwildSDK.configure(partnerCode:, slug:)"]
        iOS2["let adView = SellwildAdView(config: config, adSize: .mrec, zoneId: 'acme-mobile-ios')"]
        iOS3["view.addSubview(adView)"]
        iOS4["adView.load()  ← required, separate call"]
        iOS1 --> iOS2 --> iOS3 --> iOS4
    end

    subgraph Android["Kotlin"]
        AND1["val config = SellwildSDK.configure(partnerCode, slug)"]
        AND2["val adView = SellwildAdView(context)"]
        AND3["adView.setup(config, AdSize.MREC_300x250, zoneId = 'acme-mobile-android')"]
        AND4["adView.load()  ← required, separate call"]
        AND1 --> AND2 --> AND3 --> AND4
    end
```

**Friction (real, not aspirational)**
- iOS `load()` is separate from `init`. Easy to forget.
- Android requires three calls (`new`, `setup`, `load`). Should collapse.
- `zoneId` is a positional string; partners have to remember it lives in `config.bannerZid` or `config.mobileZids[0]`.

---

## What's published

| Platform | Package | Registry | Version | Status |
|---|---|---|---|---|
| TS core | `@sellwild/sdk-core` | npm | 1.11.0 | ✅ live |
| React Native | `@sellwild/react-native-sdk` | npm | 1.11.0 | ✅ live |
| iOS | `SellwildSDK` | SPM, CocoaPods from the git tag (trunk has up to 1.9.0) | 1.11.0 | ✅ live |
| Android | `com.sellwild:sdk` | `s3://maven.sellwild.com/releases/` | 1.11.0 | ✅ live |

**Open follow-ups**
- iOS `load()` / Android three-call ceremony could collapse into the initializer.
