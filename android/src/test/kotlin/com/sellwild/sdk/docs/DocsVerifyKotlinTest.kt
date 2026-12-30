@file:Suppress("UnusedPrivateMember") // the doc blocks only have to compile

package com.sellwild.sdk.docs

import android.content.Context
import android.os.Bundle
import android.util.Log
import android.widget.FrameLayout
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.sellwild.sdk.AdSize
import com.sellwild.sdk.SellwildAPIClient
import com.sellwild.sdk.SellwildAdView
import com.sellwild.sdk.SellwildConfig
import com.sellwild.sdk.SellwildFeed
import com.sellwild.sdk.SellwildFeedView
import com.sellwild.sdk.SellwildListing
import com.sellwild.sdk.SellwildPhoto
import com.sellwild.sdk.SellwildSDK
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.junit.Test

/**
 * Compiles every Kotlin source block from docs-site/guide/android.md and
 * quick-start.md against the real Sellwild Android SDK. Gradle script blocks
 * (settings/build files) and XML/Groovy blocks are not compiled here.
 *
 * The unit-test classpath has no appcompat, lifecycle-runtime-ktx or material3,
 * so the shims below stand in for `AppCompatActivity`, `lifecycleScope` and
 * `BuildConfig`. Everything else is the doc
 * block as written. Doc classes and functions that share a name across pages
 * get a page prefix here.
 *
 * Most blocks need an Android runtime or the network (configure() fetches
 * remote config), so the tests only make sure they compile; the pure ones run.
 * A failure here means a doc references an API that doesn't exist or has the
 * wrong signature: fix the doc and this file together.
 */

// ── Shims for libraries not on the unit-test classpath ──────────────────────

private typealias AppCompatActivity = ComponentActivity

private val ComponentActivity.lifecycleScope: CoroutineScope
    get() = CoroutineScope(Dispatchers.Main)

private object BuildConfig {
    const val DEBUG = true
}

// ── android.md ──────────────────────────────────────────────────────────────

// android.md "Configure" (statement block, wrapped in a suspend function)
private suspend fun androidMdConfigure(): SellwildConfig {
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
    return config
}

// android.md "Marketplace feed > Views"
private class AndroidMdFeedActivity : AppCompatActivity() {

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

// android.md "Marketplace feed > Jetpack Compose"
@Composable
private fun AndroidMdMarketplaceScreen(config: SellwildConfig) {
    SellwildFeed(
        config = config,
        onListingTap = { listing ->
            false // false = the SDK opens the listing in Custom Tabs
        },
        onError = { message -> Log.e("Sellwild", "Feed error: $message") },
    )
}

// android.md "Banners"
private class AndroidMdArticleActivity : AppCompatActivity() {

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
            val banner = SellwildAdView(this@AndroidMdArticleActivity)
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

// android.md "Banners in Compose"
@Composable
private fun SellwildBannerSlot(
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

// android.md "Your own listing UI"
private suspend fun loadListings(context: Context, config: SellwildConfig): List<SellwildListing> {
    val client = SellwildAPIClient(context)
    return client.fetchListings(config)
        .onFailure { Log.e("Sellwild", "Listings failed", it) }
        .map { response -> response.listings }
        .getOrDefault(emptyList())
}

private fun describe(listing: SellwildListing, config: SellwildConfig): String {
    val price = listing.displayPrice?.let { "${listing.currency.orEmpty()} $it" }.orEmpty()
    val photo = listing.primaryPhotoUrl
    val link = listing.tapUrl(config.partnerCode, config.bhTag)
    return "${listing.title} $price $photo $link"
}

// ── quick-start.md ──────────────────────────────────────────────────────────
// Every Kotlin source block in quick-start.md (Compose feed, Compose banner).
// Its two Gradle blocks are not compiled here.

// quick-start.md Android "Configure and add a feed"
@Composable
private fun QuickStartMarketplaceScreen() {
    var config by remember { mutableStateOf<SellwildConfig?>(null) }
    LaunchedEffect(Unit) {
        config = SellwildSDK.configure(
            partnerCode = "YOUR_PARTNER_CODE",
            slug = "YOUR_APP_SLUG",
        )
    }
    config?.let { current ->
        SellwildFeed(
            config = current,
            onError = { message -> Log.e("Sellwild", "Feed error: $message") },
        )
    }
}

// quick-start.md Android "Add a banner"
@Composable
private fun BannerSlot(config: SellwildConfig) {
    AndroidView(
        modifier = Modifier.size(300.dp, 250.dp),
        factory = { context ->
            SellwildAdView(context).apply {
                setup(config, AdSize.MREC_300x250, zoneId = "YOUR_ZONE_ID")
                load()
            }
        },
        onRelease = { adView -> adView.destroy() },
    )
}

class DocsVerifyKotlinTest {

    @Test
    fun `android_md blocks compile`() {
        // Referencing each block keeps it in the compilation unit; running them
        // needs a device and the network.
        val blocks: List<Any> = listOf(
            ::androidMdConfigure,
            AndroidMdFeedActivity::class,
            AndroidMdArticleActivity::class,
            ::loadListings,
        )
        require(blocks.size == 4)
    }

    @Test
    fun `android_md describe builds a listing line`() {
        val listing = SellwildListing(
            id = "1",
            status = "active",
            title = "Bike",
            price = "120",
            currency = "USD",
            photos = listOf(SellwildPhoto(url = "https://example.com/p.jpg", thumbUrl = "https://example.com/t.jpg")),
            url = "https://example.com/l/1",
        )
        val config = SellwildConfig(partnerCode = "YOUR_PARTNER_CODE")
        val line = describe(listing, config)
        require(line == "Bike USD 120 https://example.com/p.jpg https://example.com/l/1") { line }
    }

    @Test
    fun `android_md overrides fields exist on SellwildConfig`() {
        val remote = SellwildConfig(partnerCode = "YOUR_PARTNER_CODE")
        val config = remote.copy(
            appBundleId = "com.example.myapp",
            appStoreUrl = "https://play.google.com/store/apps/details?id=com.example.myapp",
            debug = BuildConfig.DEBUG,
        )
        require(config.appBundleId == "com.example.myapp" && config.debug)
    }
}
