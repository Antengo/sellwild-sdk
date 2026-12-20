# Web ad events

The web widget can give your page a copy of every event it sends to Sellwild: views, auctions, ad renders, house ads, listing clicks and more. Use it to count what Sellwild counts in your own analytics.

## The `sellwild:events` hook

The hook is off by default. Ask your Sellwild contact to turn on publisher events for your widget. It works per widget script: if your pages load more than one Sellwild script, ask for each.

Once it's on, the widget dispatches a `sellwild:events` event on `window` for each batch of events it sends. `event.detail.events` is an array of events.

```html
<script>
  window.addEventListener('sellwild:events', function (e) {
    e.detail.events.forEach(function (ev) { /* send ev to your analytics */ })
  })
</script>
```

It covers the widget script you add with [Add the web widget](/web/): `<sellwild-widget>` and `<sellwild-ad>`. Sellwild's video players have their own scripts and don't use this hook.

### When batches arrive

A batch is dispatched at the moment the widget first sends it to Sellwild. That happens:

- about 10 seconds after the first event in it was queued,
- at once when 100 events are waiting,
- soon after an event that goes out straight away, such as `view` and `pageView`,
- when the page is hidden (the reader switches tab or app) or left (`pagehide`).

Because `view` goes out straight away, the first batch usually arrives within about a second of the first tag mounting. Add your listener before the Sellwild script tag. A batch sent before your listener was added isn't repeated.

A batch dispatched as the reader leaves fires during `pagehide`. Your handler should send it with `navigator.sendBeacon`, which still works while the page unloads:

```js
window.addEventListener('sellwild:events', function (e) {
  navigator.sendBeacon('https://analytics.example.com/collect', JSON.stringify(e.detail.events))
})
```

### What's guaranteed

- **Each event at most once.** If a send to Sellwild fails and the widget retries the batch, you don't get it again.
- **Events from an earlier page aren't repeated.** If the reader closed the tab before a batch was sent, the widget sends it to Sellwild on their next page on your site. Those events were given to your listener on the page that raised them, if they reached a batch there; otherwise you won't get them.
- **Copies.** Changing an event in your handler doesn't change what Sellwild receives.
- **Your listener can't break ads.** If it throws, the widget carries on.

### Event fields

