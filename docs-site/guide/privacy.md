# Privacy and consent

Use this page to fill in your App Store privacy details, your Google Play Data safety form and your privacy manifest. It describes SDK 1.15.0. Your app's privacy answers are your responsibility; if something here doesn't match what you see, email sdk@sellwild.com.

React Native apps run the native iOS and Android SDKs, so the iOS and Android details apply to them too.

<PrivacyFlowDiagram />

## Consent

The SDK reads consent from the standard IAB keys that your consent management platform (CMP) writes. There is no SDK consent setting.

| Framework | Keys read (iOS `UserDefaults`, Android default `SharedPreferences`) |
|---|---|
| GDPR (IAB TCF v2) | `IABTCF_gdprApplies`, `IABTCF_TCString`, `IABTCF_PurposeConsents` |
| US state privacy (IAB GPP) | `IABGPP_HDR_GppString`, `IABGPP_GppSID` |
| US Privacy (older CCPA string) | `IABUSPrivacy_String` |

1. Start your CMP at app launch, so it writes consent before the first Sellwild ad loads.
2. Let the CMP manage these keys; don't write them yourself. Each ad request uses their current values.

The advertising ID (IDFA or Google advertising ID) goes into ad requests only when consent allows access to device data: the CMP records TCF purpose 1 consent, or GDPR doesn't apply (or isn't set) and the CMP hasn't recorded a refusal.

## Children's apps (COPPA)

The SDK has no COPPA setting. If your app is directed at children, or you treat some users as children, email sdk@sellwild.com before you integrate.

## Advertising IDs

**iOS.** The SDK never shows the App Tracking Transparency (ATT) prompt; your app decides whether to ask. Add `NSUserTrackingUsageDescription` to `Info.plist` only if your app asks.

- If the user allows tracking, ad requests carry the IDFA.
- Otherwise they carry the IDFV (identifier for vendor) instead.
- Every ad request carries the ATT status.

**Android.** Ad requests carry the ID that Google Play services returns, with the user's limit-ad-tracking setting. The SDK doesn't remove the ID when limit ad tracking is on. On Android 12 and later, a user who deletes their advertising ID gives apps an ID of all zeros.

## Location

The SDK never asks for location permission. Ad requests can carry location from three sources:

