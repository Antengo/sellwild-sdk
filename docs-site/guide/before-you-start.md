# Before you start

## What Sellwild gives you

| Item | What it's for |
|---|---|
| **Partner code** and **slug** | The two strings you pass to `configure()`. They identify your app's settings. |
| **Zone IDs** for banners | One per standalone banner placement, passed as `zoneId` when you create the banner. A banner without a zone ID loads no ad. The feed doesn't need one. |
| **app-ads.txt lines** | The lines to add to the app-ads.txt on your developer website. See [app-ads.txt](/guide/app-ads-txt). |
| **SKAdNetwork IDs** (iOS) | The `SKAdNetworkItems` list for your `Info.plist`. See [Privacy and consent](/guide/privacy#skadnetwork). |

## What you provide

| Item | Notes |
|---|---|
| Your app's bundle ID or package name, and store URL | So Sellwild can set up your app. You can also set the store URL in code with `appStoreUrl`, and on Android the package name with `appBundleId`. |
| A Google Mobile Ads app ID | The SDK renders ads with Google Mobile Ads, which needs an app ID in `Info.plist` (iOS) or `AndroidManifest.xml` (Android). Use the AdMob or Ad Manager app ID you already have. If Sellwild runs your Ad Manager setup, Sellwild gives you this ID. |
| A consent tool, if you need one | The SDK reads the consent your consent tool stores on the device. See [Privacy and consent](/guide/privacy). |

## What Sellwild manages

Sellwild sets these for your app remotely, and they load at launch:

- What runs in each zone, and its sizes
- Which demand partners bid, and the auction settings
- How often banners refresh
- House ads that fill a slot when no paid ad wins
- The marketplace listings in the feed, and how the feed looks
- Optional features such as video ads in banner slots and ad-quality scanning

To change any of them, ask your Sellwild contact. You don't need to release a new version of your app.

## Questions

Email [sdk@sellwild.com](mailto:sdk@sellwild.com).
