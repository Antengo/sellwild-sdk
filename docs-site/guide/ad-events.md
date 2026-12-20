# Ad events

Banners and the feed tell your app what happened to each ad: a creative rendered, the user tapped it, no ad came back, a house ad filled the slot, or a creative was blocked. This page lists every callback on every platform and what it means.

::: warning Impression callbacks are not billing counts
The "impression" callbacks fire when an ad creative **renders** in the slot. They are not viewable impressions and not billable impressions, and their count will not match your revenue. Your revenue reporting comes from Sellwild. Use these callbacks for your own analytics, debugging and layout.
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

All callbacks arrive on the main thread. On iOS and Android every method is optional; implement only what you need. Signatures are in the [API reference](/guide/api-reference#banner).

## Feed callbacks

| Event | iOS UIKit (`SellwildFeedViewDelegate`) | iOS SwiftUI (`SellwildFeed`) | Android (`SellwildFeedView.Listener`) | Android Compose (`SellwildFeed`) | React Native (`<SellwildFeed>`) |
|---|---|---|---|---|---|
| Ad row rendered ("impression") | `sellwildFeed(_:didRecordAdImpressionForZoneId:)` | `onAdImpression` | `onAdImpression(zoneId)` | `onAdImpression` | `onAdImpression(zoneId)` |
| Ad row clicked | `sellwildFeed(_:didRecordAdClickForZoneId:)` | `onAdClicked` | `onAdClicked(zoneId)` | `onAdClicked` | `onAdClicked(zoneId)` |
| House ad shown in an ad row | `sellwildFeed(_:didRecordHouseAdImpressionForZoneId:)` | none | `onHouseAdImpression(zoneId)` | none | `onHouseAdImpression(zoneId)` |
| Listing tapped | `sellwildFeed(_:didTapListing:) -> Bool` | `onListingTap` (returns Bool) | `onListingTap(listing): Boolean` | `onListingTap` (returns Boolean) | `onListingTap(listing)` with `consumeListingTaps` |
| Listings fetched | `sellwildFeedDidLoad(_:)` | `onLoad` | `onLoad()` | `onLoad` | `onLoad()` |
| Listings bound, with count | `sellwildFeed(_:didBecomeReadyWithListingCount:)` | none | `onFeedReady(listingCount)` | none | `onFeedReady(listingCount)` |
| Listings fetch failed | `sellwildFeed(_:didFailWithError:)` (String) | `onError` (String) | `onError(message)` | `onError` (String) | `onError(error)` |
| Content height changed | `sellwildFeed(_:didChangeContentHeight:)` (points) | none | `onContentHeightChanged(feedView, heightDp)` | none | `onContentSizeChange({ height })` |

Feed ad rows that get no ad don't report a failure to your app; the feed handles them itself. The feed's error callback is about the listings fetch. If that fetch fails, the feed still shows its ad rows.

## What each event means

| Event | When it fires | Paid? |
|---|---|---|
| **Loaded** | A creative was received and placed in the slot. Fires together with the rendered event. | See below. |
| **Rendered ("impression")** | A creative rendered in the slot, after each successful load or refresh. It does not mean the ad was viewable, and it is not counted the way buyers or Sellwild count billable impressions. | Not a billing signal. Paid revenue is reported by Sellwild. |
| **Rendered size** | Every render, with the size of the creative that actually showed. It can differ from the size you asked for. See [Ad sizes and layout](/guide/ad-sizes). | n/a |
| **Clicked** | The user tapped the ad. | n/a |
| **Failed** | No ad came back, or an error stopped the request. Also fires straight away when a banner has no zone ID, since it can't request an ad without one. | No. |
| **House ad shown** | No paid ad won, and a Sellwild house ad (for example a marketplace listing promotion) is now visible in the slot. | No. A house ad is unpaid Sellwild fill. Count it separately from rendered ads. |
| **Blocked** | Ad-quality scanning blocked the creative after it rendered. The SDK replaces it with a house ad and may request a new ad. You don't need to do anything. Only happens if Sellwild has turned scanning on for your app. | No. |
| **Content height** | The feed's total height changed, for example after listings or an ad loaded. Use it to size the feed when it sits inside your own scroll view. | n/a |

Every zone-ID callback passes the zone the ad belongs to, so you can tell slots apart.

## Wiring analytics

Send the events to your own analytics. Keep rendered ads and house ads as separate events.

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