- **Device location**, if your app already has location permission. The SDK sends the coordinates as the system gives them, without rounding, so precision follows the permission the user granted (precise or approximate).
- **A location you pass** with [`setGeo`](./audience-signals#location-setgeo) or the `geo` override.
- **An approximate region from the IP address.** When the feed or the iOS or Android listings API loads listings, Sellwild's server returns the user's state or region, and the country if it is in North America. The SDK adds them to ad requests unless you have set them yourself.

## What the SDK stores on the device

| Data | iOS | Android | Why |
|---|---|---|---|
| Install ID (random; kept until the app is deleted or its data cleared) | `UserDefaults`, key `_sw_uid` | `SharedPreferences` file `sellwild_sdk`, key `_sw_uid` | Sent with SDK events to count unique installs |
| Your app's Sellwild settings (last good copy) | `Application Support/SellwildSDK/` | `files/sellwild/` | Ads start faster and work offline |
| House-ad images | `Caches/SellwildHouseAds/` | `cache/sellwild_house/` | Avoids downloading an image twice |
| Ad-rendering scripts (MRAID, Open Measurement), downloaded once from a public CDN by the bundled ad library | `Caches/` | `files/`, plus a flag in default `SharedPreferences` | Renders rich-media ads |
| Browser user-agent string | `UserDefaults` (bundled ad library) | Memory only | Sent in ad requests |
| Identity resolution data, only if Sellwild turns it on for your app | `UserDefaults`, keys starting `_sw_gc_` | `SharedPreferences` file `sellwild_sdk`, keys starting `_sw_gc_` | An ID returned by an identity partner, and when it was last refreshed |

Listings, feed images and queued events stay in memory.

### Features Sellwild can turn on

Both are off unless Sellwild turns them on for your app. Ask your Sellwild contact whether they are on.

- **Identity resolution.** The SDK sends the advertising ID to an identity partner and adds the IDs it gets back to ad requests. It sends the ID only if the user allowed tracking (iOS) or hasn't limited ad tracking (Android); this step doesn't read the CMP consent keys. If it is on, disclose that the advertising ID is shared with a third party for advertising.
- **Ad-quality scanning.** A bundled component checks ad creatives as they show and replaces blocked ones. It may keep its own data on the device. Email sdk@sellwild.com if you need details for your disclosures.

## What the SDK sends

All SDK traffic uses HTTPS.

**Ad requests** go to `prebid.sellwild.com`, which runs an auction with demand partners and passes them the request with its consent signals. A request carries:

- App: bundle ID or App Store ID, store URL, app category.
- Device: type, make, model, OS and version, language, screen size, user-agent string, and the IP address the request comes from.
- Advertising IDs, as in [Advertising IDs](#advertising-ids).
- Location, as in [Location](#location).
- User IDs you pass with [`setExternalUserIds`](./audience-signals#user-ids-setexternaluserids), and identity-resolution IDs if that is on.
- Consent signals from your CMP.

**SDK events** go to `events.sellwild.com`: feed or banner loaded, feed or banner seen on screen, first ad request, ad rendered, ad click, listing tap, ad error, ad blocked by scanning, listings that failed to load, and ad size or placement problems. While Sellwild looks into a problem, it can turn on more detail for some or all installs for a while: each ad request, ad seen on screen, house ad shown, and load times. Each event carries the install ID, a timestamp, the platform, the SDK version and your partner code. Most also carry the zone ID; error events carry the error message, and listing taps the listing ID. Events are sent in small batches: about every 10 seconds, and when your app goes to the background.

**Settings** come from `widget.sellwild.com`. The request carries the SDK version and platform.

**Listings** and their images come from Sellwild's servers when the feed or the listings API loads.

Sellwild's servers log ad requests and SDK events for reporting and to run the service.

The SDK also includes Google's Mobile Ads SDK, which collects data under Google's own disclosures. Include it in your answers.

## Apple App Privacy

A starting point for the App Privacy section in App Store Connect:

| Data type | Declare when | Purpose |
|---|---|---|
| Identifiers: Device ID | Always (IDFA when allowed, otherwise IDFV; install ID) | Third-party advertising; Analytics |
| Identifiers: User ID | You pass person-based IDs with `setExternalUserIds` | Third-party advertising |
| Location: Coarse Location | You show the feed or use the listings API (region from IP address), your app has location permission, or you call `setGeo` | Third-party advertising |
| Location: Precise Location | Your app has precise location permission, or you pass precise coordinates with `setGeo` | Third-party advertising |
| Usage Data: Advertising Data | Always (ads shown, ad events) | Third-party advertising; Analytics |
| Usage Data: Product Interaction | Always (feed and banner views, ad clicks, listing taps) | Analytics |
| Diagnostics: Other Diagnostic Data | May apply: ad error events carry the error message | Analytics |

**Tracking.** When the user allows tracking, the IDFA is shared with demand partners for advertising. Mark Device ID, and any data you link to it, as used for tracking.

**Linked to the user.** The SDK collects no names, email addresses or account IDs. Whether data is linked to the user depends on your app and on any IDs you pass with `setExternalUserIds`.

## Google Play Data safety

| Data type | Collected and shared when | Purpose |
|---|---|---|
| Location: Approximate location | You show the feed or use the listings API (region from IP address), your app has location permission, or you call `setGeo` | Advertising or marketing |
| Location: Precise location | Your app has precise location permission, or you pass precise coordinates | Advertising or marketing |
| Device or other IDs | Always (advertising ID; install ID) | Advertising or marketing; Analytics |
| App activity: App interactions | Always (feed and banner views, ad views and clicks, listing taps) | Analytics |
| App info and performance: Diagnostics | May apply: ad error events | Analytics |

- Data is encrypted in transit (HTTPS).
- Google's Mobile Ads SDK may add the `AD_ID` permission to your merged manifest. Check the merged manifest and answer the advertising ID question to match.

## iOS privacy manifest

The SDK doesn't ship a `PrivacyInfo.xcprivacy` file. Your app's privacy manifest should cover:

- **Required-reason API `UserDefaults`** (`NSPrivacyAccessedAPICategoryUserDefaults`). The SDK and its bundled ad library use `UserDefaults` for the install ID, the IAB consent keys and the user-agent string. Only your app can read this data.
- **Collected data types**, as in [Apple App Privacy](#apple-app-privacy).
- **Tracking** (`NSPrivacyTracking`) if your app tracks, for example by sharing the IDFA after the user allows tracking.
- **Tracking domains.** iOS blocks requests to domains in `NSPrivacyTrackingDomains` when the user hasn't allowed tracking. Listing a Sellwild domain there stops ads for those users, so email sdk@sellwild.com before you list one.

## SKAdNetwork

SKAdNetwork lets advertisers measure app installs without the IDFA. Many install campaigns need it to bid.

1. Ask Sellwild for the `SKAdNetworkItems` list for your app.
2. Add it to `Info.plist`, merged with any identifiers you already list for other ad SDKs. List each identifier once.

The SDK sends SKAdNetwork data only when `Info.plist` has `SKAdNetworkItems` and your App Store URL is known. Sellwild normally sets the URL; you can also pass `appStoreUrl` in the `configure` overrides.

## Related

- [Audience signals](./audience-signals): pass user IDs and location.
- [app-ads.txt](./app-ads-txt): authorize Sellwild to sell your app's ad space.
