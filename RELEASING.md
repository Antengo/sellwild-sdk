# Releasing SellwildSDK

**A release is NOT done when the tag is pushed. It is done when a partner can
install it from a clean machine.** Both 1.4.1 and 1.4.2 misfired for partner apps
because we skipped steps below. Do not skip them.

Partners get compiled packages, never source. [`release/README.md`](./release/README.md) says how they are made and tested.

## Definition of Done

A release is complete only when ALL of these pass:

- [ ] **Release check (compiled packages)** passes on the release commit, and the release uses the files it made
- [ ] No source shipped: `sdk-X.Y.Z-sources.jar` answers 404 on maven.sellwild.com, and `npm pack @sellwild/react-native-sdk@X.Y.Z` has no `.ts` or `.tsx` file but the `.d.ts` ones (its `ios/` and `android/` are source on purpose: the app compiles them)
- [ ] iOS SPM: fresh `swift package resolve` pulls the new version
- [ ] iOS CocoaPods: `pod install --repo-update` in a **scratch project** (not this repo) installs the new version with `pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => 'X.Y.Z'` (CocoaPods trunk is read-only since 2026-12-02; see iOS Release Steps)
- [ ] Android: new AAR resolves from `https://maven.sellwild.com` (not Maven Local), including its transitive `com.sellwild:PrebidMobile-*` fork deps
- [ ] npm: `@sellwild/sdk-core` published before `@sellwild/react-native-sdk`, and a scratch RN app installs + builds
- [ ] Coexistence smoke test: scratch Podfile with `pod 'PrebidMobile', '~> 3.0'` + the git-tag `pod 'SellwildSDK'` line builds with 0 errors
- [ ] ObjC dual-import test: an **Objective-C** file with `@import PrebidMobile; @import SellwildPrebidSDK;` that *uses* types from both compiles clean (Swift-only tests miss "different definitions in different modules" errors — this is what broke 1.4.2 for a partner app)
- [ ] Only after all of the above: notify partners

## Past Misfires (why each rule exists)

| Version | What went wrong | Rule it created |
|---------|----------------|-----------------|
| 1.4.1 | Updated Package.swift but not SellwildSDK.podspec — CocoaPods users couldn't install | Always update BOTH distribution files |
| 1.4.2 | Tagged on GitHub but never ran `pod trunk push` — version didn't exist on the public trunk. Then the jsDelivr CDN purge webhook failed, hiding the fix for 30+ more minutes | Trunk-publish is a mandatory step; verify via scratch-project install, not `pod spec lint` |
| 1.4.1 (tag) | Re-pointed an existing tag, poisoning partner caches | Never move a tag — cut a new version |
| 1.10.0 | The RN Android bridge didn't compile on React Native 0.76 (`JSONObject(HashMap<String, Any>)` needs a cast), and the RN guide omitted the Maven repository and the Kotlin 1.9 stdlib pin. Only the RN 0.74 demo app had ever built it | Scratch RN app on the current CLI is part of the RN verification; fixed in 1.10.1 |
| 1.10.0 | `pod trunk push` exited 0 but published nothing: CocoaPods trunk became read-only on 2026-12-02 | No trunk push; CocoaPods users install from the git tag. Check `pod trunk info`, never the push's exit code |
| 1.4.2 | Public @objc types (AdUnit, ResultCode, etc.) kept upstream ObjC names — A partner app's ObjC code importing both modules got "different definitions in different modules". Our coexistence test was Swift-only and never caught it | ObjC dual-import compile test is part of the Definition of Done; fixed in 1.4.3 via `@objc(SWPB*)` names |

## iOS Release Steps

**CocoaPods trunk is read-only since 2026-12-02.** It accepts no new podspecs; everything already on it stays installable (SellwildSDK up to 1.9.0, SellwildPrebid / SellwildPrebidGAMEventHandlers up to 1.4.5). `pod trunk push` still exits 0 while publishing nothing. So the git tag is the whole iOS release: SPM resolves it, and CocoaPods users point their Podfile at it:

```ruby
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => 'X.Y.Z'
```

The podspec still has to be right, because CocoaPods reads `SellwildSDK.podspec` from the tag.

### 1. Fork repo (Antengo/sellwild-prebid-mobile-ios) — only if it changed

Bump all four podspecs (`SellwildPrebid`, `SellwildPrebidGAMEventHandlers`, `SellwildPrebidAdMobAdapters`, `SellwildPrebidMAXAdapters`) and `Package.swift`, tag, push. A new fork version can't reach trunk either, so from fork 1.5.0 CocoaPods users also need the fork pods from its tag:

