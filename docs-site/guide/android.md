# Android

Add the Sellwild SDK to a native Android app: install, configure, show the feed and banners, and handle the lifecycle. For the shortest path, see [Quick start](/guide/quick-start).

## Requirements

| Item | Value |
|---|---|
| `minSdk` | 23 (Android 6.0) |
| `compileSdk` | 36 recommended |
| Java / JVM target | 17 |
| Kotlin | 1.9 or later |
| SDK version | 1.15.0 |

You also need a partner code and slug from Sellwild, and a zone ID for each banner placement. See [Before you start](/guide/before-you-start).

The SDK brings in Google Mobile Ads (`play-services-ads` 23.6.0) and its own copy of Prebid Mobile under a separate package name, so it doesn't clash with a Prebid Mobile version your app already uses.

## Install

### 1. Add the Sellwild Maven repository

The SDK and some of its dependencies are published only to `https://maven.sellwild.com/releases`. Add it in `settings.gradle.kts`:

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

If your project declares repositories in the root `build.gradle` (`allprojects { repositories { … } }`), add the `maven` line there instead.

### 2. Add the dependency

In `app/build.gradle.kts`:

```kotlin
dependencies {
    implementation("com.sellwild:sdk:1.15.0")
}
```

In `app/build.gradle` (Groovy):

```groovy
dependencies {
    implementation "com.sellwild:sdk:1.15.0"
}
```

`SellwildSDK.configure()` is a `suspend` function; the examples call it from `lifecycleScope` (`androidx.lifecycle:lifecycle-runtime-ktx`). The Compose `SellwildFeed` uses your app's own Compose dependencies; apps without Compose use the View classes.

## Manifest

Add your Google Mobile Ads app ID inside `<application>`. It is required: without it, Google Mobile Ads crashes the app at startup.

```xml
<application>
    <meta-data
        android:name="com.google.android.gms.ads.APPLICATION_ID"
        android:value="ca-app-pub-XXXXXXXXXXXXXXXX~YYYYYYYYYY" />
</application>
```

Use your app's AdMob or Ad Manager app ID, or the one your Sellwild contact gives you.

The SDK merges these entries into your manifest for you:

- `android.permission.INTERNET` and `android.permission.ACCESS_NETWORK_STATE`
- A small, non-exported content provider (`com.sellwild.sdk.SellwildInitProvider`) that starts the SDK when your app starts. It serves no data.

All SDK traffic is HTTPS, so you don't need a network security config or `usesCleartextTraffic`.

## Configure

Call `SellwildSDK.configure()` once per launch, from a coroutine, and pass the result to every feed and banner. It downloads your app's settings from Sellwild and starts the ad SDKs, so the first ad loads faster.

```kotlin
val config = SellwildSDK.configure(
    partnerCode = "YOUR_PARTNER_CODE",
    slug = "YOUR_APP_SLUG",
) { remote ->
    remote.copy(
        appBundleId = "com.example.myapp",
        appStoreUrl = "https://play.google.com/store/apps/details?id=com.example.myapp",
        debug = BuildConfig.DEBUG,
    )
}
```

The `overrides` lambda is optional. It receives the downloaded config and returns a changed copy, for values your app knows:

| Field | What it does |
|---|---|
| `appBundleId` | Your package name, sent with ad requests. Usually set by Sellwild. |
| `appStoreUrl` | Your Google Play URL, sent with ad requests. Usually set by Sellwild. |
| `geo` | A `SellwildGeo` with location you already know. See [Audience signals](/guide/audience-signals). |
| `debug` | Logs ad requests in detail to Logcat. Use only in debug builds. |

Sellwild manages ad placements, demand, refresh and similar settings for your app remotely; ask your Sellwild contact to change them.

### If the download fails

`configure()` doesn't throw. It waits up to `timeoutMs` (a parameter, default 5000) for the download, then:

- **Network error or timeout:** returns the last config it saved on this device for the same partner code and slug.
- **Nothing saved yet** (for example, the first launch is offline): returns a default config. The feed then shows listings but no ads until a later `configure()` succeeds.
- **Sellwild has removed the config:** deletes the saved copy and returns the default config.

### Calling it more than once

From 1.15.0, `configure()` is safe to call on every screen. It returns settings downloaded in the last 5 minutes at once, and calls made at the same time share one download. After 5 minutes the next call downloads again and waits for it, so a change Sellwild makes reaches an open app within about 5 minutes. Your `overrides` run on every call. To force a new download, call `SellwildSDK.clearRemoteConfigCache()` first.

Before 1.15.0, every call downloads the settings, so call it once per launch and keep the result.

### Start without waiting for the download

