# Android Guide

Everything you need to add the Sellwild SDK to a native Android app: install, configure, show the marketplace feed and banners, and handle the lifecycle. For a shorter walkthrough, see [Quick Start](/guide/quick-start).

## Requirements

| Item | Value |
|---|---|
| `minSdk` | 23 (Android 6.0) |
| `compileSdk` | 36 recommended |
| Java / JVM target | 17 |
| Kotlin | 1.9 or later |
| SDK version | 1.11.2 |

The SDK brings in Google Mobile Ads (`play-services-ads` 23.6.0) and its own copy of Prebid Mobile. That copy lives under a separate package name, so it doesn't clash with a Prebid Mobile version your app already uses.

## Install

### 1. Add the Sellwild Maven repository

The SDK and some of its dependencies are published only to `https://maven.sellwild.com/releases`. Add it next to `google()` and `mavenCentral()`.

In `settings.gradle.kts`:

```kotlin
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven { url = uri("https://maven.sellwild.com/releases") }
    }
}
```

In `settings.gradle` (Groovy):

```groovy
dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
        maven { url "https://maven.sellwild.com/releases" }
    }
}
```

If your project still declares repositories in the root `build.gradle` (`allprojects { repositories { … } }`), add the same `maven` line there instead.

### 2. Add the dependency

In `app/build.gradle.kts`:

```kotlin
dependencies {
    implementation("com.sellwild:sdk:1.11.2")
}
```

In `app/build.gradle` (Groovy):

```groovy
dependencies {
    implementation "com.sellwild:sdk:1.11.2"
}
```

`SellwildSDK.configure()` is a `suspend` function, so your app needs coroutines. Most apps already have them through `androidx.lifecycle:lifecycle-runtime-ktx` (for `lifecycleScope`). The Compose wrapper (`SellwildFeed`) uses your app's own Compose dependencies; apps without Compose can use the View classes.

## Manifest

Add your Google Mobile Ads app ID inside `<application>`. It is required: Google Mobile Ads stops the app at startup without it.

```xml
<application>
    <meta-data
        android:name="com.google.android.gms.ads.APPLICATION_ID"
        android:value="ca-app-pub-XXXXXXXXXXXXXXXX~YYYYYYYYYY" />
</application>
```

Use your app's AdMob or Ad Manager app ID. If you don't have one, ask your Sellwild contact.

The SDK merges these entries into your manifest, so you don't add them yourself:

- `android.permission.INTERNET` and `android.permission.ACCESS_NETWORK_STATE`
- A small, non-exported content provider (`com.sellwild.sdk.SellwildInitProvider`) that starts the SDK when your app starts. It serves no data.

Google Mobile Ads merges its own entries as well. All SDK traffic is HTTPS, so you don't need a network security config or `usesCleartextTraffic`.

## Configure

Call `SellwildSDK.configure()` once per launch and pass the result to every feed and banner. Sellwild gives you the partner code and the app slug (see [Before you start](/guide/before-you-start)).

```kotlin
import android.os.Bundle
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.sellwild.sdk.SellwildConfig
import com.sellwild.sdk.SellwildSDK
import kotlinx.coroutines.launch

class MainActivity : AppCompatActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        lifecycleScope.launch {
            val config: SellwildConfig = SellwildSDK.configure(
                partnerCode = "YOUR_PARTNER_CODE",
                slug = "YOUR_APP_SLUG",
            )
            // Pass config to SellwildFeedView / SellwildAdView.
        }
    }
}
```

`configure()` downloads your app's settings from Sellwild, then starts the ad SDKs in the background, so the first ad loads faster. You don't need to call anything else to warm them up.

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

### Overrides

Use `overrides` to set the few values that belong to your app. It receives the downloaded config and returns a changed copy.