```ruby
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

Tested for 1.11.0 to 1.12.2: with these two lines next to the git-tag `SellwildSDK` line and `pod 'PrebidMobile', '~> 3.0'`, `pod install` resolves all three from GitHub and the ObjC dual-import build is clean. Every install snippet (README, SETUP, DEPLOYMENT, docs-site guides) carries them.

At launch, an app with both `PrebidMobile` and the fork logs `Class OMIDPrebidorg… is implemented in both` for the OMSDK classes: `OMSDK_Sellwild.xcframework` is upstream's OMSDK binary renamed, with its classes unchanged. It has been that way since the fork began and both copies are the same OMSDK build, so it's harmless; renaming the classes means rebuilding OMSDK.

### 2. This repo (sellwild-sdk)

Bump the version in the files listed in Hard Rules (podspec `s.version`, and the fork pins in the podspec and `Package.swift` if the fork changed). Merge the release PR, then run **Release check (compiled packages)** on the merge commit (`gh workflow run release-check-compiled.yml`) and download its `ios-release` artifact. Run by hand, it refuses a version that is released already. `built-from.json` in the artifact names the commit it was built from: check that it is the merge commit.

(Until the source moves to its own private repo, skip the rest of this step and tag the merge commit instead: `git tag -a X.Y.Z <merge-sha> -F <message-file> && git push origin refs/tags/X.Y.Z`.)

The public repo, `Antengo/sellwild-sdk`, holds only that artifact's `repo/` folder, with the licenses of the software we ship inside it. Commit it there, then make the GitHub release **with the zips attached in the same command**: SPM and CocoaPods download them as soon as they see the tag, and check their checksums.

```bash
gh release create X.Y.Z --repo Antengo/sellwild-sdk --target <public-repo-sha> \
  --title X.Y.Z --notes-file <notes> ios-release/assets/*.zip
```

Never replace a zip of a release: the checksum in the tagged files would no longer match, and every install would fail. Cut a new version instead.

### 3. Verify (mandatory, from scratch projects)

- **SPM:** a package with `.package(url: "https://github.com/Antengo/sellwild-sdk.git", exact: "X.Y.Z")`; `swift package resolve` must pin the tagged commit, and a simulator build must succeed.
- **CocoaPods:** a Podfile with `use_frameworks! :linkage => :static`, `pod 'PrebidMobile', '~> 3.0'` and the git-tag `SellwildSDK` line, plus an Objective-C file that `@import`s both `PrebidMobile` and `SellwildPrebidSDK` and uses types from each. `pod install --repo-update` must install X.Y.Z and the build must have 0 errors.

The CocoaPods check runs on GitHub, so it needs no CocoaPods on the release machine: **Actions > Release check (CocoaPods) > Run workflow**, with the version, after the tag is pushed (`gh workflow run release-check-cocoapods.yml -f version=X.Y.Z`). It installs the tag into the scratch app in [`release-checks/cocoapods`](./release-checks/cocoapods), checks the installed version, and builds it with the Objective-C dual-import file.

**Xcode 27:** pods that target iOS below 15 fail to build for the simulator. Scratch Podfiles need `platform :ios, '15.0'` and a `post_install` hook that raises every pod target's `IPHONEOS_DEPLOYMENT_TARGET` to 15.0.

## Android Release Steps

```bash
# 1. Bump version in build.gradle.kts (publishing block)
# 2. Publish with a Java 17 JDK (system Java 25 breaks Gradle), from the tag:
JAVA_HOME="$(brew --prefix openjdk@17)/libexec/openjdk.jdk/Contents/Home" \
  ./gradlew publishReleasePublicationToMavenLocal

# 3. Upload ONLY the new version folder. Maven Local's metadata lists just the
#    new version, so never sync it over the bucket's maven-metadata.xml:
aws s3 sync ~/.m2/repository/com/sellwild/sdk/X.Y.Z/ s3://maven.sellwild.com/releases/com/sellwild/sdk/X.Y.Z/ \
  --cache-control "max-age=86400,public" --exclude "maven-metadata-local.xml*" --exclude "*-sources.jar*"
#    Then download the bucket's sdk/maven-metadata.xml, add X.Y.Z to <versions>,
#    set <latest>/<release> to X.Y.Z and <lastUpdated> to now (UTC), regenerate
#    its .md5/.sha1/.sha256/.sha512 (bare hash, no newline) and upload all five.

# 4. Invalidate CloudFront (distribution E16P8KJDWTNW2W):
aws cloudfront create-invalidation --distribution-id E16P8KJDWTNW2W --paths "/releases/com/sellwild/*"

# 5. Verify the AAR is publicly reachable:
curl -sI https://maven.sellwild.com/releases/com/sellwild/sdk/X.Y.Z/sdk-X.Y.Z.aar  # expect 200
```

If the fork (Antengo/prebid-mobile-android) changed, publish its modules the same
way first (PrebidMobile-core, PrebidMobile-gamEventHandlers, omsdk-android), under
the `com.sellwild` group on maven.sellwild.com. The SDK must depend on
`com.sellwild:PrebidMobile-*`, never the JitPack coordinate
(`com.github.Antengo.prebid-mobile-android`): the AAR's POM carries that
dependency to partners, and they only have maven.sellwild.com. Before
publishing, check the fork version the SDK pins resolves there:

```bash
curl -sI https://maven.sellwild.com/releases/com/sellwild/PrebidMobile-core/<ver>/PrebidMobile-core-<ver>.pom  # expect 200
```

**Boltive (Android).** The SDK depends on Boltive's AAR, which lives only on
packagecloud (`com.boltive:boltive-sdk`), and partners only have maven.sellwild.com.
Before the first release that ships Boltive, mirror the AAR and POM byte-for-byte
to maven.sellwild.com under its **original** coordinate (`com.boltive:boltive-sdk`).
Don't rename it into `com.sellwild` the way omsdk-android is: a partner that
already depends on Boltive would then get two copies of the same classes
(duplicate-class build failure). With the original coordinate, Gradle dedupes it
and the higher version wins. Our install docs scope maven.sellwild.com to
`com\.sellwild.*`, so update that filter to include `com\.boltive`. Partners
who copied the old filter must update it too, so call it out in the release
notes. Then drop the packagecloud repo from `settings.gradle.kts`. Boltive's
license is proprietary: get their OK to redistribute first. iOS needs nothing extra: the `Boltive` pod is on trunk, and
the SPM `binaryTarget` points at Boltive's own zip.

## npm Release Steps (React Native)

Publish **after** the iOS pod and Android AAR are live: the RN bridge compiles
against them (`react-native/android/build.gradle` pins `com.sellwild:sdk`, and
`SellwildSDK-RN.podspec` requires `SellwildSDK >= <this version>`).

CI compiles both bridges on every pull request (`react-native bridge` jobs in
`.github/workflows/ci.yml`), through `samples/demo-app` and against the SDK in
the checkout, not the published one. So a bridge that calls an SDK method newer
than its pin passes CI and still needs the pin raised at release.

```bash
# 1. Versions in lockstep with the native release:
#    - core/package.json            "version"
#    - react-native/package.json    "version" AND "@sellwild/sdk-core": "^X.Y.Z"
#    - react-native/android/build.gradle   implementation "com.sellwild:sdk:X.Y.Z"

# 2. Core FIRST. RN imports core APIs (eventQueue.setPlatform, SellwildGeo /
#    SellwildEid types) at module load, so publishing RN against an older core
#    crashes host apps on launch.
# npm publishing needs the package owner's login and authenticator approval.
#    Publish the folders of the npm-packages artifact (or of
#    `node release/npm-pack.mjs <new folder>`), never core/ or react-native/:
#    those hold the source, and their prepublishOnly refuses.
npm publish ./npm-packages/core
npm view @sellwild/sdk-core version  # expect X.Y.Z

# 3. Then RN. The scratch-app check below is what proves the published pair works.
npm publish ./npm-packages/react-native
npm view @sellwild/react-native-sdk version  # expect X.Y.Z

# 4. Refresh RN's lockfile against the now-published core and commit it
#    (until then `npm ci` in react-native/ fails: the lockfile still pins the
#    previous core range).
cd react-native && npm install --legacy-peer-deps && git commit -am "chore(rn): refresh lockfile for core X.Y.Z"
```

This check runs on GitHub: **Actions > Release check (React Native scratch app) > Run workflow**, with the version, after both npm packages are published (`gh workflow run release-check-react-native.yml -f version=X.Y.Z`). It creates the app, applies the guide's install steps and builds both platforms; see [`release-checks/react-native`](./release-checks/react-native). By hand, the steps are:

Verify in a scratch RN app made with the current React Native CLI (not only the
repo's demo app, which is on RN 0.74): `npm install @sellwild/react-native-sdk@X.Y.Z`,
add the git-tag `pod 'SellwildSDK'` line to `ios/Podfile` (the RN pod requires
`SellwildSDK >= X.Y.Z`, which isn't on trunk), add the Maven repository (and the
`kotlin-stdlib` pin on Kotlin 1.9) from the React Native guide's Android Gradle setup
to `android/build.gradle`, then build both platforms. Import errors or unresolved
native symbols mean a version pin above was missed.

On this release machine (Xcode 27), React Native 0.76's `fmt` pod also needs
`CLANG_CXX_LANGUAGE_STANDARD = c++17`, set after `react_native_post_install` in the
scratch Podfile. That's a local workaround, not a partner step.

## Hard Rules

1. **Never move an existing tag.** Cut a new patch version instead.
2. **Never announce a release based on `pod spec lint` or a local build.** Only a clean-environment install counts.
3. **Version numbers stay in lockstep** across `SellwildSDK.podspec`, `android/build.gradle.kts`, `SDK_VERSION` in `SellwildSDK.kt` and `core/src/config.ts`, `sdkVersion` in `SellwildRemoteConfig.swift`, both `package.json` files (and RN's `@sellwild/sdk-core` range), the RN bridge's `com.sellwild:sdk` pin, and the README install line. `Package.swift` pins only the fork. `release/versions.mjs` checks all but the README and stops the npm and iOS packages when they differ.
4. **Fork before SDK.** Tag and release the fork before the SDK version that pins it.
