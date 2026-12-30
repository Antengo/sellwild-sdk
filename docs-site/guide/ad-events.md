# Ad events

Every callback banners and the feed send, on every platform, and what each one means.

::: warning Impression callbacks are not billing counts
The "impression" callbacks fire when an ad creative **renders** in the slot. They are not viewable or billable impressions, so their count won't match your revenue, which Sellwild reports. Use them for your own analytics, debugging and layout.
:::

## Banner callbacks

| Event | iOS UIKit (`SellwildAdViewDelegate`) | iOS SwiftUI (`SellwildAdBanner`) | Android (`SellwildAdView.Listener`) | React Native (`<SellwildBanner>`) |
|---|---|---|---|---|
| Loaded | `sellwildAdViewDidLoad(_:)` | none | `onAdLoaded(adView)` | none |
| Rendered ("impression") | `sellwildAdView(_:didReceiveImpressionForZoneId:)` | `onImpression` | `onAdImpression(adView, zoneId)` | `onImpression()` |
| Rendered size | `sellwildAdView(_:didRenderWithSize:)` (points) | none | `onAdResize(adView, width, height)` (dp) | none, the slot resizes itself |
| Clicked | `sellwildAdViewDidRecordClick(_:)` | none | `onAdClicked(adView)` | `onClick()` |
| Failed | `sellwildAdView(_:didFailWithError:)` | `onError` | `onAdFailed(adView, message)` | `onError(error)` |
| House ad shown | `sellwildAdView(_:didRecordHouseImpressionForZoneId:)` | none | `onHouseAdImpression(adView, zoneId)` | `onHouseImpression(zoneId)` |
| Blocked | `sellwildAdView(_:didBlockAdForZoneId:)` | none | `onAdBlocked(adView, zoneId)` | `onBlocked(zoneId)` |

Callbacks arrive on the main thread. On iOS and Android every method is optional. Signatures are in the [API reference](/guide/api-reference#banner).

## Feed callbacks

| Event | iOS UIKit (`SellwildFeedViewDelegate`) | iOS SwiftUI (`SellwildFeed`) | Android (`SellwildFeedView.Listener`) | Android Compose (`SellwildFeed`) | React Native (`<SellwildFeed>`) |
|---|---|---|---|---|---|
| Ad row rendered ("impression") | `sellwildFeed(_:didRecordAdImpressionForZoneId:)` | `onAdImpression` | `onAdImpression(zoneId)` | `onAdImpression` | `onAdImpression(zoneId)` |
| Ad row clicked | `sellwildFeed(_:didRecordAdClickForZoneId:)` | `onAdClicked` | `onAdClicked(zoneId)` | `onAdClicked` | `onAdClicked(zoneId)` |
| House ad shown in an ad row | `sellwildFeed(_:didRecordHouseAdImpressionForZoneId:)` | none | `onHouseAdImpression(zoneId)` | none | `onHouseAdImpression(zoneId)` |
| Listing tapped | `sellwildFeed(_:didTapListing:) -> Bool` | `onListingTap` (returns Bool) | `onListingTap(listing): Boolean` | `onListingTap` (returns Boolean) | `onListingTap(listing)` with `consumeListingTaps` |
| Listings fetched | `sellwildFeedDidLoad(_:)` | `onLoad` | `onLoad()` | `onLoad` | `onLoad()` |
| Listings bound, with count | `sellwildFeed(_:didBecomeReadyWithListingCount:)` | none | `onFeedReady(listingCount)` | none | `onFeedReady(listingCount)` |
| Error | `sellwildFeed(_:didFailWithError:)` (String) | `onError` (String) | `onError(message)` | `onError` (String) | `onError(error)` |
| Content height changed | `sellwildFeed(_:didChangeContentHeight:)` (points) | none | `onContentHeightChanged(feedView, heightDp)` | none | `onContentSizeChange({ height })` |

After 1.15.0, `onLoad` and the listings count come once per load, when the main listings are drawn. Local car and sports listings can join the feed a moment later and aren't in the count.

The feed's error callback reports a failed listings fetch (on Android, also a listing link that couldn't open). The feed still shows its ad rows. Ad rows that get no ad don't report an error; the feed fills or hides them itself.

