# Compiled packages

Partners get compiled packages. This folder makes them and tests them; the source stays in this repo.

| Platform | What partners get | Made by |
|---|---|---|
| iOS | Two XCFrameworks (`SellwildSDK` and the Prebid fork it links) and the fork's OMSDK, as zips on a GitHub release. The public repo holds only `Package.swift`, the podspec, the README and the license | `release/ios/build.sh`, then `release/assemble.mjs` |
| Android | The AAR, shrunk and scrambled by R8, without a sources jar | `android/build.gradle.kts` |
| npm | One minified file and type declarations per package. React Native's bridge files stay readable, because the app compiles them | `release/npm-pack.mjs` |

npm and Android ship this way from the next release. iOS does once the source has moved to its own private repo: until then `Antengo/sellwild-sdk` holds the source, and iOS is released by tagging it, as before.

What partners type does not change: same repo address, tags, pod names, module names and npm names.

## Make a release's files

Run **Actions > Release check (compiled packages)** on the release commit. When it passes, take its artifacts:

- `ios-release`: `repo/` is the content of the public repo, `assets/` the zips for the GitHub release, and `built-from.json` the commit they were made from.
- `npm-packages`: `core/` and `react-native/`, ready for `npm publish`.

By hand, each into a new folder (the scripts never delete or overwrite one):

```bash
bash release/ios/build.sh build/release/ios-1            # about 2 minutes
node release/assemble.mjs build/release/ios-1 build/release/public-1 --release
bash release/check/ios.sh build/release/ios-1 build/release/check-1
node release/npm-pack.mjs build/release/npm-1
(cd android && ./gradlew assembleRelease) && node release/check/android.mjs
```

Use the oldest Xcode we support for `build.sh` (CI has 16.4). An older Swift compiler can't read an interface written by a newer one, and `inspect.mjs` refuses one that only new compilers read. For a local test on a new Xcode, set `ALLOW_NEW_SWIFT_INTERFACE=1`.

## Things to know

- **One version.** `versions.mjs` reads the version from every file that holds one. Nothing is packed while they differ. `assemble.mjs --release` also refuses a version that is released already, and a checkout with changes that are not in a commit.
- **Only files in git go into the npm packages.** `core/` and `react-native/` are marked private, so npm refuses to publish them from here.
- **Licenses.** The Prebid fork we ship is under the Apache License 2.0, which has to go along with it. `package.mjs` takes it from the fork, and `assemble.mjs` puts it in the public repo's `licenses/`.
- **The Android library is shrunk and scrambled.** R8 removes code nobody calls and gives short names (`com.sellwild.sdk.a`) to every class an app can't call, and to all private members. What stays readable is on the list in `android/proguard-rules.pro`: `PublicApiRulesTest` fails when that list isn't exactly the public classes, and `release/check/android.mjs` checks the finished AAR. Names of `internal` members of a public class stay too.
- **To read an Android stack trace** from a released SDK (in a failure report, `(SDK:123)` marks our lines), build the same tag again with `./gradlew assembleRelease` in `android/`, which makes the same names, and run `$ANDROID_HOME/cmdline-tools/latest/bin/retrace android/build/outputs/mapping/release/mapping.txt trace.txt`. `mapping.txt` undoes the scrambling: never publish it or upload it from a public repo's CI.
- **Both iOS frameworks come from one build.** `SellwildSDK` is compiled against the fork's stable interface. The fork's CocoaPods pod is built with that interface from source, so CocoaPods users keep the fork pods. Swift Package Manager would build the fork without it, so SPM users get our build of the fork.
- **`interface.mjs` rewrites type names.** The module `SellwildSDK` has a type `SellwildSDK`, so an app can't read the full names an older Xcode writes, such as `SellwildSDK.SellwildConfig`. A build on a new Xcode doesn't show this problem. It stops the build when a nested type has the name of a top-level one, because then the short name is wrong.
- **The frameworks are static**, like Google Mobile Ads. A dynamic one would put a second copy of Google's classes in the app.
- **`SellwildSDKDependencies` is an empty target.** SPM binary targets can't declare dependencies.
- **`inspect.mjs` fails the build** on any file that is not on its short list, and on build paths, notes that point into this repo, debug info or a missing processor type. Public names and doc comments stay readable: apps need them. Internal type names also stay in the binary, as in any Swift or Kotlin library, so compiled code is hard to read but is not a secret. Never put a key in the SDK.
- **Crash reports** from an app show our function names, but no line numbers for our code. For line numbers, build the same tag again and keep the debug info.
