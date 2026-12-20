# JavaScript reference

Everything your page's scripts can do with the Sellwild web widget. For first-time setup, start with [Add the web widget](/web/).

## The script

```html
<script async fetchpriority="high" src="https://widget.sellwild.com/{CODE}/{SLUG}.js"></script>
```

| Rule | Why |
|---|---|
| Load it once per page, not once per tag or per route. | The first copy registers the tags and serves every tag on the page. A second copy, or a second widget script with another code, adds nothing. |
| Keep `async` and `fetchpriority="high"`. | The page keeps rendering, and the browser still downloads the script early. |
| Load it before or after your tags, as you like. | Tags already on the page mount when the script arrives; later ones mount when they're added. |

There's no init call and no configuration object: your settings load from Sellwild with the script.

## Tags

| Tag | Attribute | Values | What it does |
|---|---|---|---|
| `<sellwild-widget>` | none | | Marketplace grid with ads. Fills its container's width. |
| `<sellwild-ad>` | `width`, `height` | pixels, e.g. `300` and `250` | Ad size. A 728x90 in a container narrower than 728 px shows a 320x50. Leave both out to size from the container (728x90 from 728 px wide, otherwise 300x250). |
| `<sellwild-ad>` | `type` | `flip` | Flip card: an ad on one face, a marketplace card on the other. Shows as a plain ad if it doesn't fit at the requested size. |
| `<sellwild-ad>` | `sticky` | `bottom` | Banner fixed to the bottom of the window. One per page; a second one is removed. |

The look of the widget is set by Sellwild for your site; ask your Sellwild contact to change it.

## Add and remove tags

A tag mounts when it's added to the page and cleans up its ads when it's removed. This works the same in single-page apps, infinite scroll and content loaded later.

```js
// Add an ad after each new block of content
function addSellwildAd(container) {
  const ad = document.createElement('sellwild-ad')
  ad.setAttribute('width', '300')
  ad.setAttribute('height', '250')
  container.appendChild(ad)
}

// Remove it when the content goes away; its ad slot goes with it
function removeSellwildAd(ad) {
  ad.remove()
}
```

- Set `width`, `height` and `type` before you add the tag to the page. They're read when it mounts.
- In a single-page app, render the tags inside your components. When a route change removes them, their ads go too; the new route's tags mount on their own.
- Moving a tag (removing it and adding it back) mounts it again, with new ads.
- A tag removed before its settings finish loading doesn't mount.
- A widget re-lays out when its own box changes size, for example when a column narrows. Window resizes that don't change the box are ignored.

In a framework such as React, render the tag like any other element, for example `<sellwild-ad width="300" height="250"></sellwild-ad>`. Keep it stable between renders: a framework that removes and re-adds it mounts new ads each time.

## Listen for events

The widget can give your page a copy of each batch of events it sends to Sellwild, as a `sellwild:events` event on `window`. It's off until Sellwild turns it on for your widget.

```js
window.addEventListener('sellwild:events', function (e) {
  e.detail.events.forEach(function (ev) { /* ev.event, ev.action, ev.label, ev.attributes */ })
})
```

Add the listener before the script tag. The event list, timing and counting rules are in [Web ad events](/web/events).

## Privacy signals

The widget runs in **privacy mode** when either of these is true:

| Signal | Set by |
|---|---|
| Global Privacy Control (`navigator.globalPrivacyControl`) | The reader's browser or extension. Nothing for you to do. |
| `window.sellwildPrivacyMode = true` | Your page, for a reader who opted out of sale or sharing in your own privacy choices. |

In privacy mode the widget:

- tells demand partners in every bid request that the reader opted out of sale and sharing,
- doesn't send user IDs or other user data to them, and doesn't sync IDs with them,
- doesn't send the reader's city.

Ads still show. Set the flag before the Sellwild script tag, so the first ads use it. Only the boolean `true` counts.

```html
<script>
  // Your consent code decides this for the current reader
  if (readerOptedOutOfSale) window.sellwildPrivacyMode = true
</script>
<script async fetchpriority="high" src="https://widget.sellwild.com/{CODE}/{SLUG}.js"></script>
```

If your site runs a TCF or GPP consent tool, tell your Sellwild contact: the widget reads it only once Sellwild sets that up. When the tool says the reader refused, no ad scripts load.

## Debugging

To look into a problem on your page, Sellwild support may ask you to load it with a debug parameter, which prints a trace in the browser console. Send problems to [sdk@sellwild.com](mailto:sdk@sellwild.com) with the page URL, the browser, and the time you saw them.

## Don't use the widget's globals

The script puts some variables and functions on `window` for its own use. They aren't an API: they can change or go away in any release, and calling them can break ads on your page. Use only what this page lists: the tags and their attributes, the `sellwild:events` event and `window.sellwildPrivacyMode`.
