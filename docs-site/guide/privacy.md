# Privacy and consent

This page explains how the Sellwild SDK handles consent, what it stores on the device, and what it sends. Use it to fill in your App Store privacy details, your Google Play Data safety form and your privacy manifest.

The guidance here describes SDK 1.11.2. You are responsible for your app's privacy answers and disclosures. If something here doesn't match what you see, email sdk@sellwild.com.

React Native apps use the native iOS and Android SDKs underneath, so the iOS and Android sections apply to them too.

<PrivacyFlowDiagram />

## Consent

The SDK reads consent from the standard IAB keys that your consent management platform (CMP) writes. You don't pass consent to the SDK, and there is no SDK consent setting.

| Framework | Keys read (iOS `UserDefaults`, Android default `SharedPreferences`) |
|---|---|
| GDPR (IAB TCF v2) | `IABTCF_gdprApplies`, `IABTCF_TCString`, `IABTCF_PurposeConsents` |
| US state privacy (IAB GPP) | `IABGPP_HDR_GppString`, `IABGPP_GppSID` |
| US Privacy (older CCPA string) | `IABUSPrivacy_String` |

What to do:

1. Initialise your CMP at app start.
2. Let it write consent before the first Sellwild ad loads. The SDK reads the keys each time it requests an ad.
3. Don't write or edit these keys yourself; let the CMP manage them.

