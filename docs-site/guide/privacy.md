# Privacy and consent

Use this page to fill in your App Store privacy details, your Google Play Data safety form and your privacy manifest. It describes SDK 1.15.0 and the version after it; anything marked "after 1.15.0" is not in 1.15.0. Your app's privacy answers are your responsibility; if something here doesn't match what you see, email sdk@sellwild.com.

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

After 1.15.0, the TCF keys and the device's own tracking setting also decide whether [sellwild.com links carry the install ID](#listing-views-and-taps).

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

After 1.15.0, if Sellwild turns on local listings for your app, the SDK also uses the state (yours if you set one) to fetch car or sports listings for that state. The request names the state, and so do the list names in the feed's [view and tap counts](#listing-views-and-taps).

## What the SDK stores on the device

| Data | iOS | Android | Why |
|---|---|---|---|
| Install ID (random; kept until the app is deleted or its data cleared) | `UserDefaults`, key `_sw_uid` | `SharedPreferences` file `sellwild_sdk`, key `_sw_uid` | Sent with SDK events to count unique installs. After 1.15.0, also added to sellwild.com links, [unless the user refused tracking](#listing-views-and-taps), and used to choose which set of listings the feed starts with |
| Place in each set of listings (after 1.15.0): how many sets this install has seen. Only if Sellwild turns on listing sets or local listings | `UserDefaults`, keys starting `_sw_slice_step:` | `SharedPreferences` file `sellwild_sdk`, keys starting `_sw_slice_step:` | The next load shows the next set. The key ends in your partner code, or in a car or sports list and a two-letter state |
| Time of the last app exit the SDK checked (after 1.15.0; Android 11 and later) | Not stored | `SharedPreferences` file `com.sellwild.sdk.guards`, key `lastExitTimestamp` | Each crash or hang is reported once |
| Your app's Sellwild settings (last good copy) | `Application Support/SellwildSDK/` | `files/sellwild/` | Ads start faster and work offline |
| House-ad images | `Caches/SellwildHouseAds/` | `cache/sellwild_house/` | Avoids downloading an image twice |
| Ad-rendering scripts (MRAID, Open Measurement), downloaded once from a public CDN by the bundled ad library | `Caches/` | `files/`, plus a flag in default `SharedPreferences` | Renders rich-media ads |
| Browser user-agent string | `UserDefaults` (bundled ad library) | Memory only | Sent in ad requests |
| Identity resolution data, only if Sellwild turns it on for your app | `UserDefaults`, keys starting `_sw_gc_` | `SharedPreferences` file `sellwild_sdk`, keys starting `_sw_gc_` | An ID returned by an identity partner, and when it was last refreshed |

Listings, feed images and queued events stay in memory.

**React Native, `useSellwildListings`.** The hook runs in JavaScript and keeps its own random ID, separate from the one the native feed and banners store. After 1.15.0, if you pass `storage`, that ID (`_sw_uid`) and the places in each set of listings (`_sw_slice_step:…`) are saved there. Without `storage` they last until the app closes.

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

**SDK events** go to `events.sellwild.com`: feed or banner loaded, feed or banner seen on screen, first ad request, ad rendered, ad click, listing tap, ad error, ad blocked by scanning, listings that failed to load, and ad size or placement problems. After 1.15.0 they also include [listing view counts](#listing-views-and-taps), [load times](#load-times), [failure reports](#failure-reports) and [crash, hang and memory reports](#crash-hang-and-memory-reports). While Sellwild looks into a problem, it can turn on more detail for some or all installs for a while: each ad request, ad seen on screen, house ad shown, and load times. Each event carries the install ID, a timestamp, the platform, the SDK version and your partner code. Most also carry the zone ID; error events carry the error message, and listing taps the listing ID. Events are sent in small batches: about every 10 seconds, and when your app goes to the background.

**Settings** come from `widget.sellwild.com`. The request carries the SDK version and platform.

**Listings** and their images come from Sellwild's servers when the feed or the listings API loads.

Sellwild's servers log ad requests and SDK events for reporting and to run the service.

The next four sections describe what versions after 1.15.0 add. All of it goes to `events.sellwild.com` with the other SDK events. Sellwild can turn off failure reports, load times or all SDK events for your app; ask your Sellwild contact. Failure reports include the crash, hang and memory reports.

### Listing views and taps

- **Tap.** One event per listing tap, also when your app handles the tap itself, with the listing ID, the listing's source, which set of listings the feed showed, your partner code and slug, and the SDK version.
- **View counts.** At most one event each time the feed loads, sent when your app goes to the background, the feed leaves the screen or a new load replaces it. It says which set of listings was shown, which local car and sports lists were shown and whether they loaded, and how many taps there were and how many left sellwild.com. For local lists it also counts the cards seen. It lists the IDs of the listings the reader saw, in order, 40 at most. A card counts as seen after half of it is on screen for one second. Like every SDK event, it carries the install ID.
- **Links.** A sellwild.com link that the SDK opens, or that `tapURL`, `tapUrl`, `urlFor` or `onListingTap` gives you, carries the install ID as `sw_wuid`, so sellwild.com can match the visit to the install. Links to other sites don't carry it. No link carries it when the user refused tracking:
  - iOS: tracking is denied or restricted for your app. If your app never asked, nothing was refused.
  - Android: the user limits ad tracking or deleted the advertising ID.
  - Both: your CMP recorded no TCF purpose 1 consent, or GDPR applies and there is no answer yet. The US signals (`IABGPP_…`, `IABUSPrivacy_String`) don't change links.

iOS, Android and React Native all send these. In React Native, a list you draw with `useSellwildListings` counts only the taps and views you report to the hook.

### Load times

The SDK times five steps: downloading your settings, downloading listings, reading them, the first listing on screen, and the first ad in each placement. About 1 install in 10 sends these times; Sellwild can change that share. Each event has the step, the time in milliseconds, the zone ID (for ads), your app's bundle ID or package name and version, the OS version and the device model.

iOS and Android send them. React Native's JavaScript also times the settings and listings it downloads itself.

### Failure reports

When something in the SDK fails, such as a download, a settings value or a listing link, it sends a report. So does a slow step: settings over 3 seconds, listings over 4 seconds, or the first ad over 6 seconds. An app run sends at most 20 reports (in React Native, 20 from JavaScript and 20 from the native SDK). iOS, Android and React Native's JavaScript send them. A report has:

- What failed: a code, the part of the SDK, how serious it is, the error name, a short message, the HTTP status, the server's host name and the zone ID.
- A stack trace of up to 30 frames when there is one. It can name your app's own code.
- Your app: partner code, slug, bundle ID or package name, and app version.
- The device: OS version and device model.
- The SDK: platform and version, and whether React Native is in use.
- A few details about the step, such as a file name (which can include a state) or a time in milliseconds.

Before a report leaves the device, the SDK removes web addresses (it keeps the host name), email addresses, IP addresses, IDs and long numbers from the message.

### Crash, hang and memory reports

The SDK installs no crash handler. It reads the reports that iOS and Android make themselves, on a later launch, and sends only those where Sellwild code was running in the thread that crashed or hung. These are failure reports, with the same fields.

| Report | iOS | Android |
|---|---|---|
| Crash | From MetricKit: exception type, code, signal, reason and stack | Android 12 and later, crashes in native code only: the system's description of the crash. Java and Kotlin crashes are not sent |
| Hang | From MetricKit: how long it lasted, and the stack | Android 11 and later, "app not responding" with Sellwild code on the main thread: the system's description and that thread's stack |
| High CPU use, heavy disk writes | From MetricKit: the amount, and the stack | Not sent |
| Low memory | When iOS warns the app: the app's memory use in MB and how many Sellwild feeds and ad views are on screen. At most once per app run | When Android says memory is low while the app is on screen: the same |

On iOS, MetricKit names a Sellwild framework only when the SDK is linked as a dynamic framework. An app that links it statically, as Swift Package Manager does by default and as the Podfile lines in these guides do, sends no crash, hang, CPU or disk reports. Low-memory reports are sent either way.

React Native apps send the iOS and Android reports. The JavaScript part sends none of its own.

### Google Mobile Ads

The SDK also includes Google's Mobile Ads SDK, which collects data under Google's own disclosures. Include it in your answers.

## Apple App Privacy

A starting point for the App Privacy section in App Store Connect:

| Data type | Declare when | Purpose |
|---|---|---|
| Identifiers: Device ID | Always (IDFA when allowed, otherwise IDFV; install ID) | Third-party advertising; Analytics |
| Identifiers: User ID | You pass person-based IDs with `setExternalUserIds` | Third-party advertising |
| Location: Coarse Location | You show the feed or use the listings API (region from IP address), your app has location permission, or you call `setGeo` | Third-party advertising. After 1.15.0, also App functionality and Analytics if local listings are on |
| Location: Precise Location | Your app has precise location permission, or you pass precise coordinates with `setGeo` | Third-party advertising |
| Usage Data: Advertising Data | Always (ads shown, ad events) | Third-party advertising; Analytics |
| Usage Data: Product Interaction | Always (feed and banner views, ad clicks, listing taps; after 1.15.0, listing view counts and the IDs of listings seen) | Analytics |
| Diagnostics: Crash Data | After 1.15.0, if you link the SDK as a dynamic framework (crash reports that name the SDK) | Analytics; App functionality |
| Diagnostics: Performance Data | After 1.15.0, always (load times, memory use; hang, CPU and disk reports if you link the SDK as a dynamic framework) | Analytics; App functionality |
| Diagnostics: Other Diagnostic Data | Always (ad error events carry the error message; after 1.15.0, failure reports) | Analytics; App functionality |

**Tracking.** When the user allows tracking, the IDFA is shared with demand partners for advertising. Mark Device ID, and any data you link to it, as used for tracking.

**Linked to the user.** The SDK collects no names, email addresses or account IDs. Whether data is linked to the user depends on your app and on any IDs you pass with `setExternalUserIds`.

## Google Play Data safety

| Data type | Collected and shared when | Purpose |
|---|---|---|
| Location: Approximate location | You show the feed or use the listings API (region from IP address), your app has location permission, or you call `setGeo` | Advertising or marketing. After 1.15.0, also App functionality and Analytics if local listings are on |
| Location: Precise location | Your app has precise location permission, or you pass precise coordinates | Advertising or marketing |
| Device or other IDs | Always (advertising ID; install ID) | Advertising or marketing; Analytics |
| App activity: App interactions | Always (feed and banner views, ad views and clicks, listing taps; after 1.15.0, listing view counts and the IDs of listings seen) | Analytics |
| App info and performance: Crash logs | After 1.15.0, always (native crash reports that name the SDK, on Android 12 and later) | Analytics; App functionality |
| App info and performance: Diagnostics | Always (ad error events; after 1.15.0, load times, failure reports, hang reports and memory use) | Analytics; App functionality |

- Data is encrypted in transit (HTTPS).
- Google's Mobile Ads SDK may add the `AD_ID` permission to your merged manifest. Check the merged manifest and answer the advertising ID question to match.

## iOS privacy manifest

The SDK doesn't ship a `PrivacyInfo.xcprivacy` file. Your app's privacy manifest should cover:

- **Required-reason API `UserDefaults`** (`NSPrivacyAccessedAPICategoryUserDefaults`). The SDK and its bundled ad library use `UserDefaults` for the install ID, the place in each set of listings (after 1.15.0), the IAB consent keys and the user-agent string. Only your app can read this data.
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