```kotlin
val config = SellwildSDK.configure(
    partnerCode = "YOUR_PARTNER_CODE",
    slug = "YOUR_APP_SLUG",
    timeoutMs = 5000,
) { remote ->
    remote.copy(
        appBundleId = "com.example.myapp",
        appStoreUrl = "https://play.google.com/store/apps/details?id=com.example.myapp",
        debug = BuildConfig.DEBUG,
    )
}
```

| Field | What it does |
|---|---|
| `appBundleId` | Your package name, sent with ad requests. Usually set by Sellwild already. |
| `appStoreUrl` | Your Google Play URL, sent with ad requests. Usually set by Sellwild already. |
| `geo` | A `SellwildGeo` with location you already know. See [Audience signals](/guide/audience-signals). |
| `debug` | Turns on verbose ad logs in Logcat. Use only in debug builds. |

### If the download fails

`configure()` doesn't throw. It waits up to `timeoutMs` (default 5000), then:

- **Network error or timeout:** returns the last config it saved on this device for the same partner code and slug.
- **Nothing saved yet** (for example, the first launch is offline): returns a default config. Listings can still load, but it has no ad placements, so the feed shows no ads and banners load nothing until a later `configure()` succeeds.
- **Sellwild has removed the config:** deletes the saved copy and returns the default config.

## Marketplace feed

`SellwildFeedView` shows marketplace listings with ads mixed in. Sellwild sets the order of listings and ads, and the feed brings its own ad placements, so you don't pass zone IDs to it.

### Views

```kotlin
import android.os.Bundle
import android.util.Log
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.sellwild.sdk.SellwildFeedView
import com.sellwild.sdk.SellwildListing
import com.sellwild.sdk.SellwildSDK
import kotlinx.coroutines.launch

class FeedActivity : AppCompatActivity() {

    private lateinit var feedView: SellwildFeedView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        feedView = SellwildFeedView(this)
        setContentView(feedView)

        feedView.listener = object : SellwildFeedView.Listener {
            override fun onListingTap(listing: SellwildListing): Boolean {
                return false // false = the SDK opens the listing in Custom Tabs
            }

            override fun onFeedReady(listingCount: Int) {
                Log.d("Sellwild", "Feed ready with $listingCount listings")
            }

            override fun onError(message: String) {
                Log.e("Sellwild", "Feed error: $message")
            }
        }

        lifecycleScope.launch {
            val config = SellwildSDK.configure(
                partnerCode = "YOUR_PARTNER_CODE",
                slug = "YOUR_APP_SLUG",
            )
            feedView.setup(config)
            feedView.load()
        }
    }

    override fun onDestroy() {
        feedView.destroy()
        super.onDestroy()
    }
}
```

You can also put `SellwildFeedView` in an XML layout (`<com.sellwild.sdk.SellwildFeedView … />`) and call `setup(config)` and `load()` on it. Call `refresh()` to fetch listings again.

### Jetpack Compose

```kotlin
import android.util.Log
import androidx.compose.runtime.Composable
import com.sellwild.sdk.SellwildConfig
import com.sellwild.sdk.SellwildFeed

@Composable
fun MarketplaceScreen(config: SellwildConfig) {
    SellwildFeed(
        config = config,
        onListingTap = { listing ->
            false // false = the SDK opens the listing in Custom Tabs
        },
        onError = { message -> Log.e("Sellwild", "Feed error: $message") },
    )
}
```

`SellwildFeed` fills the available space by default; pass a `modifier` to change that. It has `onListingTap`, `onAdImpression`, `onAdClicked`, `onLoad` and `onError`. For the other feed callbacks (`onFeedReady`, `onHouseAdImpression`, `onContentHeightChanged`), host a `SellwildFeedView` in an `AndroidView` instead.

### Inside a scrolling screen

By default the feed scrolls itself and should fill the screen. To place it inside your own `ScrollView` or `NestedScrollView`, turn off its scrolling and size it from its content height:

