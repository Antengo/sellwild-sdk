# Web ad events

The web widget can give your page a copy of every event it sends to Sellwild: views, auctions, ad renders, house ads, listing clicks and more. Use it to count what Sellwild counts in your own analytics.

## The `sellwild:events` hook

The hook is off by default. Ask your Sellwild contact to turn on publisher events for your widget. It's set per widget script (code and slug), so if your site uses more than one, ask for each.

Once it's on, the widget dispatches a `sellwild:events` event on `window` for each batch of events it sends. `event.detail.events` is an array of events.

```html
<script>
  window.addEventListener('sellwild:events', function (e) {
    e.detail.events.forEach(function (ev) { /* send ev to your analytics */ })
  })
</script>
```

It covers the tags from [Add the web widget](/web/): `<sellwild-widget>` and `<sellwild-ad>`. Sellwild's video players have their own scripts and don't use this hook.

### When batches arrive

A batch is dispatched when the widget first sends it to Sellwild:

- about 10 seconds after the first event in it was queued,
- at once when 100 events are waiting,
- soon after an event that goes out straight away, such as `view` and `pageView`,
- when the page is hidden (the reader switches tab or app) or left (`pagehide`).

Because `view` goes out straight away, the first batch usually arrives within about a second of the first tag mounting. Add your listener before the Sellwild script tag: a batch sent before your listener was added isn't repeated.

A batch sent as the reader leaves fires during `pagehide`. Send it on with `navigator.sendBeacon`, which still works while the page unloads:

```js
window.addEventListener('sellwild:events', function (e) {
  navigator.sendBeacon('https://analytics.example.com/collect', JSON.stringify(e.detail.events))
})
```

### What's guaranteed

- **Each event at most once.** If a send to Sellwild fails and is retried, you don't get the batch again.
- **Events from an earlier page aren't repeated.** If the reader closed the tab before a batch was sent, the widget sends it to Sellwild on their next page on your site. Your listener got those events on the page that raised them only if they reached a batch there.
- **Copies.** Changing an event in your handler doesn't change what Sellwild receives.
- **Your listener can't break ads.** If it throws, the widget carries on.

### Event fields

