# Before you start

## What Sellwild gives you

| Item | What it's for |
|---|---|
| **Partner code** and **slug** | The two strings you pass to `configure()`. They identify your app's settings. |
| **Zone IDs** | One per banner, passed as `zoneId` when you create it. A banner without one loads no ad. The feed doesn't need them. |
| **app-ads.txt lines** | Lines for the app-ads.txt file on your developer website. See [app-ads.txt](/guide/app-ads-txt). |
| **SKAdNetwork IDs** (iOS) | The `SKAdNetworkItems` list for your `Info.plist`. See [SKAdNetwork](/guide/privacy#skadnetwork). |

## What you provide

| Item | Notes |
|---|---|
| Your app's bundle ID or package name, and its store URL | Sellwild uses them to set up your app. You can also pass the store URL in code with `appStoreUrl`, and on Android the package name with `appBundleId`. |
| A Google Mobile Ads app ID | Required in `Info.plist` (iOS) or `AndroidManifest.xml` (Android), because the SDK starts Google Mobile Ads. Use your app's AdMob or Ad Manager app ID. If you don't have one, ask your Sellwild contact. |
| A consent tool, if you need one | The SDK reads the consent it stores on the device. See [Privacy and consent](/guide/privacy). |

## What Sellwild manages

Sellwild sets these for your app remotely. They load when your app calls `configure()`, so changes need no app release:

- Which ad runs in each zone, and its sizes
- Which demand partners bid, and the auction settings
- How often banners refresh
- House ads that fill a slot when no paid ad wins
- The listings in the feed, and how the feed looks
- Optional features, such as video ads in banner slots and ad-quality scanning

To change any of them, ask your Sellwild contact. See [Features you can ask for](/guide/requestable-features) for options Sellwild can turn on for your app.

## Questions

Email [sdk@sellwild.com](mailto:sdk@sellwild.com).
