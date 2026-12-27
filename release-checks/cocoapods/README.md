# CocoaPods release check

A scratch app for the three CocoaPods checks in [RELEASING.md](../../RELEASING.md):

1. `pod install --repo-update` installs the released `SellwildSDK` from its git tag.
2. It builds next to upstream `PrebidMobile` with 0 errors.
3. `App/DualImport.m`, an Objective-C file, imports `PrebidMobile` and `SellwildPrebidSDK` and uses types from both.

Run it from GitHub: **Actions > Release check (CocoaPods) > Run workflow**, with the released version. It needs the tag to be pushed first.

To run it on a Mac with CocoaPods and XcodeGen:

```bash
cd release-checks/cocoapods
xcodegen generate
SELLWILD_SDK_TAG=X.Y.Z SELLWILD_FORK_TAG=<fork tag> pod install --repo-update
xcodebuild build -workspace ReleaseCheck.xcworkspace -scheme ReleaseCheck \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

The Xcode project, the workspace, `Pods/` and `Podfile.lock` are generated and not committed.
