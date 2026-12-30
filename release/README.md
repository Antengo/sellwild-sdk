# Compiled packages

Partners get compiled packages. This folder makes them and tests them; the source stays in this repo.

| Platform | What partners get | Made by |
|---|---|---|
| iOS | Two XCFrameworks (`SellwildSDK` and the Prebid fork it links) and the fork's OMSDK, as zips on a GitHub release. The public repo holds only `Package.swift`, the podspec, the README and the license | `release/ios/build.sh`, then `release/assemble.mjs` |
| Android | The AAR, without a sources jar | `android/build.gradle.kts` |
| npm | One minified file and type declarations per package. React Native's bridge files stay readable, because the app compiles them | `release/npm-pack.mjs` |

npm and Android ship this way from the next release. iOS does once the source has moved to its own private repo: until then `Antengo/sellwild-sdk` holds the source, and iOS is released by tagging it, as before.

What partners type does not change: same repo address, tags, pod names, module names and npm names.

## Make a release's files

Run **Actions > Release check (compiled packages)** on the release commit. When it passes, take its artifacts:

- `ios-release`: `repo/` is the content of the public repo, `assets/` the zips for the GitHub release.
- `npm-packages`: `core/` and `react-native/`, ready for `npm publish`.

By hand, each into a new folder (the scripts never delete or overwrite one):

```bash
bash release/ios/build.sh build/release/ios-1            # about 2 minutes
node release/assemble.mjs build/release/ios-1 build/release/public-1
bash release/check/ios.sh build/release/ios-1 build/release/check-1
node release/npm-pack.mjs build/release/npm-1
```

Use the oldest Xcode we support for `build.sh` (CI has 16.4). An older Swift compiler can't read an interface written by a newer one, and `inspect.mjs` refuses one that only new compilers read. For a local test on a new Xcode, set `ALLOW_NEW_SWIFT_INTERFACE=1`.

## Things to know

- **Both iOS frameworks come from one build.** `SellwildSDK` is compiled against the fork's stable interface. The fork's CocoaPods pod is built with that interface from source, so CocoaPods users keep the fork pods. Swift Package Manager would build the fork without it, so SPM users get our build of the fork.
- **`interface.mjs` rewrites type names.** The module `SellwildSDK` has a type `SellwildSDK`, so an app can't read the full names an older Xcode writes, such as `SellwildSDK.SellwildConfig`. A build on a new Xcode doesn't show this problem.
- **The frameworks are static**, like Google Mobile Ads. A dynamic one would put a second copy of Google's classes in the app.
- **`SellwildSDKDependencies` is an empty target.** SPM binary targets can't declare dependencies.
- **`inspect.mjs` fails the build** on source files, build paths or debug info in a framework. Public names and doc comments stay readable: apps need them. Internal type names also stay in the binary, as in any Swift or Kotlin library, so compiled code is hard to read but is not a secret. Never put a key in the SDK.
- **Crash reports** from an app show our function names, but no line numbers for our code. For line numbers, build the same tag again and keep the debug info.
