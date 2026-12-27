# React Native scratch-app release check

The last check in [RELEASING.md](../../RELEASING.md): a fresh React Native app, made with the current React Native CLI, installs the **published** `@sellwild/react-native-sdk` and builds on both platforms. The repo's demo app is on React Native 0.74 and takes the SDK from the checkout, so it can't catch a bridge that fails on a newer React Native or a package that was published wrong (1.10.0 did both).

Run it from GitHub after the npm packages are published: **Actions > Release check (React Native scratch app) > Run workflow**, with the released version.

What it does:

1. Creates an app with `@react-native-community/cli init`.
2. Installs `@sellwild/react-native-sdk@X.Y.Z` from npm.
3. `patch-app.mjs` applies the guide's install steps: the three pods by git tag and static frameworks in `ios/Podfile`, Sellwild's Maven repository in `android/build.gradle`, and `App.tsx`, the guide's feed example.
4. Checks that autolinking found the package and that the JavaScript bundle builds.
5. Builds Android (`assembleDebug`) and iOS (simulator).

If a step here has to differ from the guide, the guide is wrong for that React Native version: fix the guide too.
