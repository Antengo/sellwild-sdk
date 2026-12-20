# Ad sizes and layout

How big each ad slot is, when a slot shows a different size, and how to lay out banners and the feed.

## The five sizes

| Size | Common name | iOS | Android | React Native |
|---|---|---|---|---|
| 320x50 | Mobile banner | `.banner320x50` | `AdSize.BANNER_320x50` | `'320x50'` |
| 300x250 | Medium rectangle | `.mrec300x250` | `AdSize.MREC_300x250` | `'300x250'` |
| 728x90 | Leaderboard | `.leaderboard728x90` | `AdSize.LEADERBOARD_728x90` | `'728x90'` |
| 300x600 | Half page | `.halfPage300x600` | `AdSize.HALF_PAGE_300x600` | `'300x600'` |
| 160x600 | Wide skyscraper | `.wideSkyscraper160x600` | `AdSize.WIDE_SKYSCRAPER_160x600` | `'160x600'` |

Sizes are in points on iOS and dp on Android and React Native. 728x90 is wider than a phone screen; use it on tablets. The size you pass is the slot's main size. Which zone and size to use for each slot is agreed with Sellwild.

## When a slot shows another size

Sellwild can let a slot accept more sizes than the one you ask for, so the slot still fills when the main size doesn't. For example, a 300x250 slot may show a 320x50 ad. A slot can also show an in-banner video or a native ad layout whose height differs from the main size, if Sellwild has turned those on for your app.

The SDK reports the size that actually rendered, on every render:

| Platform | Callback | Units |
|---|---|---|
| iOS | `sellwildAdView(_:didRenderWithSize:)` | points |
| Android | `onAdResize(adView, width, height)` | dp |
| React Native | none needed: `<SellwildBanner>` resizes itself | dp |

Before the first ad renders, each banner reserves the largest width and the largest height of all the sizes its slot may show, so a wider ad isn't cut off. When an ad renders, the SDK fits the ad view to it.

## Sizing a banner container

### iOS

`SellwildAdView` starts with a frame big enough for every size its slot may show. With Auto Layout, give it width and height constraints at the main size, and update them from the render callback:

```swift
let banner = SellwildAdView(config: config, adSize: .mrec300x250, zoneId: "YOUR_ZONE_ID")
banner.translatesAutoresizingMaskIntoConstraints = false
container.addSubview(banner)
widthConstraint = banner.widthAnchor.constraint(equalToConstant: 300)
heightConstraint = banner.heightAnchor.constraint(equalToConstant: 250)
NSLayoutConstraint.activate([
    widthConstraint, heightConstraint,
    banner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
    banner.topAnchor.constraint(equalTo: container.topAnchor),
])
banner.delegate = self
banner.load()

func sellwildAdView(_ adView: SellwildAdView, didRenderWithSize size: CGSize) {
    widthConstraint.constant = size.width
    heightConstraint.constant = size.height
}
```

With SwiftUI `SellwildAdBanner`, set a `.frame` at the main size. It has no render-size callback; if your slot may show other sizes, wrap `SellwildAdView` yourself.

### Android

Add `SellwildAdView` with `WRAP_CONTENT` for width and height. The view sizes itself to the ad that renders. If you use a fixed-size container instead, resize it in `onAdResize`:

```kotlin
override fun onAdResize(adView: SellwildAdView, width: Int, height: Int) {
    val density = resources.displayMetrics.density
    container.layoutParams = container.layoutParams.apply {
        this.width = (width * density).toInt()
        this.height = (height * density).toInt()
    }
}
```

### React Native

`<SellwildBanner>` sets its own width and height from `size` and the ads that render. Don't give it a fixed `width` or `height` in `style`; leave room for it in your layout.

## The feed

The feed's ad rows are 300x250 or 320x50, as set by Sellwild. Each row resizes to the ad that renders; you don't need to do anything.

By default the feed scrolls by itself, so give it the full screen or a fixed-height container.

### Feed inside a scroll view

To put the feed inside your own scroll view, for example below an article, turn off the feed's own scrolling. The feed then renders every row at full height, and pull-to-refresh is off, so call `refresh()` (or `load()`) yourself when you want new listings.

::: code-group

```swift [iOS]
let feed = SellwildFeedView(config: config)
feed.scrollEnabled = false
feed.delegate = self
stackView.addArrangedSubview(feed)   // inside your UIScrollView
feed.load()

// With Auto Layout the feed sizes itself (intrinsic content size).
// If you size it by hand, use the callback:
func sellwildFeed(_ feed: SellwildFeedView, didChangeContentHeight height: CGFloat) {
    feedHeightConstraint.constant = height
}
```

```kotlin [Android]
val feed = SellwildFeedView(context).apply {
    scrollEnabled = false
    listener = object : SellwildFeedView.Listener {
        override fun onContentHeightChanged(feedView: SellwildFeedView, heightDp: Int) {
            // Only needed if the feed's parent doesn't wrap its content.
        }
    }
    setup(config)
}
linearLayoutInsideScrollView.addView(feed)   // height WRAP_CONTENT
feed.load()
```

```tsx [React Native]
<ScrollView>
  <Article />
  <SellwildFeed
    config={config}
    scrollEnabled={false}
    onContentSizeChange={({ height }) => {
      // Optional: the feed already sets its own height when scrollEnabled is false.
    }}
  />
</ScrollView>
```

:::

The SwiftUI `SellwildFeed` and Compose `SellwildFeed` have no scroll option. To embed the feed in a SwiftUI or Compose scroll view, host `SellwildFeedView` yourself (`UIViewRepresentable` or `AndroidView`) and set `scrollEnabled` to false.

With scrolling off, the feed builds every row at once rather than recycling rows. Use it for feeds of normal length, not as an endless list.

## Tablets

On tablets (iPad, and Android devices whose shorter screen side is at least 600 dp), Sellwild can give a slot a different list of sizes than on phones, for example to allow 300x600 on tablets only. There is nothing to set in your app; the SDK picks the list for the device, and the render callbacks report the size that showed.