| Field | Type | Meaning |
|---|---|---|
| `event` | string | The event name. See [All events](#all-events). |
| `action` | string, optional | Depends on the event. |
| `label` | string, optional | Depends on the event. |
| `amount` | number, optional | On ad events, the bid CPM. Not a billed amount. |
| `attributes` | object, optional | Keys and values (string, number or boolean). Depends on the event. |
| `uid` | string | A random ID for this browser, kept in local storage. A new one each page view when the browser blocks storage. |
| `createdTime` | number | When the event was queued, in milliseconds since 1970 (`Date.now()`). |

Bid prices (`amount`, `bid_cpm_sum`, `bid_cpm_units`) are in your ad server's currency: US dollars unless you've agreed otherwise with Sellwild.

Events can carry attributes not listed on this page. They're for Sellwild's own use and can change or go away without notice, so don't build on them.

### Widget attributes

Most events carry the attributes of the widget that raised them:

| Attribute | Meaning |
|---|---|
| `code` | Your Sellwild code. |
| `widgetName` | The name of your widget's settings. |
| `widgetType` | `display` (a `<sellwild-widget>` grid or a plain `<sellwild-ad>`), `flip` or `sticky-bottom`. |
| `cols` | The grid's number of columns; `1` on a `<sellwild-ad>`. |
| `version` | The widget's layout version. |
| `release` | The widget build that sent the event. |

## All events

In the tables, "widget" means the [widget attributes](#widget-attributes). A dash means the field isn't set.

### Views and page views

| Event | Sent when | `action` / `label` | Attributes |
|---|---|---|---|
| `view` | A tag mounted. One per `<sellwild-widget>` and per `<sellwild-ad>`, at once. A tag that re-lays out because its container changed size sends another. A second sticky banner, which is removed, sends none. | — | widget, `surface` (`ad` on a `<sellwild-ad>`, absent on a `<sellwild-widget>`), `page_path` (path without query or hash), `automated` |
| `firstAdViewed` | Sellwild's auction ran on this page: once per page, when the first demand partner answers the first auction, bid or not. Despite the name, it doesn't mean an ad was seen or rendered. | — | the first widget's attributes, `automated` |
| `pageView` | A page view started. Only if Sellwild has turned on page view events for your widget. | — | see [`pageView`](#pageview-and-pageactivity) |
| `pageActivity` | What happened during a page view since the last one. Only with `pageView`. | — | see [`pageActivity`](#pageview-and-pageactivity) |

`automated` is `1` when the visitor is a bot, crawler or headless browser (by its user agent) or `navigator.webdriver` is true, else `0`.

A page with three tags sends three `view` events and one `firstAdViewed`. A page where no auction ran (for example, ads are off for the reader's location) sends `view` and no `firstAdViewed`.

#### `pageView` and `pageActivity`

A page view starts when the first widget mounts on a page, one per page however many tags it has. In a single-page app, a route change to a new path with a widget on it starts a new one.

`pageView` carries the first widget's attributes, `page_path`, `automated` and:

| Attribute | Meaning |
|---|---|
| `pv` | The page view ID. Every `pageActivity` of this page view carries it. |
| `start` | `load` for the first page view in the document, `nav` for one after a route change. |
| `page_n` | The page view's number in this document, from `1`. |
| `seq` | `0`. |
| `mobile` | `1` when the widget laid out for a phone or a narrow tablet, else `0`. |
| `uid_day` | The UTC day (`YYYY-MM-DD`) this browser's `uid` was made, to tell new readers from returning ones. `old` for an older ID; empty when the ID isn't stored. |

`pageActivity` is sent when something new happened (a listing click goes at once) and once more when the page view ends. It carries the `pageView` attributes except `start`, `page_n` and `uid_day`, with `seq` counting up from `1`, plus counts of what's new. A count of 0 is left out.

| Attribute | Meaning |
|---|---|
| `fill_prebid` | Slots first filled by a paid auction ad. Each slot counts once per page view; a refresh isn't a new fill. |
| `fill_direct` | Slots first filled by a paid ad from another source. |
| `fill_house` | Slots filled by a Sellwild listing instead of a paid ad, including a flip card showing its marketplace face. |
| `viewable_paid`, `viewable_house` | Filled slots that became viewable (at least 50% on screen for 1 second with the page visible), by paid or house fill. |
| `widget_seen` | `1` the first time a widget was half on screen for a second (or covered half the screen, for a widget taller than the screen). |
| `listing_clicks` | Clicks on listing cards. |
| `bid_wins` | Paid auction ads rendered, refreshes included. |
| `bid_cpm_units` | Their bid CPMs added up, in 1/10,000 of a currency unit. |
| `widgets_added` | Widget tags added to the page after the first. |
| `visible_ms` | Milliseconds the page was visible since the last send. |
| `slots_empty` | On the last event only: slots whose auction ended with nothing shown. |
| `end` | `1` on the last event of the page view. |
| `end_reason` | On the last event: `leave` (the reader left), `nav` (a route change to a new path) or `removed` (every widget was taken off the page and none came back within 2 seconds). |

### Auctions and ads

For these events, `label` is the slot ID: the ID the widget gives the ad's slot element on the page.

| Event | Sent when | `action` | `amount` | Attributes |
|---|---|---|---|---|
| `adWinningBid` | An auction ended with a bid for a slot: the highest bid, for each slot, on every auction, refreshes included. It may still lose in the ad server, so it doesn't mean the ad rendered. | bidding demand partner's code | bid CPM | widget |
| `adRenderSucceeded` | An auction ad rendered in a slot. Each render, refreshes included. | winning demand partner's code | bid CPM | widget |
| `directAdRenderSucceeded` | An ad from a source outside the auction rendered in a slot. | the source's code | the source's bid, or the price Sellwild set for it. Not billed. | widget |
| `houseAdImpression` | A slot got no paid ad and Sellwild showed a marketplace listing. Once per slot and listing. | `listing` | — | widget, `size` (like `300x250`), `listingId` |
| `adsGeoBlocked` | Ads didn't load because Sellwild turned them off for the reader's location. `<sellwild-widget>` only. `label` is the matched country, state or city. | `country`, `state` or `city` | — | widget |

A small share of `adRenderSucceeded` renders are Sellwild listings that came through the auction, not paid ads. The event doesn't mark them; `pageActivity` and `blockerCheck` count those slots as house.

### Listings and marketplace

`label` is the listing ID, except where noted.

| Event | Sent when | Attributes |
|---|---|---|
| `click` | A reader clicked a listing card in a `<sellwild-widget>` grid. | widget |
| `flipCardListingClick` | A reader clicked a listing on a flip card's marketplace face. | widget |
| `flipCardMarketplaceClick` | A reader clicked a flip card's marketplace face or its button, not a listing. No `label`. | widget |
| `embedCheckout` | A step of the checkout that opens in a panel on your page when a reader presses a listing's buy button. Only if Sellwild has turned on the embedded checkout for your widget. `action`: `opened`, `ready`, `started`, `paid`, `failed`, `closed` or `timeout` (it didn't load in time, and the reader was offered a link instead). | only `reason`, when the checkout gave one |

Clicks on listings from one sponsored source arrive under a different event name with the same fields. To count every listing click, use `listing_clicks` on `pageActivity` or `clicks` on `blockerCheck`.

### Ad blocker check

`blockerCheck` says what happened to the widget and its ads on this page, once per page. It's sent at the first of: the page is hidden, the page is left, or 15 seconds after the first widget mounted. Each later hide or leave sends an update with only what's new.

- `action`: the outcome (below), or `update` on an update.
- `label`: what the ad scripts did: `ok`, `failed`, `partial` or `not_used`.
- Attributes: the first widget's attributes, `page_path`, `automated`, `mobile`, and:

| Attribute | Meaning |
|---|---|
| `check_part` | `first` or `update`. |
| `outcome` | First match wins: `widget_hidden` (the widget has no size), `widget_missing` (nothing of the widget painted), `ads_hidden` (an ad slot has no size), `ads_blocked` (an ad script failed almost at once and nothing filled: the mark of an ad blocker), `ads_shown` (a paid ad showed), `no_fill` (no paid ad, or a house ad showed), `ads_pending` (still loading), `no_ads`. `update` on an update. |
| `blocked` | `yes` for `widget_hidden`, `ads_hidden` and `ads_blocked`; `no` for `ads_shown`, `no_fill` and `no_ads`; otherwise `unknown`. |
| `adScripts` | Same as `label`. |
| `consent` | `granted`, `denied`, `none` (no consent tool, or none needed) or `unknown`. With consent denied no ad scripts load, and that isn't counted as blocked. |
| `gpc` | `1` when the browser sends Global Privacy Control, `0` when it says it doesn't, empty when the browser doesn't expose it. |
| `fill_prebid`, `fill_direct`, `fill_house`, `fill_empty`, `fill_pending` | What filled each slot at send time: a paid auction ad, a paid ad from another source, a Sellwild listing, nothing, or still loading. |
| `top_bidder` | Code of the demand partner that filled the most slots, or empty. |
| `bid_wins`, `bid_cpm_sum` | Paid auction ads rendered, and their bid CPMs added up. |
| `clicks` | Listing clicks on any card the widget drew. |
| `slots_viewed`, `slots_viewed_paid`, `slots_viewed_house` | Filled slots at least 50% on screen for 1 second with the page visible. |
| `checkMs` | Milliseconds from the start of the check to this send. |
| `check_v` | The version of what the check measures. Don't add up counts across versions. |

On an update, the fill, bid, click and viewed counts cover only what happened since the last send.

### Browser support and failures

| Event | Sent when | `action` / `label` | Attributes |
|---|---|---|---|
| `customElementsNotSupported` | The browser has no custom elements, so the widget mounts its tags another way. Once. | — | `code` |
| `errorAddingElement` | A tag failed to mount. At once. | `label`: the error message | `code` |
| `clientFailure` | Something in the widget failed: a request, a script, a mount step. | `action`: a failure code, like `widget.element.exception`; `label`: the part that failed | see below |

`clientFailure` codes are diagnostic and can change. Its attributes (all strings): `code`, `client` (`widget`), `clientVersion`, `release`, `severity` (`fatal`, `error` or `warn`), `msg` (the message, with URLs cut to their host and IDs masked), and when known `errName`, `stack`, `httpStatus` and `host`. `seq`, `repeat` and `capped` place it among the page view's failures: at most 20 are sent per page view, with repeats folded together. Extra detail comes in keys starting `ctx.`. Sellwild may collect failures from only a share of browsers, so don't use them to count readers.

## Counting

Leave out events with `automated` = `1` when you count readers.

- **Page views.** With page view events on, count `pageView`. Otherwise count `firstAdViewed` for pages where ads were requested. Don't count `view`: it counts tags, and a tag can send it again when it re-lays out.
- **Ad renders.** Count `adRenderSucceeded` and `directAdRenderSucceeded`. Each refresh is a new render. A render isn't a viewable impression: for that, use `viewable_paid` on `pageActivity` or `slots_viewed_paid` on `blockerCheck`.
- **House ads.** Count `houseAdImpression`, or `fill_house` on `pageActivity` or `blockerCheck`. The `fill_house` counts also include listings that came through the auction and flip cards showing their marketplace face, so they run higher.
- **Revenue.** `amount`, `bid_cpm_sum` and `bid_cpm_units` are bid prices, not what demand partners pay. Your earnings come from Sellwild's reports.

Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