When it has no recent settings, `configure()` waits for the download before it returns. Pass `useCachedConfigFirst = true` to get the settings saved by an earlier download at once; the SDK then downloads the current ones in the background and saves them for the next `configure()` call. A change Sellwild makes to your settings therefore reaches your app one call later, usually on the next launch. On a first launch, with nothing saved, the call waits as usual.

## Marketplace feed

`SellwildFeedView` shows marketplace listings with ads between them. Sellwild sets which listings appear and where the ads go, so you don't pass zone IDs to the feed.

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

After 1.15.0, the feed draws in steps, so a slow connection doesn't hold back the ads:

- If the listings take more than 1.5 seconds, the ads show first and the listings join them.
- `onLoad` and `onFeedReady` are called once per load, when the listings are on screen.
- Local listings, if Sellwild has turned them on for your app, are added up to 2 seconds later, below what the user has already seen. They aren't in the count.
- If `refresh()` fails, the listings on screen stay and `onError` is called.
- A feed that is put on screen while your app is in the background loads when the user comes back.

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

`SellwildFeed` fills the available space by default; pass a `modifier` to change that. It has `onListingTap`, `onAdImpression`, `onAdClicked`, `onLoad` and `onError`. For `onFeedReady`, `onHouseAdImpression` and `onContentHeightChanged`, host a `SellwildFeedView` in an `AndroidView`.

### Inside a scrolling screen

By default the feed scrolls itself and should fill the screen. To place it inside your own `ScrollView` or `NestedScrollView`, set `feedView.scrollEnabled = false`. The feed then wraps its content height and pull-to-refresh is off; call `refresh()` yourself when you want new listings. Code and details: [Ad sizes and layout: Feed inside a scroll view](/guide/ad-sizes#feed-inside-a-scroll-view).

### Dark mode

From 1.12.0, set `colorMode` to keep the feed's header text ("Marketplace" and "Powered by Sellwild") readable on light and dark screens. The header then switches to light or dark text when its own color would be hard to read. It is off unless you set it:

| `colorMode` | Use it when |
|---|---|
| `SellwildColorMode.SYSTEM` | Your app follows the device's dark mode. |
| `SellwildColorMode.LIGHT` or `DARK` | Your app has its own theme setting, or only one theme. The device's dark mode is ignored. |
| `SellwildColorMode.UNSPECIFIED` | Default. Nothing changes: the header keeps its configured colors. |

```kotlin
feedView.setup(config)
feedView.colorMode = if (isDarkTheme) SellwildColorMode.DARK else SellwildColorMode.LIGHT
```

With `LIGHT` or `DARK`, set it again if your app changes theme while the feed is on screen. In Compose, host `SellwildFeedView` in an `AndroidView` and set `colorMode` in its `update` block.

## Banners

`SellwildAdView` shows one ad in a fixed slot. Pass the ad size and the zone ID Sellwild gave you for that placement. Without a zone ID the banner loads nothing and reports `onAdFailed`.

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

    // Null until the config is here and setup() has run.
    private var adView: SellwildAdView? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val container = FrameLayout(this)
        setContentView(container)

        lifecycleScope.launch {
            val config = SellwildSDK.configure(
                partnerCode = "YOUR_PARTNER_CODE",
                slug = "YOUR_APP_SLUG",
            )
            val banner = SellwildAdView(this@ArticleActivity)
            banner.listener = object : SellwildAdView.Listener {
                override fun onAdImpression(adView: SellwildAdView, zoneId: String) {
                    Log.d("Sellwild", "Ad rendered in zone $zoneId")
                }

                override fun onAdFailed(adView: SellwildAdView, message: String) {
                    Log.d("Sellwild", "No ad: $message")
                }
            }
            container.addView(banner)
            banner.setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
            banner.load()
            adView = banner
        }
    }

    override fun onResume() {
        super.onResume()
        adView?.resume()
    }

    override fun onPause() {
        adView?.pause()
        super.onPause()
    }

    override fun onDestroy() {
        adView?.destroy()
        super.onDestroy()
    }
}
```

Call `setup()` before `load()`. Without it nothing loads, and after 1.15.0 `onAdFailed` says so. `resume()` before `setup()` does nothing: the first `onResume` usually runs before the config is here.

Sizes are `AdSize.BANNER_320x50`, `MREC_300x250`, `LEADERBOARD_728x90`, `HALF_PAGE_300x600` and `WIDE_SKYSCRAPER_160x600`. A placement can accept more than one size; `onAdResize` tells you the size that rendered. See [Ad sizes and layout](/guide/ad-sizes).

### Banners in Compose

The SDK has no Compose banner. Host `SellwildAdView` in an `AndroidView`, sized from the `AdSize`:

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
fun SellwildBannerSlot(
    config: SellwildConfig,
    size: AdSize,
    zoneId: String,
    modifier: Modifier = Modifier,
) {
    AndroidView(
        modifier = modifier.size(size.width.dp, size.height.dp),
        factory = { context ->
            SellwildAdView(context).apply {
                setup(config, size, zoneId = zoneId)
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
- `true`: you handle the tap, for example with your own screen. `listing.tapUrl(config.partnerCode, config.bhTag)` gives a link that opens the listing. After 1.15.0, prefer `feedView.urlFor(listing)`: it gives the exact link the SDK would open, or null when the listing has none. The tap is counted either way.

After 1.15.0, a listing opens its own link only when that is a full `http` or `https` address. Any other opens the listing's page on sellwild.com.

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
    val price = listing.displayPrice?.let { "${listing.currency.orEmpty()} $it" }.orEmpty()
    val photo = listing.primaryPhotoUrl
    val link = listing.tapUrl(config.partnerCode, config.bhTag)
    return "${listing.title} $price $photo $link"
}
```