```kotlin
import androidx.core.view.updateLayoutParams
import com.sellwild.sdk.SellwildFeedView

fun embedFeed(feedView: SellwildFeedView) {
    feedView.scrollEnabled = false
    feedView.listener = object : SellwildFeedView.Listener {
        override fun onContentHeightChanged(feedView: SellwildFeedView, heightDp: Int) {
            val density = feedView.resources.displayMetrics.density
            feedView.updateLayoutParams { height = (heightDp * density).toInt() }
        }
    }
}
```

With scrolling off, the feed draws all its rows at once and pull-to-refresh is off, so call `feedView.refresh()` yourself when you want new listings. You can also read the current height from `feedView.contentHeightDp`. See [Ad sizes](/guide/ad-sizes) for how slots resize.

## Banners

`SellwildAdView` shows one ad in a fixed slot. Pass the ad size and the zone ID for that placement. Sellwild provides the zone IDs (see [Before you start](/guide/before-you-start)). Without a zone ID the banner loads nothing and reports `onAdFailed`.

```kotlin
import android.os.Bundle
import android.util.Log
import android.widget.FrameLayout
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.sellwild.sdk.AdSize
import com.sellwild.sdk.SellwildAdView
import com.sellwild.sdk.SellwildSDK
import kotlinx.coroutines.launch

class ArticleActivity : AppCompatActivity() {

    private lateinit var adView: SellwildAdView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val container = FrameLayout(this)
        setContentView(container)

        adView = SellwildAdView(this)
        adView.listener = object : SellwildAdView.Listener {
            override fun onAdImpression(adView: SellwildAdView, zoneId: String) {
                Log.d("Sellwild", "Ad rendered in zone $zoneId")
            }

            override fun onAdFailed(adView: SellwildAdView, message: String) {
                Log.d("Sellwild", "No ad: $message")
            }
        }
        container.addView(adView)

        lifecycleScope.launch {
            val config = SellwildSDK.configure(
                partnerCode = "YOUR_PARTNER_CODE",
                slug = "YOUR_APP_SLUG",
            )
            adView.setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
            adView.load()
        }
    }

    override fun onResume() {
        super.onResume()
        adView.resume()
    }

    override fun onPause() {
        adView.pause()
        super.onPause()
    }

    override fun onDestroy() {
        adView.destroy()
        super.onDestroy()
    }
}
```

Sizes are `AdSize.BANNER_320x50`, `MREC_300x250`, `LEADERBOARD_728x90`, `HALF_PAGE_300x600` and `WIDE_SKYSCRAPER_160x600`. A placement can accept more than one size; `onAdResize` tells you the size that rendered. See [Ad sizes](/guide/ad-sizes).

Banners may refresh on a schedule Sellwild sets. Refresh stops while the banner is paused.

### Banners in Compose

The SDK has no Compose banner wrapper. Host `SellwildAdView` in an `AndroidView`:

```kotlin
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.sellwild.sdk.AdSize
import com.sellwild.sdk.SellwildAdView
import com.sellwild.sdk.SellwildConfig

@Composable
fun SellwildMrec(config: SellwildConfig, modifier: Modifier = Modifier) {
    AndroidView(
        modifier = modifier.size(300.dp, 250.dp),
        factory = { context ->
            SellwildAdView(context).apply {
                setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
                load()
            }
        },
        onRelease = { adView -> adView.destroy() },
    )
}
```

## Listing taps

`onListingTap` returns a `Boolean`:

- `false`: the SDK opens the listing in Chrome Custom Tabs.
- `true`: you handle the tap, for example by opening your own screen. To open the same page the SDK would, use `listing.tapUrl(config.partnerCode, config.bhTag)`.

## Your own listing UI

To draw listings yourself, fetch them with `SellwildAPIClient`. `fetchListings` is a `suspend` function and returns a `Result`.

