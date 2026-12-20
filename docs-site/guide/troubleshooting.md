# Troubleshooting

Start by turning on [debug logging](#turn-on-debug-logging), then find your symptom below.

## No ads show

### Wrong partner code or slug

`configure()` never throws. If Sellwild has no settings for the partner code and slug you passed, it returns defaults with no ad placements: the feed shows listings but no ads, and banners fail.

Check the two strings against what Sellwild sent you; they are case-sensitive. Then open this URL in a browser, with your values filled in:

```
https://widget.sellwild.com/app/YOUR_PARTNER_CODE/YOUR_APP_SLUG.json
```

If it doesn't return JSON, ask Sellwild to check your app's setup.

Make sure your app waits for `configure()` to finish and passes the config it returns to your views.

### Banner has no zone ID

A banner without a `zoneId` requests no ad. Its failure callback fires straight away, with a message saying it has no zone ID (on iOS, `SellwildAdError.missingZoneIdForPrebidOnly`). Pass the zone ID Sellwild gave you for that slot to `SellwildAdView(config:adSize:zoneId:)`, `setup(config, adSize, zoneId)` or `<SellwildBanner zoneId=…>`. See [Before you start](/guide/before-you-start). The feed doesn't need zone IDs.

### Ads load before consent is stored

The SDK reads the consent your consent tool (CMP) stores on the device, when each ad is requested. If a banner or feed loads before the consent tool has stored its result, that request goes out without consent, and in regions that need consent, demand partners may not bid on it. Show the consent prompt and wait for it to finish before you show ads on the first screen. See [Privacy and consent](/guide/privacy).

### No ad won

Sometimes no demand partner bids, and the failure callback fires with a no-fill message. If Sellwild has house ads on for your app, a house ad shows instead and the house-ad callback fires. This is normal now and then. If it happens on every request, check the items above, then [contact Sellwild](#contact-sellwild).

## The app crashes at launch

### iOS: missing `GADApplicationIdentifier`

`configure()` starts Google Mobile Ads, which stops the app if `Info.plist` has no app ID. The exception says the Google Mobile Ads SDK was initialized without an application ID. Add your app ID:

```xml
<key>GADApplicationIdentifier</key>
<string>ca-app-pub-0000000000000000~0000000000</string>
```

### Android: missing `APPLICATION_ID`

Google Mobile Ads stops the app with an `IllegalStateException` that names `com.google.android.gms.ads.APPLICATION_ID`. Add your app ID inside `<application>` in `AndroidManifest.xml`:

```xml
<meta-data
    android:name="com.google.android.gms.ads.APPLICATION_ID"
    android:value="ca-app-pub-0000000000000000~0000000000" />
```

Use your own AdMob or Ad Manager app ID. See [Before you start](/guide/before-you-start).

## Install and build errors

### CocoaPods: "Unable to find a specification" or "could not find compatible versions"

Sellwild's pods are installed from Git tags, not from the CocoaPods trunk. Add all three lines to your `Podfile` (for React Native, `ios/Podfile`), then run `pod install --repo-update`:

```ruby
use_frameworks! :linkage => :static
pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '1.11.2'
pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '1.5.1'
```

On React Native, the `SellwildSDK` tag must match the version of `@sellwild/react-native-sdk` you installed. The deployment target must be iOS 15 or later.

### Gradle: "Could not find com.sellwild:sdk:1.11.2"

The SDK and its dependencies are published to Sellwild's Maven repository. Add it next to `google()` and `mavenCentral()`, in `settings.gradle` (`dependencyResolutionManagement`) or, for React Native, in the root `android/build.gradle`:

```groovy
repositories {
    google()
    mavenCentral()
    maven { url "https://maven.sellwild.com/releases" }
}
```

The same line fixes errors about `com.sellwild:PrebidMobile-core` or other `com.sellwild` artifacts.

### React Native Android: "compiled with an incompatible version of Kotlin"

If your app builds with Kotlin 1.9 and the build fails with an error that a module was compiled with an incompatible version of Kotlin, pin the Kotlin standard library to your app's version in the root `android/build.gradle`:

```groovy
subprojects {
    afterEvaluate {
        configurations.all {
            resolutionStrategy {
                force "org.jetbrains.kotlin:kotlin-stdlib:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-common:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-jdk7:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-jdk8:$kotlinVersion"
            }
        }
    }
}
```

The build also needs JDK 17.

### Android: R8 or ProGuard

The SDK ships its own keep rules, which R8 applies automatically. You don't need to add any. If a release build behaves differently from a debug build, send us the details (see [Contact Sellwild](#contact-sellwild)).

## Turn on debug logging

Set `debug` to `true` in the `configure` overrides, in debug builds only:

::: code-group

```swift [iOS]
let config = await SellwildSDK.configure(partnerCode: "YOUR_PARTNER_CODE", slug: "YOUR_APP_SLUG") { overrides in
    #if DEBUG
    overrides.debug = true
    #endif
}
```

```kotlin [Android]
val config = SellwildSDK.configure("YOUR_PARTNER_CODE", "YOUR_APP_SLUG") {
    it.copy(debug = BuildConfig.DEBUG)
}
```

```ts [React Native]
const config = await configure('YOUR_PARTNER_CODE', 'YOUR_APP_SLUG', {
  overrides: { debug: __DEV__ },
})
```

:::

With `debug` on:

- The ad auction library logs at debug level: each ad request and its result.
- On Android, the SDK also logs each banner render, failure and missing ad size to Logcat under the tags `SellwildAdView` and `SellwildNativeAdView`.
- On iOS, read the Xcode console and filter for `Sellwild`. The feed logs its listings fetch there even with `debug` off.

Turn it off for release builds.

## Contact Sellwild

Email [sdk@sellwild.com](mailto:sdk@sellwild.com) with:

- SDK version (1.11.2) and platform: iOS, Android or React Native (with the React Native version)
- Your partner code and app slug
- The zone ID of the slot, for a banner problem
- Device model and OS version, and whether it is a simulator or emulator
- What you expected and what happened, with the callbacks you received
- Logs captured with [debug logging](#turn-on-debug-logging) on, and any crash stack trace
