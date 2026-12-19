# AGENTS.md

## Maintainer context

Maintainers work on this repo in a private workspace alongside other repos. The cross-repo map and shared working rules (accounts, approvals, secrets, commit messages) live in that workspace's `CLAUDE.md`, one folder up from this repo, not in this public repo. If you have it, its rules apply here too. Never copy internal details from it into this repo.

## Keep the docs current

Before you finish a change, check whether it makes a doc wrong or leaves something undocumented, and fix that in the same pull request.

- Search the README, `RELEASING.md`, `DEPLOYMENT.md`, `docs-site/` and this file for the names you changed: public API, options, defaults, versions, install steps, commands.
- A change that partners can see needs its guide in `docs-site/` updated, for every platform it affects.
- This repo is public: no partner names or internal details in docs.
- In the pull request, name the docs you updated, or say that none needed it.

## Core

The WebView widget (`SellwildWidgetView` / `SellwildWidget` — Prebid.js inside a WebView) has been REMOVED from iOS, Android, and React Native. It could not produce the CPMs the deal needs. Native (Prebid Mobile + GAM via `SellwildAdView` / `SellwildAdBanner` / `SellwildFeedView` / `SellwildNativeAdView`) is the only supported path. DO NOT reintroduce a WebView ad or listings surface.

## Release Checklist — iOS SDK

**Full release procedure lives in [RELEASING.md](./RELEASING.md) — follow it step by step. A release is not done until a partner can install it from a clean machine.**

**CocoaPods trunk is read-only since 2026-12-02** and takes no new podspecs. `pod trunk push` exits 0 but publishes nothing. From 1.10.0 the git tag is the iOS release: SPM resolves it, and CocoaPods users (WeatherBug and other partners) install with:

```ruby
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => 'X.Y.Z'
```

So keep BOTH `Package.swift` (SPM) and `SellwildSDK.podspec` (read from the tag by CocoaPods) correct, and verify both from scratch projects as RELEASING.md describes. **DO NOT** declare a release complete until both install and build.

### Namespace-Shaded Prebid (1.4.2+)

The SDK depends on `SellwildPrebid` and `SellwildPrebidGAMEventHandlers` from `Antengo/sellwild-prebid-mobile-ios`, pinned at 1.5.1 (upstream Prebid Mobile 3.4.1, which needs iOS 15). Fork 1.5.1 is not on CocoaPods trunk (read-only since 2026-12-02; trunk stops at 1.4.5), so CocoaPods users need git-tag lines for both fork pods next to the `SellwildSDK` line (see RELEASING.md). Auction bodies go to prebid.sellwild.com gzip-compressed (`SellwildPrebidGzip`, remote kill switch `MOBILE_PBS_GZIP: false`).

- Never move an existing tag — cut a new version.