## What each event means

| Event | When it fires | Paid? |
|---|---|---|
| **Loaded** | A creative was received and placed in the slot. Fires together with the rendered event. | Same as rendered. |
| **Rendered ("impression")** | A creative rendered in the slot, after each successful load or refresh. Not a viewability or billing event. | Not a billing signal. |
| **Rendered size** | Every render, with the size of the creative that actually showed. It can differ from the size you asked for. See [Ad sizes and layout](/guide/ad-sizes). | n/a |
| **Clicked** | The user tapped the ad. | n/a |
| **Failed** | No ad came back, or an error stopped the request. Also fires at once when a banner has no zone ID. | No. |
| **House ad shown** | No paid ad won, and a Sellwild house ad (for example a marketplace listing) is visible in the slot. | No. Unpaid Sellwild fill; count it separately. |
| **Blocked** | Ad-quality scanning blocked the creative after it rendered. The SDK shows a house ad and may request a new ad; you don't need to act. Only when Sellwild has turned scanning on for your app. | No. |
| **Content height** | The feed's total height changed, for example after listings or an ad loaded. Use it to size the feed inside your own scroll view. | n/a |

Callbacks that pass a zone ID tell you which slot the event belongs to.

## Wiring analytics

Keep rendered ads and house ads as separate events.

### iOS (UIKit)

```swift
extension ArticleViewController: SellwildAdViewDelegate {
    func sellwildAdView(_ adView: SellwildAdView, didReceiveImpressionForZoneId zoneId: String) {
        Analytics.log("ad_rendered", ["zone": zoneId])
    }
    func sellwildAdView(_ adView: SellwildAdView, didRecordHouseImpressionForZoneId zoneId: String) {
        Analytics.log("house_ad_shown", ["zone": zoneId])
    }
    func sellwildAdViewDidRecordClick(_ adView: SellwildAdView) {
        Analytics.log("ad_clicked", ["zone": adView.zoneId ?? ""])
    }
    func sellwildAdView(_ adView: SellwildAdView, didFailWithError error: Error) {
        Analytics.log("ad_failed", ["reason": error.localizedDescription])
    }
}
```

### iOS (SwiftUI)

```swift
SellwildFeed(
    config: config,
    onAdImpression: { zoneId in Analytics.log("ad_rendered", ["zone": zoneId]) },
    onAdClicked: { zoneId in Analytics.log("ad_clicked", ["zone": zoneId]) }
)
```

### Android

```kotlin
banner.listener = object : SellwildAdView.Listener {
    override fun onAdImpression(adView: SellwildAdView, zoneId: String) {
        analytics.log("ad_rendered", mapOf("zone" to zoneId))
    }
    override fun onHouseAdImpression(adView: SellwildAdView, zoneId: String) {
        analytics.log("house_ad_shown", mapOf("zone" to zoneId))
    }
    override fun onAdClicked(adView: SellwildAdView) {
        analytics.log("ad_clicked")
    }
    override fun onAdFailed(adView: SellwildAdView, message: String) {
        analytics.log("ad_failed", mapOf("reason" to message))
    }
}
```

### Android (Compose)

```kotlin
SellwildFeed(
    config = config,
    onAdImpression = { zoneId -> analytics.log("ad_rendered", mapOf("zone" to zoneId)) },
    onAdClicked = { zoneId -> analytics.log("ad_clicked", mapOf("zone" to zoneId)) },
)
```

### React Native

```tsx
<SellwildBanner
  config={config}
  size="300x250"
  zoneId="YOUR_ZONE_ID"
  onImpression={() => analytics.log('ad_rendered')}
  onHouseImpression={(zoneId) => analytics.log('house_ad_shown', { zone: zoneId })}
  onClick={() => analytics.log('ad_clicked')}
  onError={(error) => analytics.log('ad_failed', { reason: error.message })}
/>
```
