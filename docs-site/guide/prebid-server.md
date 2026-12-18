# Prebid Server Configuration Guide

This document covers the Sellwild managed Prebid Server instance at `prebid.sellwild.com`, including how server-side auctions work, configuration reference, SSP onboarding, GDPR enforcement, telemetry, and testing.

---

## Table of Contents

1. [Overview](#overview)
2. [How Server-Side Auctions Work](#how-server-side-auctions-work)
3. [Configuration Reference](#configuration-reference)
4. [SSP Onboarding](#ssp-onboarding)
5. [Supported Bidders](#supported-bidders)
6. [GDPR Enforcement](#gdpr-enforcement)
7. [External User IDs (eids)](#external-user-ids-eids)
8. [GrowthCode Signal Resolve](#growthcode-signal-resolve)
9. [Outstream Video](#outstream-video)
10. [Boltive Ad-Quality Blocking](#boltive-ad-quality-blocking)
11. [Native Ad Format](#native-ad-format)
12. [Multi-Size Banners](#multi-size-banners)
13. [Dynamic Slot Sizing](#dynamic-slot-sizing)
14. [Auction Telemetry](#auction-telemetry)
15. [Testing](#testing)
16. [House Ads and No-Fill Handling](#house-ads-and-no-fill-handling)
17. [Troubleshooting](#troubleshooting)

---

## Overview

`prebid.sellwild.com` is a managed Prebid Server instance that runs OpenRTB 2.6 server-side auctions on behalf of Sellwild SDK integrations. As of 1.3.0, the SDK runs banner auctions through the native Prebid Mobile SDK in-process; Prebid Mobile sends a single HTTP request to Prebid Server, which fans out to all configured SSPs server-side.

**Key benefits:**

- Native device signals (IDFV / AAID, ATT status, OS version) are passed to demand directly.
- Reduces client-side JavaScript payload -- no individual bidder adapter scripts run on the device.
- Centralizes bidder timeout enforcement on the server.
- Enables server-side GDPR and consent enforcement via `regs.ext.gdpr`.
- Provides deterministic auction telemetry (response times, bid prices) via response extensions.

**Endpoint:**

```
https://prebid.sellwild.com/openrtb2/auction
```

---

## How Server-Side Auctions Work

The following diagram illustrates the OpenRTB request flow when the SDK is configured with `PrebidServerConfig`:

<AuctionFlowDiagram />

**Step-by-step:**

1. On first banner load, the SDK initializes the native Prebid Mobile SDK with the configured `accountId`, `endpoint`, and `timeout`.

2. Prebid Mobile constructs an OpenRTB 2.6 bid request and POSTs it to `prebid.sellwild.com/openrtb2/auction`. The request includes:
   - `imp[]` -- impression objects with ad unit sizes and floor prices.
   - `app{}` -- in-app traffic declaration with bundle ID and store URL.
   - `device{}` -- IDFV / AAID, OS, ATT status, and other native device signals.
   - `regs.ext.gdpr` and `user.ext.consent` -- GDPR signal and TCF v2 consent string read from `IABTCF_*` keys.

3. Prebid Server parses the request and fans out parallel OpenRTB bid requests to each configured SSP endpoint.

4. SSPs return bid responses (or no-bid) within the configured timeout window (default: 1500ms).

5. Prebid Server runs the auction logic: applies bid floors, enforces GDPR vendor consent, deduplicates bids, and selects the winning bid(s) per impression.

6. The consolidated response is returned to the client with `seatbid[]` containing winning bids and `ext.responsetimemillis` containing per-bidder latency data.

7. Prebid Mobile attaches targeting keywords (`hb_pb`, `hb_cache_id`, `hb_size`, …) to the GAM `AdManagerAdRequest`. GAM matches the line item and serves the cached creative into the native ad view.

---

## Configuration Reference

### PrebidServerConfig (SDK)

Configure Prebid Server in the SDK by setting the `prebidServer` field on `SellwildConfig`:

```kotlin
prebidServer = PrebidServerConfig(
    accountId = "acme",
    endpoint  = "https://prebid.sellwild.com/openrtb2/auction",
    bidders   = listOf("appnexus", "pubmatic", "ix", "rubicon", "openx"),
    timeout   = 1500,
),
```

| Field          | Type           | Required | Default | Description                                                                 |
|----------------|----------------|----------|---------|-----------------------------------------------------------------------------|
| `accountId`    | `String`       | Yes      | --      | Your Prebid Server account ID. This is your Sellwild partner code.          |
| `endpoint`     | `String`       | Yes      | --      | Full URL: `https://prebid.sellwild.com/openrtb2/auction`                    |
| `bidders`      | `List<String>` | Yes      | --      | Bidder codes to include in the server-side auction. Must match server config.|
| `timeout`      | `Int`          | No       | 1500    | Maximum time (ms) the server waits for SSP responses before closing auction.|
| `syncEndpoint` | `String?`      | No       | null    | Cookie sync endpoint. Derived from `endpoint` if omitted.                   |

### Server-Side Configuration

The following settings are managed on the Prebid Server instance at `prebid.sellwild.com`. They are documented here for transparency and to aid debugging. Changes to server-side configuration are made by the Sellwild ad operations team.

| Setting                          | Value / Description                                                    |
|----------------------------------|------------------------------------------------------------------------|
| `gdpr.default-value`             | `1` -- GDPR enforcement is on by default. See [GDPR Enforcement](#gdpr-enforcement). |
| `auction.timeout-ms`             | `1500` -- server-side default. Overridden by the client `timeout` field.|
| `auction.truncate-target-attr`   | `20` -- targeting key values are truncated to 20 characters.           |
| `adapters.<bidder>.enabled`      | Per-bidder enable/disable. See [Supported Bidders](#supported-bidders).|
| `cache.scheme` / `cache.host`    | Prebid Cache configuration for video/native creative caching.          |
| `metrics.type`                   | `prometheus` -- auction telemetry exported via Prometheus.             |

---

## SSP Onboarding

Adding a new SSP to your Prebid Server auction requires only your seat ID for that SSP. No server-side code changes or adapter development is needed -- Prebid Server ships with adapters for all major SSPs.

### Steps

1. **Obtain your seat ID** from the SSP. This is typically called a "publisher ID", "account ID", or "seat ID" depending on the SSP. Examples:
   - AppNexus: `placementId` (numeric, e.g., `12345678`)
   - Pubmatic: `publisherId` (string, e.g., `"156209"`)
   - Index Exchange: `siteId` (string, e.g., `"123456"`)
   - Rubicon: `accountId`, `siteId`, `zoneId` (all numeric)

2. **Provide the seat ID to the Sellwild ad operations team.** Include:
   - SSP name and bidder code (e.g., `appnexus`, `pubmatic`)
   - Your seat/account ID for that SSP
   - Any size restrictions or geo-targeting requirements

3. **Add the bidder code to your SDK configuration:**

   ```kotlin
   prebidServer = PrebidServerConfig(
       accountId = "acme",
       endpoint  = "https://prebid.sellwild.com/openrtb2/auction",
       bidders   = listOf("appnexus", "pubmatic", "ix", "rubicon", "openx", "new_ssp"),
       timeout   = 1500,
   ),
   ```

4. **Test the integration** using the curl commands in the [Testing](#testing) section. Verify the new bidder appears in `ext.responsetimemillis` in the response.

### What Sellwild Configures Server-Side

Once you provide your seat ID, the Sellwild team adds the bidder configuration to the Prebid Server account config:

```yaml
adapters:
  new_ssp:
    enabled: true
    endpoint: "https://ssp-endpoint.example.com/openrtb2"
    params:
      publisherId: "YOUR_SEAT_ID"
```

No SDK update or app release is required for server-side SSP changes.

---

## Supported Bidders

The following SSPs are available on `prebid.sellwild.com`. Use the **Bidder Code** value in your `PrebidServerConfig.bidders` list.

| SSP              | Bidder Code    | Required Params             | Notes                                    |
|------------------|----------------|-----------------------------|------------------------------------------|
| AppNexus (Xandr) | `appnexus`     | `placementId`               | Supports banner, video, native           |
| Pubmatic         | `pubmatic`     | `publisherId`, `adSlot`     | Supports banner, video                   |
| Index Exchange   | `ix`           | `siteId`                    | Banner and video                         |
| Rubicon (Magnite)| `rubicon`      | `accountId`, `siteId`, `zoneId` | Full-stack SSP                       |
| OpenX            | `openx`        | `unit`, `delDomain`         | Banner, video                            |
| TripleLift       | `triplelift`   | `inventoryCode`             | Native and display                       |
| Sharethrough     | `sharethrough`  | `pkey`                      | Native in-feed and display               |
| InMobi           | `inmobi`       | `plc`                       | Mobile-first; strong in-app demand       |
| Smaato           | `smaato`       | `publisherId`, `adspaceId`  | Mobile banner, interstitial, rewarded    |
| Yieldmo          | `yieldmo`      | `placementId`               | High-impact mobile formats               |
| Amazon TAM       | `amazontam`    | `slotId`                    | Requires Amazon Publisher Services setup |
| 33Across         | `33across`     | `siteId`, `productId`       | Viewable impression model                |
| Sovrn            | `sovrn`        | `tagid`                     | Banner, video                            |
| GumGum           | `gumgum`       | `zone`                      | In-image and in-screen formats           |
| Unruly           | `unruly`       | `siteId`                    | Outstream video                          |
| Rise (Emerse)    | `rise`         | `org`                       | Display and video                        |
| Criteo           | `criteo`       | `zoneId`                    | Retargeting demand                       |
| MediaNet         | `medianet`     | `cid`, `crid`               | Contextual demand                        |

To request a bidder not listed here, contact the Sellwild ad operations team with the bidder code from the [Prebid Server bidder list](https://docs.prebid.org/prebid-server/developers/add-new-bidder-go.html).

---

## GDPR Enforcement

### How It Works

`prebid.sellwild.com` is configured with `gdpr.default-value: 1`. This means:

- **When `regs.ext.gdpr` is absent from the bid request:** GDPR enforcement is applied by default. The server treats the request as if it originated from a GDPR-regulated region.
- **When `regs.ext.gdpr` is set to `1`:** GDPR enforcement is explicitly enabled. The server checks `user.ext.consent` for a valid TCF v2 consent string and suppresses bidders that do not have vendor consent.
- **When `regs.ext.gdpr` is set to `0`:** GDPR enforcement is explicitly disabled. All configured bidders receive the bid request.

### How the SDK Passes Consent

The native Prebid Mobile SDK reads the standard IAB TCF v2 storage keys (`IABTCF_TCString`, `IABTCF_gdprApplies`, …) that your CMP writes to platform storage (`SharedPreferences` on Android, `NSUserDefaults` on iOS). It then injects them into the OpenRTB request before sending it to Prebid Server:

```json
{
  "regs": {
    "ext": {
      "gdpr": 1
    }
  },
  "user": {
    "ext": {
      "consent": "BOJ/P2HOJ/P2HABABMAAAAAZ+A=="
    }
  }
}
```

- `regs.ext.gdpr` -- integer flag (0 or 1) indicating whether GDPR applies.
- `user.ext.consent` -- the IAB TCF v2 consent string read from `IABTCF_TCString`.

### Implications for Mobile Apps

If your CMP has not collected consent before the first auction runs, Prebid Mobile sends the request **without** a consent string. Because `gdpr.default-value` is `1`, Prebid Server then treats the request as subject to GDPR and bidders that require TCF consent will not receive it.

**Result:** In GDPR regions, auctions may return no bids unless consent is collected and persisted before the banner loads.

**Mitigation strategies:**

- **Use a TCF v2-compliant CMP** -- OneTrust, Didomi, Usercentrics, and similar SDKs all write the IABTCF_* keys natively. Prebid Mobile picks them up automatically.
- **Delay banner mount until consent is collected** -- gate `<SellwildBanner>` (or its native equivalent) behind your CMP completion callback so the first auction includes the consent string.
- **Non-GDPR regions** -- If your app serves only non-GDPR regions, set `gdprApplies = false` in your CMP or test with `"regs": { "ext": { "gdpr": 0 } }` using the curl commands below.

---

## External User IDs (eids)

Authenticated universal IDs (UID2, ID5, LiveRamp RampID, …) restore addressability lost to IDFA deprecation and materially lift CPMs. They are minted from the user's email / login / consent — which only your app holds — so **the SDK cannot generate them. You supply the ID(s); the SDK emits them as OpenRTB `user.ext.eids`.** This is required partner wiring: Sellwild provides the rail, you provide the IDs.

### How the SDK Passes eids

Set the IDs **once per user session** via the native SDK, after configuration and before the first ad load. Prebid Mobile does **not** persist eids across app restarts — re-set them each launch after you resolve the user's identity.

**iOS**

```swift
import SellwildSDK

SellwildPrebidMobile.setExternalUserIds([
    SellwildEid(source: "uidapi.com",   uids: [SellwildEidUID(id: uid2Token, atype: 3)]),
    SellwildEid(source: "id5-sync.com", uids: [SellwildEidUID(id: id5Id, atype: 1, ext: ["linkType": 2])]),
])
```

**Android**

```kotlin
import com.sellwild.sdk.SellwildPrebidMobile
import com.sellwild.sdk.SellwildEid
import com.sellwild.sdk.SellwildEidUid

SellwildPrebidMobile.setExternalUserIds(listOf(
    SellwildEid("uidapi.com",   listOf(SellwildEidUid(uid2Token, atype = 3))),
    SellwildEid("id5-sync.com", listOf(SellwildEidUid(id5Id, atype = 1, ext = mapOf("linkType" to 2)))),
))
```

The SDK serializes these into the bid request:

```json
{
  "user": {
    "ext": {
      "eids": [
        { "source": "uidapi.com",   "uids": [{ "id": "…", "atype": 3 }] },
        { "source": "id5-sync.com", "uids": [{ "id": "…", "atype": 1, "ext": { "linkType": 2 } }] }
      ]
    }
  }
}
```

Pass an empty array/list to clear the IDs (e.g. on logout). React Native bridges are pending — these APIs are native iOS/Android today.

### `atype` (OpenRTB agent type)

| Value | Meaning |
|-------|---------|
| 1     | Cookie / web |
| 2     | In-app device ID (IFA/DPID) |
| 3     | Person-based (authenticated — most universal IDs) |

Use the value your ID provider specifies; for an authenticated login-based ID, `3` is typical.

### Server-Side eid Permissions

`prebid.sellwild.com` forwards eids to all bidders by default. If a bidder must be explicitly granted (or restricted) access to a given eid source, the Sellwild ad operations team configures `ext.prebid.data.eidpermissions` in the account config — analogous to [SSP Onboarding](#ssp-onboarding). Verify eids reach bidders by inspecting a debug auction's resolved request for `user.ext.eids`.

### Who Supplies What

- **You (partner):** authenticated IDs (UID2 / ID5 / RampID) — the SDK cannot mint them.
- **Sellwild (SDK-resolved):** device-graph IDs via **[GrowthCode Signal Resolve](#growthcode-signal-resolve)** — the SDK resolves and merges these for you; your `setExternalUserIds` still win on conflict.

---

## GrowthCode Signal Resolve

**GrowthCode Signal Resolve** is the SDK-resolved counterpart to partner-supplied eids: when enabled, the SDK syncs with GrowthCode, persists the returned **GCID**, and merges GrowthCode's returned eids into every native Prebid auction. **OFF by default**, controlled entirely from the CMS — no app release to enable/disable. Wired identically across iOS, Android, and React Native; the platform-neutral logic (request/parse/merge/throttle) lives in `@sellwild/sdk-core` (`growthcode.ts`) for a future web build.

### How it works

1. On the first ad load of a launch (once per launch, throttled), the SDK POSTs to `{endpoint}?pid={partnerId}&u={syncUrl}` with a form body carrying any stored `gcid`, the publisher host `h`, and — subject to the MAID policy — the device advertising id.
2. GrowthCode returns `gc_id` (persisted on device) and `eb` (a serialized EID blob). The SDK parses `eb` and injects the eids through the same `user.ext.eids` rail as partner-supplied eids.
3. **Merge:** GrowthCode eids are combined with your `setExternalUserIds` eids; **on a source conflict your explicitly-set eids win**.
4. **Throttle:** GrowthCode is called only when there is **no stored GCID** or when **`GROWTHCODE_TTL_HOURS` (default 48)** have elapsed. Inside the window the SDK re-injects the **cached** eids with no billed call.

### Enabling

Remote-first (CMS), with an optional per-field local override (precedence: **local → remote `GROWTHCODE_*` → default**):

| Remote key | Local field (`growthCode.*`) | Purpose |
|---|---|---|
| `GROWTHCODE_ENABLED` / `_BY_ZONE` | `enabled` | master on/off (global forces on; else per-zone map) |
| `GROWTHCODE_PARTNER_ID` | `partnerId` | the `pid` — **required** |
| `GROWTHCODE_ENDPOINT` | `endpoint` | sync endpoint (default `https://ids.api.gcprivacy.id/v4/sync/api`) |
| `GROWTHCODE_SYNC_URL` | `syncUrl` | publisher domain sent as `u`/`h` |
| `GROWTHCODE_SEND_MAID` | `sendMaid` | send device id when available; **off = skip signal-less calls** |
| `GROWTHCODE_TTL_HOURS` | `ttlHours` | min hours between billed syncs (default 48) |

### MAID policy (IDFA / GAID)

The SDK never prompts for the device advertising id and takes on none of the host app's ad-tracking regulatory surface:

- **iOS** reads only the IDFA the system already grants (no `requestTrackingAuthorization`; zeroed id when ATT isn't authorized → treated as "no device id").
- **Android** reads the GAID by **reflection** with **no added Play Services dependency**; absent the client, there's simply no GAID. Limit-ad-tracking is respected.
- **`GROWTHCODE_SEND_MAID` off** → the call is **skipped entirely** for devices with no usable id (GrowthCode bills per call). On → the call runs without a MAID.

### Server-side

No stored-impression change is required — GrowthCode eids ride the **existing** auction (unlike the native ad *format*, which needs its own stored imp). Which bidders receive which eid sources is still governed by `ext.prebid.data.eidpermissions` as for any eid.

---

## Outstream Video

The SDK supports **outstream (in-banner) video** in the standard banner slot (e.g. 300×250) — autoplay muted, plays when in view. It is **off by default** and toggled entirely from remote config, so you enable or disable it per zone from the CDN with **no app release**.

### Enabling

Set in the remote config the SDK reads:

```json
{ "VIDEO_ENABLED": true }
```

or per placement:

```json
{ "VIDEO_ENABLED_BY_ZONE": { "43": true } }
```

When enabled, the SDK requests a multiformat (banner + video) impression; when off, the impression is banner-only (unchanged). Precedence mirrors `AD_STACK`: global flag, then per-zone.

### Rendering depends on the ad stack

| `AD_STACK` | Renders via | Extra setup |
|---|---|---|
| `prebidOnly` (default) | Prebid's own renderer | **None** — Prebid plays the outstream video itself, no GAM |
| `both` | GAM | **A GAM outstream line item / renderer is required** |

On `both` zones, provision the GAM outstream creative **before** flipping `VIDEO_ENABLED` — otherwise a winning video bid can win the auction but fail to render (a lost impression). On `prebidOnly` zones, no GAM setup is needed.

### SDK video parameters (defaults)

mp4 · VAST 2.0–4.0 · autoplay sound-off · OMID + MRAID (no VPAID) · in-banner placement · standalone plcmt · 5–30s duration.

### Requirements

- An SDK version that ships outstream video.
- SSPs in the auction must have **active video seats** (same demand-activation reality as banner).

---

## Boltive ad-quality blocking

The SDK bundles the [Boltive](https://www.boltive.com/) mobile SDK (iOS `Boltive` 1.3.12, Android `com.boltive:boltive-sdk` 1.4.19). When enabled, Boltive watches each rendered banner's creative WebView and **blanks a creative it flags** (malware, auto-redirects, offensive content). It's **off by default** and controlled entirely from remote config.

When Boltive blocks a creative in a `SellwildAdView` slot (standalone or inside `SellwildFeedView`), the SDK:

1. Hides the blanked creative and shows the house backdrop (when house ads are configured).
2. Emits an `adBlocked` analytics event. The label is the zone; the action is the winning bidder on `prebidOnly`, or `gam`.
3. Calls `sellwildAdView(_:didBlockAdForZoneId:)` (iOS), `Listener.onAdBlocked` (Android), or `onBlocked` (RN `SellwildBanner`).
4. Re-auctions if the refresh cap still has budget. The reload counts against `AD_REFRESH_MAX(_MOBILE)`.

Boltive covers both `both`/`gamOnly` (GAM-rendered) and `prebidOnly` (Prebid-rendered) banners. Native ads render in SDK views, so they aren't monitored.

**Keys (remote config / CDN):**

| Key | Type | Default | Meaning |
|---|---|---|---|
| `MOBILE_BOLTIVE_ENABLED` | bool | `false` | Master switch. |
| `MOBILE_BOLTIVE_ENABLED_IOS` / `_ANDROID` | bool, or `"on"` / `"off"` | unset | Platform override. Off turns Boltive off on that platform even if other keys are on. On turns it on everywhere on that platform. Blank (the CMS default) means unset. |
| `MOBILE_BOLTIVE_ENABLED_BY_ZONE` | `{zoneId: bool}` | unset | Per-zone opt-in when the master switch is off. |
| `MOBILE_BOLTIVE_CLIENT_ID` | string | unset | Boltive client id. Required: Boltive stays off without it. |
| `MOBILE_BOLTIVE_SAMPLE_RATE` | number 0–1 | `1` | Share of renders monitored. |
| `MOBILE_BOLTIVE_MAX_PER_SESSION` | int | `0` (unlimited) | Monitored renders per app launch. |
| `MOBILE_BOLTIVE_MAX_PER_SLOT` | int | `0` (unlimited) | Monitored renders per ad view, including refreshes. |

```json
{
  "MOBILE_BOLTIVE_ENABLED": true,
  "MOBILE_BOLTIVE_CLIENT_ID": "<client id from Boltive>",
  "MOBILE_BOLTIVE_SAMPLE_RATE": 0.5,
  "MOBILE_BOLTIVE_MAX_PER_SESSION": 200
}
```

The caps are checked first, then the sample roll. Only monitored renders count toward the caps.

**If your app already uses Boltive:**

- **No runtime conflict.** Boltive has no shared singleton or global setup: each `BoltiveMonitor` is its own instance with its own client id, and it only attaches to the banner views it's given. Your monitors watch your banners and ours watch Sellwild's, each reported under its own Boltive account. Neither SDK swizzles or hooks global WebView behavior.
- **Use one copy of the binary:**
  - **CocoaPods:** the SDK depends on `Boltive` `>= 1.3.12, < 2.0`, so your own `pod 'Boltive'` resolves to the same single pod.
  - **SPM:** Boltive has no Swift package, so the SDK ships it as a binary target. If you also embed `Boltive.xcframework` by hand or through CocoaPods, Xcode sees two copies. Install SellwildSDK through CocoaPods instead.
  - **Gradle:** the SDK depends on `com.boltive:boltive-sdk`, so Gradle dedupes it with yours and the higher version wins. If you vendor Boltive as a local AAR (`files("libs/…")`), switch to the Maven coordinate to avoid duplicate classes.

> **Caps limit coverage, not just cost.** Boltive checks a creative **after it renders**; it doesn't filter bids before the auction. A render that isn't monitored (sampled out or over a cap) isn't protected. To keep known-bad demand out of the auction, use the Prebid Server ORTB2 blocking module (`badv` / `bcat` / `battr`) as well.

---

## Native Ad Format

The SDK supports the **Prebid native ad format**. Unlike banner/outstream (auto-rendered by the fork), native returns raw **assets** — title, body, icon, main image, CTA, sponsoredBy — which the SDK lays out into a default template (icon + title + sponsoredBy / main media / body + CTA) and registers for impression + click tracking. It is **off by default** and toggled from remote config with **no app release**.

### Enabling

```json
{ "NATIVE_ENABLED": true }
```

or per placement:

```json
{ "NATIVE_ENABLED_BY_ZONE": { "acme-mobile-ios": true } }
```

Precedence mirrors `AD_STACK` / `VIDEO_ENABLED`: global flag, then per-zone.

### Rendering depends on the ad stack

| `AD_STACK` | Behavior |
|---|---|
| `prebidOnly` | Native renders — the SDK fetches demand and lays out the assets itself, no GAM. |
| `both` / `gamOnly` | Native is **ignored**; the zone falls through to a banner. A GAM-rendered native creative needs GAM native line items + a `GADNativeAd` renderer (ad-ops) and is out of scope. |

Native only takes effect on `prebidOnly` zones.

### Assets requested

title (≤90 chars) · icon image · **main image at ~1.91:1** (landscape, for a predictable height) · sponsoredBy · body (≤140 chars) · CTA text · impression event tracker. The server-side stored request must offer these assets.

### Height cap

Native has no protocol max-height (the image asset carries only `w/h/wmin/hmin`, and total height is a function of layout, not the bid), so the SDK enforces a **render-side cap** — remote-config, per-zone:

```json
{ "NATIVE_MAX_HEIGHT": 300 }
```
```json
{ "NATIVE_MAX_HEIGHT_BY_ZONE": { "acme-mobile-ios": 360 } }
```

Unset defaults to the placement slot height, so the view is always bounded. Under the cap the **main image absorbs the squeeze** while title / sponsoredBy / body / CTA keep their size — a tight cap never clips the CTA. On React Native the slot **tracks the rendered height automatically** (see [Dynamic Slot Sizing](#dynamic-slot-sizing)), so a cap larger than the slot renders taller with no extra wiring.

### Requirements

- An SDK version that ships the native format (1.5+).
- SSPs with **active native seats**.
- The placement resolved to `prebidOnly`.

---

## Multi-Size Banners

A placement can request more than one banner size in a single auction so demand falls back to a smaller creative when the primary doesn't fill — e.g. no 300×250 → take 320×50. It is one unified auction: bidders bid on whichever sizes they have, the best net bid wins, and that size renders.

### Enabling

```json
{ "BANNER_SIZES": ["300x250", "320x50"] }
```

or per placement:

```json
{ "BANNER_SIZES_BY_ZONE": { "acme-mobile-ios": ["300x250", "320x50"] } }
```

The placement **primary** (the `AdSize` the host passes to the ad view) is always requested and always first; `BANNER_SIZES` entries are additional. Accepts `"WxH"` strings or `[w,h]` pairs; per-zone overrides global.

**What a zone ID is.** The keys ending in `_BY_ZONE` are keyed by zone ID: the ad slot ID the app config gives each placement, from `MOBILE_ZID_IOS` / `MOBILE_ZID_ANDROID` (or the shared `MOBILE_ZID`), for example `acme-mobile-ios`. It is also the Prebid Server stored imp ID. iOS and Android have different zone IDs, so a `_BY_ZONE` entry can also set one platform apart. An app with a single placement per platform can use the global key instead.

**Tablet sizes (1.10.0+).** `BANNER_SIZES_TABLET` has the same shape as `BANNER_SIZES` and applies only on tablets: iPad on iOS, a smallest screen width of 600dp or more on Android (React Native follows the platform). On a tablet it replaces both `BANNER_SIZES` and `BANNER_SIZES_BY_ZONE` when set; when it isn't set, tablets use the normal keys. Use it for sizes that need room, such as 300×600, so phones don't reserve that space:

```json
{ "BANNER_SIZES_TABLET": ["300x600", "336x280", "300x250", "320x50"] }
```

Older SDK versions ignore it. Sizes the app sends override the size list in the Prebid Server stored imp, so no server change is needed to offer them.

### Applies to all three stacks

| Stack | How sizes are applied |
|---|---|
| `both` / `gamOnly` | GAM `validAdSizes` / `setAdSizes` — the solid path; GAM line items + AdX fill the fallback sizes. |
| `both` (Prebid bid) | Additional sizes attached to the Prebid `BannerAdUnit` so SSPs bid every size. |
| `prebidOnly` | Additional sizes attached to the rendering `BannerView`. |

The GAM path is well-supported; the Prebid-bid and `prebidOnly` multi-size calls depend on the shaded fork's `addAdditionalSize` API (isolated in `SellwildAdSizes`, verify-on-build).

### Slot sizing

With multiple sizes the rendered size varies by which size wins, and the **container around the ad view** has to follow it, or a bigger creative clips. Who does that depends on the surface:

| Surface | Follows the winning size? |
|---------|---------------------------|
| `SellwildFeedView` ad rows, Android | Yes: the ad view is `WRAP_CONTENT` and `onAdResize` re-measures the row. |
| `SellwildFeedView` ad rows, iOS | Yes, from 1.10.0: the row starts at the primary size and follows `didRenderWithSize` (`AdRowCell` in `SellwildFeedView.swift`, via `SellwildAdSizes.feedSlotSize`). Earlier iOS versions lock the ad to the primary size, so a bigger creative clips; only offer them sizes no bigger than the primary. |
| `<SellwildBanner>` (React Native) | Yes, automatically (see below). |
| A `SellwildAdView` the host places itself | Only if the host resizes its container from `didRenderWithSize` / `onAdResize`. |

The feed's other resize, swapping a full-width listing card in when an ad doesn't fill, is separate: it switches the row between the fixed ad slot and the card, and on its own never fits the slot to a creative. Inside the ad view itself, GAM resizes in `both`/`gamOnly` and the `BannerView` renders the winning size in `prebidOnly`.

---

## Dynamic Slot Sizing

Ads that don't render at a fixed banner size — a multi-size fallback creative, an outstream video, or the capped native template — would otherwise clip (too tall) or leave whitespace (too short) in a fixed slot. The native `SellwildAdView` reports its **rendered size** on every render:

- **iOS** — `SellwildAdViewDelegate.sellwildAdView(_:didRenderWithSize:)`
- **Android** — `SellwildAdView.Listener.onAdResize(adView, width, height)`

Native hosts resize their container from this callback. **React Native handles it automatically:** the bridge forwards an `onAdResize` event and `<SellwildBanner>` tracks the size in state, so the slot grows/shrinks to the actual creative with no app code.

**No-clip baseline.** The slot starts at the **bounding box of the requested size set** — `max(width) × max(height)` across the primary and any `BANNER_SIZES` fallbacks — not the primary alone. Fallbacks can be *wider* than the primary (a `320×50` fallback in a `300×250` request: 320 > 300) or taller, so reserving the bounding box guarantees no clip in any dimension before/without the resize callback (`SellwildAdSizes.boundingSize` on native; computed in JS on RN). The callback then reports the **actual** size so the slot can tighten.

Reported size by path: `both`/`gamOnly` → the winning GAM creative size; native → the capped template height; `prebidOnly` banner → the winning creative's size (iOS reports the winning bid's `w`/`h`; Android reports the rendered creative size), so the slot tightens to it. `SellwildFeedView` ad rows use this callback themselves (Android always; iOS from 1.10.0), so feed hosts need no code; see **Slot sizing** above.

**Bids without a size (1.8.1+).** Some bidders omit `w`/`h`. For those renders the SDK reports the placement's **primary** size instead of 0×0, so a host that sizes its slot from the callback never collapses it. Each time this happens it emits an **`adSizeMissing`** analytics event (`label` = zone, `action` = the bidder from `hb_bidder`, or `unknown`).

---

## Auction Telemetry

### Response Extensions

Every auction response from `prebid.sellwild.com` includes telemetry data in the `ext` object:

```json
{
  "seatbid": [...],
  "ext": {
    "responsetimemillis": {
      "appnexus": 120,
      "pubmatic": 85,
      "ix": 210,
      "rubicon": 0,
      "openx": 145
    },
    "tmaxrequest": 1500,
    "prebid": {
      "auctiontimestamp": 1714400000000
    }
  }
}
```

| Field                           | Description                                                        |
|---------------------------------|--------------------------------------------------------------------|
| `ext.responsetimemillis.<bidder>`| Time in ms each bidder took to respond. `0` = timed out or error. |
| `ext.tmaxrequest`               | The effective timeout used for this auction.                       |
| `ext.prebid.auctiontimestamp`   | Unix timestamp (ms) of when the auction was processed.             |

### Monitoring Bid Prices

Winning bid prices are returned in `seatbid[].bid[].price` (CPM in USD):

```json
{
  "seatbid": [
    {
      "seat": "appnexus",
      "bid": [
        {
          "id": "1",
          "impid": "imp-1",
          "price": 2.50,
          "adm": "<creative markup>",
          "w": 300,
          "h": 250
        }
      ]
    }
  ]
}
```

### Key Metrics to Track

| Metric                        | How to Derive                                                      | Healthy Range       |
|-------------------------------|--------------------------------------------------------------------|---------------------|
| Auction fill rate             | Requests with at least one `seatbid` / total requests              | 60--90% (varies)    |
| Average winning CPM           | Mean of `seatbid[].bid[].price` across filled auctions             | $0.50--$5.00        |
| Bidder timeout rate           | Count of `responsetimemillis` values = 0 / total bidder calls      | < 5%                |
| P95 server response time      | 95th percentile of total auction response latency                  | < 500ms             |
| Average bidder response time  | Mean of `responsetimemillis` per bidder                            | < 200ms             |

### Prometheus Metrics

`prebid.sellwild.com` exports Prometheus metrics. Contact the Sellwild team for access to the metrics endpoint or Grafana dashboards if you require real-time monitoring.

---

## Testing

### Verify the Endpoint

Confirm the Prebid Server endpoint is reachable:

```bash
curl -s -o /dev/null -w "%{http_code}" https://prebid.sellwild.com/openrtb2/auction
```

Expected output: `400` (the server rejects empty requests but confirms it is running).

### Send a Test Auction Request

The following curl command sends a minimal OpenRTB bid request to `prebid.sellwild.com` with a 300x250 banner impression:

```bash
curl -s -X POST https://prebid.sellwild.com/openrtb2/auction \
  -H "Content-Type: application/json" \
  -d '{
    "id": "test-request-001",
    "imp": [
      {
        "id": "imp-1",
        "banner": {
          "w": 300,
          "h": 250
        },
        "ext": {
          "prebid": {
            "bidder": {
              "appnexus": {
                "placementId": 13144370
              }
            }
          }
        }
      }
    ],
    "app": {
      "bundle": "com.acme.app",
      "storeurl": "https://play.google.com/store/apps/details?id=com.acme.app",
      "publisher": {
        "id": "acme"
      }
    },
    "device": {
      "ua": "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36",
      "ip": "203.0.113.1",
      "os": "android",
      "osv": "13"
    },
    "tmax": 1500
  }' | python3 -m json.tool
```

### Expected Response Structure

A successful auction returns HTTP 200 with a JSON body:

```json
{
  "id": "test-request-001",
  "seatbid": [
    {
      "seat": "appnexus",
      "bid": [
        {
          "id": "bid-abc123",
          "impid": "imp-1",
          "price": 1.85,
          "adm": "<div><!-- creative markup --></div>",
          "w": 300,
          "h": 250,
          "crid": "98765"
        }
      ]
    }
  ],
  "cur": "USD",
  "ext": {
    "responsetimemillis": {
      "appnexus": 95
    },
    "tmaxrequest": 1500
  }
}
```

If no bidders return a bid, `seatbid` will be an empty array or absent from the response.

### Test Multiple Bidders

Include multiple bidders in a single request:

```bash
curl -s -X POST https://prebid.sellwild.com/openrtb2/auction \
  -H "Content-Type: application/json" \
  -d '{
    "id": "test-multi-bidder-001",
    "imp": [
      {
        "id": "imp-1",
        "banner": {
          "w": 300,
          "h": 250
        },
        "ext": {
          "prebid": {
            "bidder": {
              "appnexus": { "placementId": 13144370 },
              "pubmatic": { "publisherId": "156209", "adSlot": "slot1" },
              "ix": { "siteId": "123456" }
            }
          }
        }
      }
    ],
    "app": {
      "bundle": "com.acme.app",
      "storeurl": "https://play.google.com/store/apps/details?id=com.acme.app",
      "publisher": {
        "id": "acme"
      }
    },
    "device": {
      "ua": "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36",
      "ip": "203.0.113.1",
      "os": "android",
      "osv": "13"
    },
    "tmax": 1500
  }' | python3 -m json.tool
```

Check `ext.responsetimemillis` in the response to verify each bidder was reached.

### Test with GDPR Consent

Verify that GDPR enforcement works correctly by sending a request with explicit consent signals:

```bash
curl -s -X POST https://prebid.sellwild.com/openrtb2/auction \
  -H "Content-Type: application/json" \
  -d '{
    "id": "test-gdpr-001",
    "imp": [
      {
        "id": "imp-1",
        "banner": { "w": 320, "h": 50 },
        "ext": {
          "prebid": {
            "bidder": {
              "appnexus": { "placementId": 13144370 }
            }
          }
        }
      }
    ],
    "app": {
      "bundle": "com.acme.app",
      "publisher": { "id": "acme" }
    },
    "regs": {
      "ext": {
        "gdpr": 1
      }
    },
    "user": {
      "ext": {
        "consent": "BOJ/P2HOJ/P2HABABMAAAAAZ+A=="
      }
    },
    "tmax": 1500
  }' | python3 -m json.tool
```

To test GDPR blocking, send `"gdpr": 1` without a consent string. Bidders requiring consent should return no bids.

### Test with a Mobile Banner Size

Verify a 320x50 mobile banner auction:

```bash
curl -s -X POST https://prebid.sellwild.com/openrtb2/auction \
  -H "Content-Type: application/json" \
  -d '{
    "id": "test-mobile-banner-001",
    "imp": [
      {
        "id": "imp-1",
        "banner": {
          "w": 320,
          "h": 50,
          "format": [
            { "w": 320, "h": 50 }
          ]
        },
        "ext": {
          "prebid": {
            "bidder": {
              "appnexus": { "placementId": 13144370 }
            }
          }
        }
      }
    ],
    "app": {
      "bundle": "com.acme.app",
      "storeurl": "https://play.google.com/store/apps/details?id=com.acme.app",
      "publisher": { "id": "acme" }
    },
    "device": {
      "ua": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)",
      "os": "ios",
      "osv": "17.0"
    },
    "tmax": 1500
  }' | python3 -m json.tool
```

---

## House Ads and No-Fill Handling

When no SSP returns a bid (a "no-fill"), the SDK falls back through the following chain:

1. **Prebid Server auction** -- if configured via `PrebidServerConfig`, Prebid Mobile sends the S2S request. If `seatbid` is empty, Prebid Mobile reports no demand.

2. **GAM passback** -- if `gamTag` is set in `SellwildConfig`, the Google Mobile Ads SDK requests the GAM ad unit. GAM can be configured with house ad line items that fill at a $0.00 CPM floor.

3. **House ad backdrop** -- if `MOBILE_HOUSE_AD_ENABLED` is on, the SDK shows the house creative configured via `MOBILE_HOUSE_AD_*` (per zone, then per size, then app-wide). In the native feed, an MREC slot with no configured image can fall back to a Sellwild listing. See [Configuration → House ads](./configuration#house-ads-mobile).

4. **Blank slot** -- if all of the above return empty, the ad slot renders as transparent and keeps its declared dimensions.

### Configuring House Ads

To ensure a house ad always fills when programmatic demand is unavailable:

- **In GAM:** Create a "House" line item with priority 16, $0.00 CPM, and assign a house creative. Target it to the same ad unit path used in `gamTag`.
- **Via remote config:** Set the `MOBILE_HOUSE_AD_*` keys in the CMS. No app release is needed. See [Configuration → House ads](./configuration#house-ads-mobile).

### Controlling Refresh on No-Fill

The SDK respects `maxFailedAuctions` in `SellwildConfig` (default: 3; CDN key `MAX_FAILED_AUCTIONS`). After three failed auctions in a row on an ad slot (no bids, no connection, or a bid request timeout), the SDK stops refreshing that slot to save bandwidth and battery. A creative that won but failed to render doesn't count. A render, `load()`, or the view returning to the window after being detached starts the count again; `0` turns the cap off. Enforced since 1.11.1: before that the value was read but Prebid kept refreshing a failing slot every interval.

```kotlin
SellwildConfig(
    partnerCode = "acme",
    maxFailedAuctions = 5,           // Allow more retries before stopping
    adRefreshIntervalMs = 45_000L,   // Slow down refresh rate
)
```

---

## Troubleshooting

### GDPR Blocking -- No Bids in European Regions

**Symptom:** Auctions return empty `seatbid` for users in EU/EEA countries, but fill normally in the US.

**Cause:** `prebid.sellwild.com` has `gdpr.default-value: 1`. Without a TCF consent string in the request, bidders that require consent will not bid.

**Resolution:**
1. Verify your request includes `regs.ext.gdpr` and `user.ext.consent` by testing with curl (see [Testing](#testing)).
2. If using a native CMP, ensure consent is collected and the `IABTCF_*` keys are written before the first banner auction runs.
3. For testing, send `"regs": { "ext": { "gdpr": 0 } }` to confirm bids return when GDPR is not enforced. Do not ship this override to production for EU traffic.

### DNS Errors on Rubicon or Index Exchange with Test IDs

**Symptom:** `ext.responsetimemillis` shows `0` for `rubicon` or `ix`, and server logs show DNS resolution failures.

**Cause:** Rubicon and Index Exchange use account-specific endpoints derived from your seat IDs (e.g., `{accountId}-ssp.rubiconproject.com`). When using placeholder or test seat IDs, the derived hostname does not exist in DNS.

**Resolution:**
1. Replace test seat IDs with your production IDs from Rubicon/IX.
2. Verify the bidder endpoint resolves: `dig +short {accountId}-ssp.rubiconproject.com`
3. If you do not have a production account with these SSPs, remove them from the `bidders` list until onboarding is complete.

### No Fill -- All Bidders Time Out

**Symptom:** `ext.responsetimemillis` shows `0` for all bidders. `seatbid` is empty.

**Possible causes:**
- **Network connectivity:** The Prebid Server instance cannot reach SSP endpoints. This is a server-side issue -- contact the Sellwild team.
- **Invalid seat IDs:** Bidders reject requests with unrecognized account IDs. They may return HTTP 204 (no content) or an error before the timeout.
- **Timeout too low:** If `timeout` is set below 500ms, slow bidders will be cut off. Increase to 1500ms.
- **Request validation failure:** The OpenRTB request may be missing required fields. Check that `app.bundle` and `app.publisher.id` are set.

**Debugging steps:**
1. Test with a known-good bidder and placement ID (e.g., AppNexus test placement `13144370`).
2. Increase timeout to 3000ms temporarily.
3. Add `"test": 1` to the OpenRTB request root to enable test mode (bidders return synthetic bids).

### No Fill -- Bidders Respond but Do Not Bid

**Symptom:** `ext.responsetimemillis` shows non-zero values (bidders were reached), but `seatbid` is empty.

**Possible causes:**
- **Floor prices too high:** Your `floorMultiplier` in `SellwildConfig` or ad unit floors may be above the market clearing price.
- **Geo-targeting mismatch:** The `device.ip` or `device.geo` in the request maps to a region the SSP does not serve.
- **Ad size not supported:** Some SSPs do not support all IAB sizes. Verify the `banner.w` and `banner.h` values are standard sizes.
- **App bundle not recognized:** Some SSPs have allowlists. Confirm your `app.bundle` is registered with the SSP.

### SDK Reports "Prebid Server Unreachable"

**Symptom:** The `onError` callback fires with a network error when `PrebidServerConfig` is set.

**Steps:**
1. Verify the endpoint URL is correct: `https://prebid.sellwild.com/openrtb2/auction`
2. Test reachability from the device: open `https://prebid.sellwild.com` in the device browser.
3. Check for corporate firewalls or VPNs that may block the domain.
4. Verify the device has an active internet connection.

### High Bidder Latency

**Symptom:** `ext.responsetimemillis` shows values above 500ms for certain bidders, causing slow ad load times.

**Resolution:**
1. Review which bidders are slow. If a bidder consistently exceeds 300ms, consider removing it to improve user experience.
2. Reduce the `timeout` value to cap auction duration (e.g., 1000ms instead of 1500ms). Bidders that do not respond within the timeout are excluded.
3. Reduce the number of bidders. Each additional bidder adds marginal latency to the server-side fan-out.

### Prebid Mobile reports "Bidder timeout" or "No bids"

**Cause:** The OpenRTB request reached Prebid Server but no SSP returned a usable bid before `timeout` elapsed.

**Resolution:**
1. Inspect Prebid Mobile logs in Xcode console / `adb logcat` for the per-bidder response times.
2. Increase `timeout` modestly (e.g., 1500 → 1800 ms) if upstream latency is high.
3. Verify the bidder list in `PrebidServerConfig.bidders` matches what is enabled on the server side for your `accountId`.