Useful fields on `SellwildListing`: `id`, `title`, `price`, `currency`, `displayPrice` (whole number, or null when there is no price), `photos`, `primaryPhotoUrl`, `user` (seller), and `tapUrl(...)` for the link to open. After 1.15.0, use `tapUrl(config.partnerCode, config.bhTag, remoteJson = config.remoteJson)` to apply the link rules Sellwild sets for your app, as the feed does. Photo addresses can be `https` URLs or inline `data:` images, so use an image loader that handles both.

A `SellwildAPIClient` keeps fetched listings in memory; call `clearCache()` to fetch fresh ones. Listings you draw yourself carry no ads; add `SellwildAdView` slots where you want them.

## Lifecycle

Banners may refresh on a schedule Sellwild sets. From 1.12.1, they send no ad requests while your app is in the background.

| Call | Feed (`SellwildFeedView`) | Banner (`SellwildAdView`) |
|---|---|---|
| `pause()` | — | In `onPause`. Stops refresh. |
| `resume()` | — | In `onResume`, once `setup()` has run. Restarts refresh, or loads if the first load never finished. |
| `destroy()` | In `onDestroy` / `onDestroyView`. Also destroys the feed's ad rows. | In `onDestroy` / `onDestroyView`. |

Don't reuse a view after `destroy()`; create a new one.

## Callbacks

Feed listener (`SellwildFeedView.Listener`): `onListingTap`, `onLoad`, `onFeedReady`, `onAdImpression`, `onHouseAdImpression`, `onAdClicked`, `onError`, `onContentHeightChanged`.

Banner listener (`SellwildAdView.Listener`): `onAdLoaded`, `onAdImpression`, `onAdClicked`, `onAdFailed`, `onAdResize`, `onHouseAdImpression`, `onAdBlocked`.

Every method has an empty default, so override only the ones you need. `onAdImpression` fires when an ad creative renders; it is not a billing or viewability count. House-ad callbacks mean an unpaid Sellwild fill. After 1.15.0 the feed calls `onHouseAdImpression` each time an ad request comes back empty and a listing takes its slot, and not again when the same row is redrawn. See [Ad events](/guide/ad-events) for when each one fires.

## Privacy and audience signals

The SDK reads the consent your consent tool stores on the device. What it collects, stores and sends, and your Google Play Data safety answers: [Privacy and consent](/guide/privacy).

To pass your own user IDs or location, see [Audience signals](/guide/audience-signals).

## R8 and ProGuard

The SDK ships its own consumer rules. You don't need to add anything to `proguard-rules.pro`.

After 1.15.0 the rules also keep the names of the SDK's classes and methods, so that crash and hang reports can tell the SDK's code from yours. R8 still removes SDK code your app doesn't use, and your own code is built as before. The SDK itself also comes shrunk after 1.15.0: in a stack trace, a short class name such as `com.sellwild.sdk.a` is the SDK's own code. Send us the trace and the SDK version, and we can read it.

## Troubleshooting

**Build can't resolve `com.sellwild:sdk` or its dependencies.** The `maven.sellwild.com/releases` repository is missing. Add it where your project declares repositories (see [Install](#install)).

**App crashes at startup with a Google Mobile Ads error.** The `com.google.android.gms.ads.APPLICATION_ID` meta-data is missing from your manifest.

**The feed shows listings but no ads, or banners never load.** Check that the partner code and slug match what Sellwild gave you, and that `configure()` could reach the network at least once (see [If the download fails](#if-the-download-fails)). For banners, check that you passed a zone ID. Set `debug = true` and log `onAdFailed` messages; no fill now and then is normal.

**The feed has zero height inside a scroll view.** Set `scrollEnabled = false` (see [Inside a scrolling screen](#inside-a-scrolling-screen)).

**The feed's title is hard to read in dark mode.** Update to 1.12.0 or later and set `colorMode` (see [Dark mode](#dark-mode)).

More: [Troubleshooting](/guide/troubleshooting). Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com); include your partner code, slug, SDK version and any Logcat output.