The advertising ID is only added to ad requests when consent allows access to device data (TCF purpose 1 consent, or GDPR doesn't apply).

## Children's apps (COPPA)

The SDK has no COPPA setting today. If your app is directed at children, or you treat some users as children, email sdk@sellwild.com before you integrate.

## Advertising IDs and App Tracking Transparency

**iOS.** The SDK never shows the App Tracking Transparency (ATT) prompt. Your app decides whether to ask.

- If the user allows tracking, the IDFA is sent in ad requests.
- If not, the IDFV (identifier for vendor) is sent instead.
- The ATT status is sent with every ad request.

You only need `NSUserTrackingUsageDescription` in `Info.plist` if your app shows the ATT prompt.

**Android.** The SDK sends the Google advertising ID in ad requests when it is available and consent allows. The request also carries the user's "limit ad tracking" setting. If the user has deleted their advertising ID, Android gives apps no usable ID.

## Location

The SDK never asks for location permission.

- **If your app already has location permission,** the SDK reads the device location and includes the coordinates in ad requests, at the precision the user allowed (precise or approximate).
- **If you pass a location** with [`setGeo`](./audience-signals#location-setgeo) or the `geo` override, it is included in ad requests.
- **When listings load** (the feed or the listings API), Sellwild's server returns the user's approximate region (state, and country in North America), estimated from the IP address. If you haven't set a location yourself, the SDK adds that region to ad requests.

## What the SDK stores on the device

| Data | iOS | Android | Why |
|---|---|---|---|
| Install ID (random, stays until the app is deleted or its data cleared) | `UserDefaults`, key `_sw_uid` | `SharedPreferences` file `sellwild_sdk`, key `_sw_uid` | Sent with SDK events so Sellwild can count unique installs |
| Your app's Sellwild settings (last good copy) | `Application Support/SellwildSDK/` | `files/sellwild/` | Lets ads start quickly and work offline |
| House-ad images | `Caches/SellwildHouseAds/` | `cache/sellwild_house/` | Avoids downloading the same image twice |
| Browser user-agent string | `UserDefaults` (bundled ad library) | May be cached by the bundled ad library | Sent in ad requests |
| Identity resolution, only when Sellwild enables it for your app | `UserDefaults`, keys starting `_sw_gc_` | `SharedPreferences` file `sellwild_sdk`, keys starting `_sw_gc_` | Stores an ID returned by an identity partner and when it was last refreshed |

Listings, feed images and queued events are kept in memory only.

**Identity resolution** (off unless Sellwild enables it for your app): the SDK sends the advertising ID, if available and allowed, to an identity partner, and adds the IDs it gets back to ad requests. If it is enabled for your app, disclose that the advertising ID is shared with a third party for advertising.

**Ad-quality scanning** (off unless Sellwild enables it for your app): a bundled scanning component checks ad creatives as they show and replaces blocked ones. It may keep its own data on the device. Email sdk@sellwild.com if you need details for your disclosures.

## What the SDK sends

All SDK traffic uses HTTPS.

**Ad requests** (to `prebid.sellwild.com`, which runs an auction with demand partners):

- App: bundle ID, store URL, app category.
- Device: type, make, model, OS and version, language, screen size, and the IP address the request comes from.
- Advertising IDs: IDFA or Google advertising ID when available and allowed; on iOS, the IDFV when there is no IDFA; ATT status and limit-ad-tracking flag.
- Location, as described in [Location](#location).
- User IDs you pass with [`setExternalUserIds`](./audience-signals#user-ids-setexternaluserids), and IDs from identity resolution if enabled.
- Consent signals from your CMP.

Demand partners receive the ad request with its consent signals.

**SDK events** (to `events.sellwild.com`): ad rendered, first ad viewed, ad click, ad error, ad blocked by scanning, and ad size or placement problems. Each event carries the install ID, a timestamp, the platform, the SDK version and your partner code. Most also carry the ad zone; error events carry the error message.

**Settings** (from `widget.sellwild.com`): the SDK downloads your app's settings. The request carries the SDK version and platform.

Sellwild's servers log ad requests and SDK events for reporting and to run the service.

The SDK also includes Google's Mobile Ads SDK, which collects data under Google's own disclosures. Account for it in your answers too.

## Apple App Privacy guidance

Use this as a starting point for the App Privacy section in App Store Connect.

| Data type | Declare when | Purpose |
|---|---|---|
| Identifiers: Device ID | Always (IDFA when allowed, otherwise IDFV; install ID) | Third-party advertising; Analytics |
| Identifiers: User ID | If you pass person-based IDs with `setExternalUserIds` | Third-party advertising |
| Location: Coarse Location | If you load listings, in the feed or with the listings API (region from IP address), if your app has location permission, or if you call `setGeo` | Third-party advertising |
| Location: Precise Location | Only if your app has precise location permission, or you pass precise coordinates with `setGeo` | Third-party advertising |
| Usage Data: Advertising Data | Always (ads shown, ad events) | Third-party advertising; Analytics |
| Usage Data: Product Interaction | Always (ad clicks) | Analytics |
| Diagnostics: Other Diagnostic Data | May apply: ad error events include the error message | Analytics |

**Used to track you.** When the user allows tracking, the IDFA is shared with demand partners for advertising. Mark Device ID (and any data you link to it) as used for tracking.

**Linked to the user.** The SDK collects no names, email addresses or account IDs. Whether data is linked to the user depends on your app, and on any IDs you pass with `setExternalUserIds`.

## Google Play Data safety guidance

| Data type | Collected and shared when | Purpose |
|---|---|---|
| Location: Approximate location | If you load listings, in the feed or with the listings API (region from IP address), with location permission, or with `setGeo` | Advertising or marketing |
| Location: Precise location | Only if your app has precise location permission, or you pass precise coordinates | Advertising or marketing |
| Device or other IDs | Always (advertising ID when allowed; install ID) | Advertising or marketing; Analytics |
| App activity: App interactions | Always (ad views and clicks) | Analytics |
| App info and performance: Diagnostics | May apply: ad error events | Analytics |

- Data is encrypted in transit (HTTPS).
- Google's Mobile Ads SDK may add the `AD_ID` permission to your merged manifest. Check your merged manifest and answer the advertising ID question to match.

## iOS privacy manifest

The SDK doesn't ship a `PrivacyInfo.xcprivacy` file today. Your app's privacy manifest should account for:

- **Required-reason API: `UserDefaults`** (`NSPrivacyAccessedAPICategoryUserDefaults`). The SDK and its bundled ad library read and write `UserDefaults` for the install ID, the IAB consent keys and the user-agent string. All of it is data only your app can access.
- **Collected data types**, as in the App Privacy table above.
- **Tracking** (`NSPrivacyTracking`) if your app tracks, for example when the IDFA is shared after the user allows tracking.
- **Tracking domains.** iOS blocks requests to domains listed in `NSPrivacyTrackingDomains` when the user hasn't allowed tracking. Adding a Sellwild domain there would stop ads for those users, so email sdk@sellwild.com before you list one.

## SKAdNetwork

SKAdNetwork lets advertisers measure app installs without the IDFA. Install campaigns often need it to bid.

1. Ask Sellwild for the `SKAdNetworkItems` list for your app.
2. Add it to `Info.plist`, alongside any identifiers you already list for other ad SDKs. List each identifier once.

The SDK sends SKAdNetwork information only when `Info.plist` has `SKAdNetworkItems` and your App Store URL is known (Sellwild sets it, or pass `appStoreUrl` in `configure` overrides).

## Related

- [Audience signals](./audience-signals): pass user IDs and location.
- [app-ads.txt](./app-ads-txt): authorise Sellwild to sell your app's ad space.