| Field | Type | Meaning |
|---|---|---|
| `event` | string | The event name. See [All events](#all-events). |
| `action` | string, optional | Depends on the event. |
| `label` | string, optional | Depends on the event. |
| `amount` | number, optional | On ad events, the bid CPM. Not a billed amount. <!-- unverified: currency is the auction's ad server currency, normally USD --> |
| `attributes` | object, optional | Keys and values (string, number or boolean). Depends on the event. |
| `uid` | string | A random ID for this browser, kept in local storage. A new one each page view when the browser blocks storage. |
| `createdTime` | number | When the event was queued, in milliseconds since 1970 (`Date.now()`). |

Events can carry attributes that aren't listed on this page. They're for Sellwild's own use and can change or go away without notice, so don't build on them.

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

### Views and page views

#### `view`

A widget tag mounted. Sent at once.

- One per `<sellwild-widget>` and one per `<sellwild-ad>`. A tag that re-lays out because its container changed size sends another.
- A second sticky banner, which the widget removes, sends none.
- Attributes: the widget attributes, plus:
  - `surface`: `ad` on a `<sellwild-ad>`; absent on a `<sellwild-widget>`.
  - `page_path`: the page's path, without query or hash.
  - `automated`: `1` when the visitor is a bot, crawler or headless browser (by its user agent) or `navigator.webdriver` is true, else `0`.

#### `firstAdViewed`

Sellwild's auction ran on this page. Sent once per page, when the first demand partner answers the first auction, whether or not it bid. Despite its name, it doesn't mean an ad was seen or even rendered.

- Unlike `view`, which counts tags as they mount, `firstAdViewed` counts pages where ads were requested. A page with three tags sends three `view` events and one `firstAdViewed`. A page where no auction ran (for example, ads are off for the reader's location) sends `view` and no `firstAdViewed`.
- Attributes: the attributes of the first widget on the page that started ads, plus `automated` (as on `view`).

#### `pageView`

A page view started. Sent only if Sellwild has turned on page view events for your widget; ask your Sellwild contact.

A page view starts when the first widget mounts on a page and is one per page, however many tags it has. In a single-page app, a route change to a new path with a widget on it starts a new one.

- Attributes: the widget attributes of the first widget, `page_path`, `automated` and:
  - `pv`: the page view ID. Every `pageActivity` of this page view carries it.
  - `start`: `load` for the first page view in the document, `nav` for one after a route change.
  - `page_n`: the page view's number in this document, from `1`.
  - `seq`: `0`.
  - `mobile`: `1` when the widget laid out for a phone or a narrow tablet, else `0`.
  - `uid_day`: the UTC day (`YYYY-MM-DD`) this browser's `uid` was made, so you can tell new readers from returning ones. `old` for an ID made before Sellwild kept the day; empty when the ID isn't stored.

#### `pageActivity`

What happened during a page view since its last `pageActivity`. Sent only with `pageView`. It goes when something new happened (a listing click goes at once), and once more when the page view ends.

- Attributes: those of its `pageView` (without `start`, `page_n` and `uid_day`), with `seq` counting up from `1`, plus counts of what is new. A count that is 0 is left out.

| Attribute | Meaning |
|---|---|
| `fill_prebid` | Slots first filled by a paid auction ad. Each slot counts once per page view; a refresh isn't a new fill. |
| `fill_direct` | Slots first filled by a paid ad from another source. |
| `fill_house` | Slots filled by a Sellwild listing instead of a paid ad, including a flip card showing its marketplace face. |
| `viewable_paid`, `viewable_house` | Filled slots that became viewable (at least 50% on screen for 1 second with the page visible), by paid or house fill. |
| `widget_seen` | `1` the first time a widget was half on screen for a second (or covered half the screen, for a widget taller than the screen). |
| `listing_clicks` | Clicks on listing cards. |
| `bid_wins` | Paid auction ads rendered, refreshes included. |
| `bid_cpm_units` | Their bid CPMs added up, in 1/10,000 of a US dollar. |
| `widgets_added` | Widget tags added to the page after the first. |
| `visible_ms` | Milliseconds the page was visible since the last send. |
| `slots_empty` | On the last event only: slots whose auction ended with nothing shown. |
| `end` | `1` on the last event of the page view. |
| `end_reason` | On the last event: `leave` (the reader left the page), `nav` (a route change to a new path) or `removed` (every widget was taken off the page and none came back within 2 seconds). |

### Auctions and ads

The `label` of these events is the slot ID: the ID of the ad's container element on the page.

#### `adWinningBid`

The highest bid for a slot when an auction ended. Sent for each slot that got a bid, on every auction, refreshes included. The bid may still lose in the ad server, so it doesn't mean the ad rendered.

- `action`: the bidding demand partner's code.
- `amount`: the bid CPM.
- Attributes: the widget attributes.

#### `adRenderSucceeded`

An auction ad rendered in a slot. Sent for each render, refreshes included.

- `action`: the winning demand partner's code.
- `amount`: the bid CPM.
- Attributes: the widget attributes.

A small share of these renders are Sellwild listings that came through the auction, not paid ads. The event doesn't mark them; `pageActivity` and `blockerCheck` count those slots as house.

#### `directAdRenderSucceeded`

An ad from a source outside the auction rendered in a slot.

- `action`: the source's code.
- `amount`: the source's bid, or the price Sellwild set for that source. Not a billed amount.
- Attributes: the widget attributes.

#### `houseAdImpression`

A slot got no paid ad and Sellwild showed a marketplace listing in it. Sent once per slot and listing.

- `action`: `listing`.
- Attributes: the widget attributes, plus `size` (the slot size, like `300x250`) and `listingId`.

#### `adsGeoBlocked`

Ads didn't load for this reader because Sellwild turned ads off for their location. From a `<sellwild-widget>` only.

- `action`: `country`, `state` or `city`.
- `label`: the reader's country, state or city that matched.
- Attributes: the widget attributes.

### Listings and marketplace

#### `click`

A reader clicked a listing card in a `<sellwild-widget>` grid.

- `label`: the listing ID.
- Attributes: the widget attributes.

Clicks on listings from one sponsored source arrive under a different event name with the same fields. <!-- unverified for public naming: the event name contains a listing partner's name, so it is not listed here; ask Sellwild before counting it --> To count every listing click, use `listing_clicks` on `pageActivity` or `clicks` on `blockerCheck`.

#### `flipCardListingClick`

A reader clicked a listing on a flip card's marketplace face.

- `label`: the listing ID.
- Attributes: the widget attributes.

#### `flipCardMarketplaceClick`

A reader clicked a flip card's marketplace face or its button, not a listing.

- Attributes: the widget attributes.

#### `embedCheckout`

A step of the checkout that opens in a panel on your page when a reader presses a listing's buy button. Only if Sellwild has turned on the embedded checkout for your widget.

- `action`: `opened`, `ready` (the checkout loaded), `started`, `paid`, `failed`, `closed` or `timeout` (it didn't load in time, and the reader was offered a link instead).
- `label`: the listing ID.
- Attributes: only `reason`, when the checkout gave one. No widget attributes.

### Ad blocker check

#### `blockerCheck`

What happened to the widget and its ads on this page, once per page. Sent at the first of: the page is hidden, the page is left, or 15 seconds after the first widget mounted. Each later hide or leave sends an update with only what's new since.

- `action`: the outcome (see below); `update` on an update.
- `label`: what the ad scripts did: `ok`, `failed`, `partial` or `not_used`.
- Attributes: the widget attributes of the first widget on the page, `page_path`, `automated`, `mobile`, and:

| Attribute | Meaning |
|---|---|
| `check_part` | `first` or `update`. |
| `outcome` | First match wins: `widget_hidden` (the widget has no size on the page), `widget_missing` (nothing of the widget painted), `ads_hidden` (an ad slot has no size), `ads_blocked` (an ad script failed almost at once and nothing filled, the mark of an ad blocker), `ads_shown` (a paid ad showed), `no_fill` (the auction ended with no paid ad, or a house ad showed), `ads_pending` (ads still loading), `no_ads`. `update` on an update. |
| `blocked` | `yes` for `widget_hidden`, `ads_hidden` and `ads_blocked`; `no` for `ads_shown`, `no_fill` and `no_ads`; otherwise `unknown`. |
| `adScripts` | As `label`. |
| `consent` | `granted`, `denied`, `none` (no consent tool, or none needed) or `unknown`. With consent denied, no ad scripts load, and that isn't counted as blocked. |
| `gpc` | `1` when the browser sends Global Privacy Control, `0` when it says it doesn't, empty when the browser doesn't expose it. |
| `fill_prebid`, `fill_direct`, `fill_house`, `fill_empty`, `fill_pending` | What filled each slot at send time: a paid auction ad, a paid ad from another source, a Sellwild listing, nothing, or still loading. On an update, only slots filled since the last send. |
| `top_bidder` | The demand partner's code that filled the most slots, or empty. |
| `bid_wins`, `bid_cpm_sum` | Paid auction ads rendered, and their bid CPMs added up (US dollars). On an update, only those since the last send. |
| `clicks` | Listing clicks on any card the widget drew. On an update, only those since the last send. |
| `slots_viewed`, `slots_viewed_paid`, `slots_viewed_house` | Filled slots that were at least 50% on screen for 1 second with the page visible. On an update, only those since the last send. |
| `checkMs` | Milliseconds from the start of the check to this send. |
| `check_v` | The version of what the check measures. Don't add up counts across versions. |

### Browser support and failures

#### `customElementsNotSupported`

The browser has no custom elements, so the widget mounts its tags another way. Sent once.

- Attributes: `code` only.

#### `errorAddingElement`

A widget tag failed to mount. Sent at once.

- `label`: the error message.
- Attributes: `code` only.

#### `clientFailure`

Something in the widget failed: a request, a script, a step of mounting. Sellwild uses these to find and fix problems; the codes are diagnostic and can change.

- `action`: the failure code, like `widget.element.exception`.
- `label`: the part of the widget that failed.
- Attributes (all strings): `code`, `client` (`widget`), `clientVersion`, `release`, `severity` (`fatal`, `error` or `warn`), `msg` (the error message, with URLs cut to their host and IDs masked), and when known `errName`, `stack`, `httpStatus` and `host`. `seq`, `repeat` and `capped` say where it falls among the page view's failures: the widget sends at most 20 per page view and folds repeats of the same failure together. Extra detail comes in keys starting `ctx.`.
- Sellwild can send failures from only a share of browsers, so don't use them to count readers.

## Counting

Leave out events with `automated` = `1` when you count readers.

- **Page views.** If page view events are on, count `pageView`. Otherwise count `firstAdViewed` for pages where ads were requested. Don't count `view` as page views: it counts tags, and a tag can send it again when it re-lays out.
- **Ad renders.** Count `adRenderSucceeded` and `directAdRenderSucceeded`. Each refresh is a new render. A render isn't a viewable impression: for that, use `viewable_paid` on `pageActivity` or `slots_viewed_paid` on `blockerCheck`.
- **House ads.** Count `houseAdImpression`, or `fill_house` on `pageActivity` or `blockerCheck`. The `fill_house` counts also include Sellwild listings that came through the auction and flip cards showing their marketplace face, so they run higher.
- **Revenue.** `amount`, `bid_cpm_sum` and `bid_cpm_units` are bid prices, not what demand partners pay. Your earnings come from Sellwild's reports.

Questions: [sdk@sellwild.com](mailto:sdk@sellwild.com).
