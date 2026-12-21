# AGENTS.md

## Maintainer context

Maintainers work on this repo in a private workspace alongside other repos. The cross-repo map and shared working rules (accounts, approvals, secrets, commit messages) live in that workspace's `CLAUDE.md`, one folder up from this repo, not in this public repo. If you have it, its rules apply here too. Never copy internal details from it into this repo.

## Keep the docs current

Before you finish a change, check whether it makes a doc wrong or leaves something undocumented, and fix that in the same pull request.

- Search the docs below for the names you changed: public API, options, defaults, versions, install steps, commands.
- A change that app developers can see needs its page in `docs-site/guide/` updated, for every platform it affects.
- This repo is public: no partner or customer names, no demand-partner names, and no business detail (pricing, floors, revenue) in docs, commits or pull requests.
- In the pull request, name the docs you updated, or say that none needed it.

Docs in this repo:

| File | For | Contents |
|---|---|---|
| `README.md` | everyone | What the SDK is, install lines, a minimal example per platform, links to the site |
| `SETUP.md` | everyone | Pointer to the site's quick start and platform guides |
| `ARCHITECTURE.md` | contributors | How the SDK works inside |
| `RELEASING.md` | maintainers | Release checklist and Definition of Done |
| `DEPLOYMENT.md` | maintainers | Publishing each package, CDN setup |
| `docs-site/DEPLOY.md` | maintainers | Publishing docs.sellwild.com |
| `docs-site/guide/`, `docs-site/web/` | app developers and website publishers | The public docs at docs.sellwild.com |

One page owns each topic on the site; link to it instead of repeating it:

| Page | Owns |
|---|---|
| `guide/index.md` | Overview: how the SDK works |
| `guide/before-you-start.md` | What Sellwild gives you, what the app provides, what Sellwild manages |
| `guide/quick-start.md` | Install, configure, first feed or banner on all three platforms |
| `guide/ios.md`, `guide/android.md`, `guide/react-native.md` | Full platform guides |
| `guide/ad-events.md` | Every callback on every platform and when it fires |
| `guide/ad-sizes.md` | Banner sizes, slot resizing, embedding the feed |
| `guide/privacy.md` | Consent, data collected and sent, store privacy forms, ATT, COPPA |
| `guide/audience-signals.md` | `setExternalUserIds`, `setGeo` |
| `guide/app-ads-txt.md` | app-ads.txt |
| `guide/api-reference.md`, `guide/troubleshooting.md`, `guide/changelog.md` | API reference, troubleshooting, versions and upgrading |
| `web/requestable-features.md`, `guide/requestable-features.md` | Off-by-default options a website or app can ask Sellwild to turn on (`requestable-features.md` at the root is a stub) (the internal list, with back-pocket options, is `sellwild-widget` `ops/partner-requests.md`) |
| `web/index.md`, `web/javascript.md`, `web/events.md`, `web/amp.md` | Web widget: embed, JavaScript reference, the `sellwild:events` hook and every event, AMP |
| `web/managed-service.md` | Fully managed service: who does what, ads.txt, own Ad Manager |

Settings that Sellwild manages remotely per app (placements, demand, refresh, theme and the like) are not documented on the site. Integrators only pass `partnerCode`, `slug` and, through `overrides`, `appBundleId`, `appStoreUrl`, `geo` and `debug`.

## Core

The WebView widget (`SellwildWidgetView` / `SellwildWidget` — Prebid.js inside a WebView) has been REMOVED from iOS, Android, and React Native. Native (Prebid Mobile + GAM via `SellwildAdView` / `SellwildAdBanner` / `SellwildFeedView` / `SellwildNativeAdView`) is the only supported path. DO NOT reintroduce a WebView ad or listings surface.

## Release Checklist — iOS SDK

**Full release procedure lives in [RELEASING.md](./RELEASING.md) — follow it step by step. A release is not done until an app developer can install it from a clean machine.**

**CocoaPods trunk is read-only since 2026-12-02** and takes no new podspecs. `pod trunk push` exits 0 but publishes nothing. From 1.10.0 the git tag is the iOS release: SPM resolves it, and CocoaPods users install with:

```ruby
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => 'X.Y.Z'
```

So keep BOTH `Package.swift` (SPM) and `SellwildSDK.podspec` (read from the tag by CocoaPods) correct, and verify both from scratch projects as RELEASING.md describes. **DO NOT** declare a release complete until both install and build.

### Namespace-Shaded Prebid (1.4.2+)

The SDK depends on `SellwildPrebid` and `SellwildPrebidGAMEventHandlers` from `Antengo/sellwild-prebid-mobile-ios`, pinned at 1.5.1 (upstream Prebid Mobile 3.4.1, which needs iOS 15). Fork 1.5.1 is not on CocoaPods trunk (read-only since 2026-12-02; trunk stops at 1.4.5), so CocoaPods users need git-tag lines for both fork pods next to the `SellwildSDK` line (see RELEASING.md). Auction bodies go to prebid.sellwild.com gzip-compressed (`SellwildPrebidGzip`, remote kill switch `MOBILE_PBS_GZIP: false`).

- Never move an existing tag — cut a new version.
