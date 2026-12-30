# Coverage and verification

Suite times and the fastest checks are in [TESTING.md](TESTING.md).

## Coverage

Gate = all runtime code minus the exclusions listed below. Each exclusion has a reason. Branches on iOS are llvm-cov regions, because Swift has no branch data. Enforced in CI.

**CI enforces these numbers.** `.github/workflows/ci.yml` runs each platform's full unit suite with coverage on every pull request that touches that platform, and every job on push to main and nightly (TESTING.md, CI) (core and react-native vitest, Android Gradle + Kover, iOS `xcodebuild test -enableCodeCoverage YES`, and contracts `node --test`, validate and the print gate), and each job fails when its fresh `coverage-summary/<platform>.json` is under its minimums in `tools/coverage-thresholds.json` (`node tools/coverage-gate.mjs --only <platform>`). The table has the numbers of the last full local run; the minimums sit at or just under them: lines and functions at 100 wherever reached, branches (regions on iOS) at what the tests reach. Raise a minimum when coverage rises; lowering one needs a reason here.

| Platform | Gate lines | Gate branches | Gate functions | Whole lines | Whole branches | Whole functions | Exclusions |
|---|---|---|---|---|---|---|---|
| android | 100.00 | 98.81 | 100.00 | 99.66 | 98.76 | 98.66 | 3 |
| core | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 1 |
| ios | 100.00 | 99.63 | 99.63 | 99.29 | 99.00 | 98.33 | 17 |
| react-native | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 100.00 | 2 |

What the gates cover:

1. Every file of the SDK module on Android and iOS (`GATE_INCLUDE` is `src/main/**` and `ios/Sources/SellwildSDK/**`).
2. What is left below 100 is branches (Kotlin `?.`, `?:` and `when` arms that a test cannot reach, such as a `context.applicationContext` that is null on a real device) and, on iOS, regions and functions that are Swift autoclosures (`??` defaults and `&&` right-hand sides) the code never needs.

Regenerate:

```bash
node --disable-warning=MODULE_TYPELESS_PACKAGE_JSON scripts/coverage/ts.mjs --run   # core + react-native
bash scripts/coverage/android.sh
bash scripts/coverage/ios.sh
node tools/coverage-gate.mjs --expect core,react-native,android,ios
```

## Exclusions

Each one is code the tests may not or cannot run:

1. Android `LiveAdNetwork` (the existing A10 class exclusion) now also holds Boltive's `BoltiveMonitor` (new, capture, terminate): it polls a rendered creative WebView on a timer and reports flagged creatives to Boltive over the network. `SellwildBoltiveController`, which decides when to monitor, what to capture and what to report when Boltive throws, stays in the gate and runs against a fake monitor.
2. iOS `network-call` (a new range kind): `SellwildLiveAdNetwork.sendGAMRequest`, `sendPrebidRequest` and `openOutside`, and the feed's `presentSafari`. Each is one call that sends an ad request or opens a page outside the app; tests may not touch the network (A8) and reach these only through the environment they replace.
3. iOS `third-party-object` (new): `SellwildLiveAdNetwork.summary(of:)`, which reads a Prebid winning bid. Only Prebid's auction creates one (no public initializer), and a banner's `lastBidResponse` cannot be set. The path that finds no bid is tested.
4. iOS `os-report` (new): the one line of `SellwildMetricSubscriber.didReceive` that reads `MXDiagnosticPayload.jsonRepresentation()`. Only MetricKit creates a payload, on a device, on a later launch. What the JSON says is parsed by `SellwildDiagnostics`, which is tested on recorded payload shapes.

### android
1. `android/build/generated/**`: AGP-generated classes (R, BuildConfig, Manifest, data binding). Kover drops them before writing the XML (androidGeneratedClasses() in android/build.gradle.kts). This library compiles none into its own classes today.
2. `android/src/main/kotlin/com/sellwild/sdk/SellwildPrebidMobile.kt` (com/sellwild/sdk/LiveAdNetwork): A10 third-party SDK calls that need a device or the network: the real SellwildAdNetwork, one call each into MobileAds.initialize, SellwildPrebid.initializeSdk, AdManagerAdView.loadAd, BannerAdUnit.fetchDemand, BannerView.loadAd, NativeAdUnit.fetchDemand, PrebidNativeAd.create and Boltive's BoltiveMonitor (new, capture, terminate: it polls a rendered creative WebView on a timer and reports flagged creatives to Boltive over the network). Everything around those calls (bootstrap, runBannerAuction, applyEids, the auction and init results, SellwildBoltiveController) stays in the gate and runs against a fake network.
3. `android/src/main/kotlin/com/sellwild/sdk/SellwildNativeAdView.kt` (com/sellwild/sdk/PrebidNativeContent): A10 third-party SDK calls that need a device or the network: the real NativeAdContent over the fork's PrebidNativeAd, which only the fork's auction cache can create (no public constructor) and whose registerView starts impression and click trackers that fire over the network. The native view binds and registers against a fake in tests.

### core
1. `src/types.ts`: type-only: interfaces and type aliases, compiles to an empty module