```kotlin
import android.content.Context
import android.util.Log
import com.sellwild.sdk.SellwildAPIClient
import com.sellwild.sdk.SellwildConfig
import com.sellwild.sdk.SellwildListing

suspend fun loadListings(context: Context, config: SellwildConfig): List<SellwildListing> {
    val client = SellwildAPIClient(context)
    return client.fetchListings(config)
        .onFailure { Log.e("Sellwild", "Listings failed", it) }
        .map { response -> response.listings }
        .getOrDefault(emptyList())
}

fun describe(listing: SellwildListing, config: SellwildConfig): String {
    val price = listing.displayPrice?.let { "${listing.currency ?: ""} $it" } ?: ""
    val photo = listing.primaryPhotoUrl
    val link = listing.tapUrl(config.partnerCode, config.bhTag)
    return "${listing.title} $price $photo $link"
}
```

Useful fields on `SellwildListing`: `id`, `title`, `price`, `currency`, `displayPrice` (whole number, or null when there is no price), `photos`, `primaryPhotoUrl`, `user` (seller), and `tapUrl(...)` for the link to open. Photo addresses can be `https` URLs or inline `data:` images, so use an image loader that handles both.

A `SellwildAPIClient` keeps fetched listings in memory; call `clearCache()` to fetch fresh ones. Listings you draw yourself carry no ads, so add `SellwildAdView` slots where you want them.

## Lifecycle

| Call | Feed (`SellwildFeedView`) | Banner (`SellwildAdView`) |
|---|---|---|
| `pause()` | — | In `onPause`. Stops refresh. |
| `resume()` | — | In `onResume`. Restarts refresh, or loads if the first load never finished. |
| `destroy()` | In `onDestroy` / `onDestroyView`. Also destroys the feed's ad rows. | In `onDestroy` / `onDestroyView`. |

Don't reuse a view after `destroy()`; create a new one.

## Callbacks

Feed listener (`SellwildFeedView.Listener`): `onListingTap`, `onLoad`, `onFeedReady`, `onAdImpression`, `onHouseAdImpression`, `onAdClicked`, `onError`, `onContentHeightChanged`.

Banner listener (`SellwildAdView.Listener`): `onAdLoaded`, `onAdImpression`, `onAdClicked`, `onAdFailed`, `onAdResize`, `onHouseAdImpression`, `onAdBlocked`.

All methods have empty defaults, so override only the ones you need. `onAdImpression` fires when an ad creative renders; it is not a billing or viewability count. House-ad callbacks mean an unpaid Sellwild fill. See [Ad events](/guide/ad-events) for when each one fires.

## Privacy and audience signals

The SDK reads consent from your consent management platform automatically. See [Privacy](/guide/privacy) for consent, what the SDK collects and stores, and how to fill in the Google Play Data safety form.

To pass your own user IDs or location, see [Audience signals](/guide/audience-signals).

## R8 and ProGuard

The SDK ships its own consumer rules, applied automatically. You don't need to add anything to `proguard-rules.pro`.

## Debugging

Set `debug = true` in `overrides` (see [Overrides](#overrides)) to get verbose ad logs. Filter Logcat by `Sellwild` to see SDK messages, and log `onAdFailed` / `onError` messages while you integrate.

## Troubleshooting

**Build can't resolve `com.sellwild:sdk` or its dependencies.** The `maven.sellwild.com/releases` repository is missing. Add it where your project declares repositories (see [Install](#install)).

**App stops at startup with a Google Mobile Ads error.** The `com.google.android.gms.ads.APPLICATION_ID` meta-data is missing from your manifest.

**The feed shows listings but no ads, or banners never load.** Check that the partner code and slug match what Sellwild gave you, and that `configure()` could reach the network at least once (see [If the download fails](#if-the-download-fails)). For banners, check that you passed a zone ID. Log `onAdFailed` messages; no fill now and then is normal.

**The feed is empty or zero height inside a scroll view.** Set `scrollEnabled = false` and size the feed from `onContentHeightChanged` (see [Inside a scrolling screen](#inside-a-scrolling-screen)).

More fixes are in [Troubleshooting](/guide/troubleshooting).

## Support

Email [sdk@sellwild.com](mailto:sdk@sellwild.com) with your partner code, app slug, SDK version and any Logcat output.