### ios
1. `ios/Sources/SellwildSDK/Failures/SellwildFailureCode.swift`: type-only and generated: a String enum of registry raw values, written by contracts/scripts/gen-codes.mjs from contracts/failure-codes.json. No executable regions; SellwildFailureCodeTests checks it against the registry.
2. `ios/Sources/SellwildSDK/SellwildAdView.swift:217-220`: crash-guard: init(coder:) traps by design (storyboards are not supported); the report it sends first is tested through reportUnsupportedInit().
3. `ios/Sources/SellwildSDK/Guards/SellwildGuards.swift:124-124`: os-report: only MetricKit creates an MXDiagnosticPayload (no public init).
4. `ios/Sources/SellwildSDK/SellwildHouseAdView.swift:93-93`: crash-guard: init(coder:) traps by design (storyboards are not supported).
5. `ios/Sources/SellwildSDK/SellwildFeedView.swift:174-174`: crash-guard: init(coder:) traps by design (storyboards are not supported).
6. `ios/Sources/SellwildSDK/SellwildListingCardView.swift:95-95`: crash-guard: init(coder:) traps by design; the feed builds the card in code.
7. `ios/Sources/SellwildSDK/SellwildNativeAdView.swift:61-61`: crash-guard: init(coder:) traps by design (storyboards are not supported).
8. `ios/Sources/SellwildSDK/SellwildNativeAdView.swift:271-273`: fetch-demand: NativeRequest.fetchDemand sends the Prebid Server request.
9. `ios/Sources/SellwildSDK/SellwildPrebidMobile.swift:66-81`: third-party-init: MobileAds.start and SellwildPrebid.initializeSDK need the app's GMA application id and the network; the outcome handlers below are tested.
10. `ios/Sources/SellwildSDK/SellwildPrebidMobile.swift:85-88`: fetch-demand: BannerAdUnit.fetchDemand sends the Prebid Server request.
11. `ios/Sources/SellwildSDK/SellwildAdNetwork.swift:59-62`: third-party-object: only Prebid's auction creates a winning bid.
12. `ios/Sources/SellwildSDK/SellwildAdNetwork.swift:66-81`: network-call: GAM, Prebid Server, Safari; tests replace the environment.
13. `ios/Sources/SellwildSDK/SellwildFeedEnvironment.swift:33-37`: network-call: Safari loads the page; tests replace the environment.
14. `ios/Sources/SellwildSDK/SellwildFeedCells.swift:53-53`: crash-guard: init(coder:) traps by design; the feed registers this cell by class.
15. `ios/Sources/SellwildSDK/SellwildFeedCells.swift:100-100`: crash-guard: init(coder:) traps by design; the feed registers this cell by class.
16. `ios/Sources/SellwildSDK/SellwildFeedCells.swift:197-197`: crash-guard: init(coder:) traps by design; the feed registers this cell by class.
17. `ios/Sources/SellwildSDK/SellwildSwiftUI.swift:134-145`: preview: Xcode previews run this; the app and the tests never do.

### react-native
1. `ios/**`: RN native bridge glue: needs an RN host app build
2. `android/**`: RN native bridge glue: needs an RN host app build

## What else is checked

1. The print gate (`contracts/scripts/print-gate.mjs`) is at zero empty catches and one print in shipped runtime code: the dev-only console.warn in `react-native/src/SellwildFeed.tsx`, allowlisted with its ESLint no-console suppression.
2. logFailure on every client reproduces the same golden vectors (`contracts/golden`) exactly.

## Known limits

1. The sample apps run on an iPhone simulator and an Android emulator in `bash scripts/gate.sh --e2e` (TESTING.md, "E2E"). The flows check each screen's elements, not ad fill.
2. The React Native native bridge (react-native/ios, react-native/android) is compiled inside the React Native sample by `scripts/rn/compile-bridge-ios.sh` and `scripts/rn/compile-bridge-android.sh` (gate `--full` steps `rn-bridge-ios` and `rn-bridge-android`), and runs in the sample's Release builds in the `rn-ios` and `rn-android` e2e runs. `node react-native/native-checks/run.mjs` runs the glue's own checks against React Native stand-ins; no gate step runs it. The RN package also needs a native SDK release that includes SellwildFailures.
3. The checks for the glue's failure sites are in the repo under `react-native/native-checks/`, run by `node react-native/native-checks/run.mjs`. `android/checks/GlueChecks.kt` runs the real Android glue and checks each code is sent once: setExternalUserIds (bridge.eids.invalid), emit (bridge.event_emit.exception, shared by both view managers through RnEvents), an unreadable config in banner, feed and prewarm (bridge.config.invalid), and bridge.props.invalid once per problem, again when it comes back. `ios/main.swift` checks the iOS rules the view managers call (ReportOnce for bridge.props.invalid, remoteJSON, text and list reads, eids, geo). Still open: no gate step runs these checks, and the iOS view managers' own bridge.config.exception log call is type-checked, not run.
4. Semantic drift between platforms is recorded, not changed: contracts/expectations/drift/*.json.
