# Listings feed: parity with the web widget

The native feed (`SellwildFeedView` on iOS and Android, `useSellwildListings` in core and React Native) shows the same listings as the web widget, in the same order, for the same reader, and reports the same events. This file is the contract. `feed-vectors.json` beside it holds inputs and outputs made by running the web widget's own functions: every platform's tests read it and must give the same output.

Where this file and the web source disagree, the web source wins: fix this file in the same change. The web source paths below are in the `sellwild-widget` repo.

Words used below:

1. **Reader id (uid)**: the stored events id, `_sw_uid`. Lower-case UUID v4. Kept for good in app storage (UserDefaults, SharedPreferences; core takes a storage adapter). An id stored upper-case by an older SDK is lower-cased on read and written back.
2. **Feed URL**: remote config `LISTINGS`, e.g. `https://cache.sellwild.com/listings-img-data-sm-avif-<pub>`.
3. **Partner code**: remote config `CODE`, lower-cased.
4. **Step store**: a small integer per key, at storage key `_sw_slice_step:<key>`. Read: a whole number above 0, else 0. Write: `(read + 1) % 1e9`. Storage errors read as 0 and are reported (section 9), never thrown.

## 1. Hashes

1. `fnv1a32(s)`: FNV-1a 32-bit over the string's UTF-8 bytes (the web's `TextEncoder`; a lone surrogate encodes as U+FFFD), unsigned. Vectors: `fnv1a32`.
2. `hashKey(s)`: FNV-1a 32-bit over the string's UTF-16 code units (`charCodeAt`), unsigned. Vectors: `hashKey`. Web source: `src/utils/feedArm.ts`.
3. `feedTag(experiment, arm, rv)`: 6 characters, base 36. Vectors: `feedTag`.
4. `rotationSlice(slices, uid, now)`: `1 + (fnv1a32("slices:" + uid) + floor(now / 3600000)) % slices` (an hourly turn); no uid: a random start; `slices` of 1 or less: none. Vectors: `rotationSlice`.

## 2. Feed slices (remote config `SLICES`)

On when `SLICES` is true and the partner code is set.

1. Count: `SLICE_COUNT`, read by `sliceCountOf` (whole number 1..4, else 1). Vectors: `sliceCountOf`.
2. Manifest: `cacheBase(LISTINGS) + "/slices/pubs/<code>.json"`. `cacheBase` is the feed URL up to its last `/` (the folder the feed file sits in). Read with `manifestSliceIds`: the `slices` array's entries, each a string or an array whose first item is the id; keep ids matching `^s-[a-z0-9]{1,12}$`, first time only, in order. Vectors: `manifestSliceIds`, `urls`.
3. Pick: `stepSlices(ids, sliceStart(ids.length, uid), step, n)` with step from the step store, key `slices:<code>`. No uid: a random start, no step read or written. Vectors: `sliceStart`, `stepSlices`, `sliceStartNoId`.
4. Slice file: `cacheBase + "/slices/<id>"`, plus `-avif` when the feed URL contains `-avif`. The body is a feed response (`{result: {rs: [...]}}`). Join the `n` files' listings in pick order and drop ids seen before.
5. Each fetch (manifest, slice) times out after 1500 ms.
6. The step goes up once per slice, the first time a card from that slice is viewable (section 6).
7. Fallback: any failure (no code, manifest fetch fails or times out, no ids, the first slice fails or times out, the first slice is empty) shows the normal feed from `LISTINGS` and reports `feed.slice.missing` (section 9) with context `reason` one of `no-code`, `manifest`, `no-slices`, `fetch`, `timeout`, `empty`, plus `file` and `ms` (sent as `ctx.reason`, `ctx.file`, `ctx.ms`). An extra slice (2nd and on) that fails is left out, not reported.
8. Feed config sent with clicks and views (section 7): slices shown `swx=slices`, `swr=<first slice id>`, `swv=<rv from the manifest, else the first slice file's rv, else empty>`, `swc=<partner code>`; fallback `swx=slices`, `swr=fallback`, `swv` empty, `swc=<partner code>` when it is a valid code. While the slices are out (section 8.3) the load is a fallback load. A click and its link name the feed the card came from: a slice's card the slices, a feed-file card the first draw. The feedView names the slices from the first of their cards seen or tapped; slices that showed no card are not credited.

Web source: `src/utils/slices.ts`, `src/utils/sliceSteps.ts`, `src/core/utils/stateSlices.ts`.

## 3. Local cars (remote config `LOCAL_CAR_LANES`)

1. Lanes: `localCarLanes(LOCAL_CAR_LANES)`: a list (or JSON text of one) of `{lane, percent}`; lane matches `^[a-z0-9][a-z0-9-]{0,24}$`, percent a number or numeric text above 0 (`true` reads as 10); repeats of a lane add up; each lane and the total cap at 100. Vectors: `localCarLanes`.
2. One lane per feed load, weighted by percent: `localCarsIntegration(lanes, rng)`. Its `frequency` is the sum of all lanes' percents. Vectors: `localCarsIntegration` (rng is a fixed value).
3. The reader's state: from the geo lookup the SDK already makes, two upper-case letters (`normState`). No state: no cars.
4. Manifest: `https://cache.sellwild.com/vehicles/<lane>/states/<st>.json`, state lower-case; read with `manifestSlices(json, lane, st)` (v 1, lane and state must match). Slice: `.../vehicles/<lane>/s/<id>.json`. Pick 3 (1 plus 2 extra) with step key `<lane>:<st>`: the first goes in the feed, the 2 extras are fetched only for house-ad fallback cards. Timeouts 1000 ms. Vectors: `manifestSlices`, `urls`.
5. Fallback when the manifest or the first slice fails: this hour's numbered file `vehicles/<lane>/vehicles-img-data-sm-<st>-<n>.json`, `n = rotationSlice(80, uid, now)` (section 1); the extras are the next numbered files. No un-numbered file for cars. Its arm is `localCarsFileId(lane, st, n)`.
6. Mix: `insertEveryNth(feed, cars, everyNth(frequency))`: each car once, none already in the feed, at every Nth place; the feed keeps every listing. Vectors: `everyNth`, `insertEveryNth`.
7. A car card shows its `locationText` on the price line when it has one.
8. House cards: when a card ad slot first gets no ad and no house image is set, the 2 extra files are fetched (once a feed load, a missing extra slice falling to its numbered file, unreported) and the slot waits for them 1500 ms at most. It shows the first extra car, in file order, with a photo, whose id and title (`titleKey`: lower case, letters and digits only) no card shows and whose kind (`carKind`: the first two words of the title after a leading year) no card shows; else the first whose kind differs from the cards just before and after the slot; else the feed's own pick. Its card counts for its file (`pf_cx`). Web source: `src/ads/houseAd.ts`, `src/ads/houseAdPlan.ts`.

Web source: `src/core/utils/localizedListings.ts`, `src/core/utils/localizedMix.ts`, `src/core/utils/stateSlices.ts`.

## 4. Sports listings (`LOCALIZED_LISTINGS` with `urlTemplate` `sports-img-data-sm-{state}.json`)

1. Slices first: manifest `<baseUrl>/sports-slices/states/<st>.json`, slice `<baseUrl>/sports-slices/s/<id>.json` (`baseUrl` from `LOCALIZED_LISTINGS`), step key `sports:<st>`, same rules as cars (1 slice, no extras).
2. Fallback: the numbered file over 100 files (`pickNumberedFile`: `1 + (sliceStart(100, uid) + step) % 100`, same step key), then the state file from `urlTemplate` (numbered by `rotationSlice` only when `LOCALIZED_LISTINGS.slices` is above 1).
3. Mix with `insertShuffled`: shuffle the sports listings, then `insertEveryNth`. Never replace a feed listing, never show one twice.
4. With cars on too: sports go in first, then cars with `insertEveryNth`.

## 5. Links

The URL a tap opens. Vectors: `listingUrl`, `dealerTaggedUrl`, `shopClickUrl`, `withWidgetUid`. Each link vector carries the `linkRules` it was made under.

The link rules come from the remote app config's `linkRules` object; the SDKs hold no hosts or ids of their own. The web builds it from its own rules (widget `scripts/lib/build-app-config.mjs` `appLinkRules`), with the app's own click tracker site filled in. The key is lower-case because older SDKs pass UPPER_CASE object keys to Prebid Server as bidder params.

```json
"linkRules": {
  "dealer": { "hosts": ["dealer.example"], "dataSource": "31", "tagParam": "tag", "clickEvent": "clickDealer" },
  "shop":   { "hosts": ["shop.example"], "dataSource": "35", "clickUrl": "https://clicks.example/click?p=100001&a=2000002&url=", "productQuery": "" }
}
```

A host matches when the link is http(s), its host is one of `hosts` or a subdomain of one, and it has no port or user info. A missing, malformed or partial `linkRules` (or a missing `dealer` or `shop`) turns that rule off: links open as they are and taps send `click`. A bad value is never reported as a failure; it is the same as no rule. With no rules at all (neither `dealer` nor `shop`), a data source `31` listing with no `url` still opens its `remote_url` as it is, as every SDK did before there were rules.

1. A dealer link (`dealer.hosts`) gets `<tagParam>=<partner code>` (replacing any). A partner code that is not `^[a-z0-9_-]{1,40}$` after trimming and lower-casing leaves the link alone. A listing with no `url` of its own opens its `remote_url` only for data source `dealer.dataSource`: tagged when it is a dealer link, as it is otherwise.
2. A shop link (`shop.hosts`) opens `shop.clickUrl` followed by the link, URI-encoded, with its `utm_*` parameters (any case) dropped first. A product page of a `shop.dataSource` listing also gets `shop.productQuery` (empty when the app has no tracker site of its own).
3. A listing with no link opens `https://sellwild.com/product/<id>?p=<code>&utm_source=<code>&sw=<feedTag(swx or "base", swr or "control", swv)>`. Any https sellwild.com link also gets `sw_wuid=<uid>` (replacing one already there).
4. A link that is not http or https is refused: open the sellwild.com product page instead, and report `listings.item_url.invalid`.
5. A listing's own link that is not a dealer or shop link gets `tag=<bhTag>` when the theme sets one (replacing any tag). A relative link cannot take the tag: it opens as it is, and reports `listings.item_url.invalid`.

Web source: `src/core/customizations/urls.ts`.

## 6. Viewable

A card is viewable once at least 50% of it is on screen for 1 continuous second while the app is in the foreground. Count each card once per feed load.

## 7. Events

Sent on the SDK's existing events queue to the events endpoint. Every attribute is a string; empty ones are left out.

1. **Click**, exactly one on every listing tap, also when the host app handles the tap:
   `{event: "<linkRules.dealer.clickEvent>" | "click", label: "<listing id>", attributes: {target: "listing", dataSourceId, widgetType: "app", widgetName: "<slug>", code: "<partner code>", version: "<sdk version>", release: "<sdk version>", swx, swr, swv}, uid, createdTime}`. `linkRules.dealer.clickEvent` when the listing's `dataSourceId` is `linkRules.dealer.dataSource` (the car dealer feed) and the rule is set; `click` otherwise.
2. **feedView**, once per feed load, when the app goes to the background, the feed leaves the screen or a new feed load replaces it (and at most once; a load with no field to send yet sends nothing and can still send later): the web's `blockerCheck` feed fields, with the same names, under `attributes`. A reader who only went away may come back, so going to the background, or a feed that left the screen and can return, sends it only once a card was viewable or a local card was tapped, not for a `pf_cr` or `pf_lr` alone; the end of the load sends those too. The fields:
   1. `pf_fx` feed experiment (`slices`, or `base`), `pf_fr` arm (first slice id, `fallback`, or `control`), `pf_fv` rv, `pf_fc` feed code (`swc` for slice readers, else `feedCode(LISTINGS)`, vectors `feedCode`). Sent only once a feed card was viewable.
   2. `pf_fk` clicks on feed cards, `pf_fo` clicks that left the app.
   3. Cars: `pf_cf` first file or slice id drawn, `pf_cs` car cards viewable, `pf_ck` car clicks, `pf_co` car clicks that left sellwild.com, `pf_cx` extra files as `file:seen:clicks:offsite`, comma-joined (at most 4), `pf_cr` read result. Counts cap at 9999.
   4. Sports: the same with `pf_l*` (`pf_lf`, `pf_ls`, `pf_lk`, `pf_lo`, `pf_lr`).
   5. `pf_cr` / `pf_lr` read codes: `ok` shown; else `m` (manifest) or `s` (slice) followed by `to` (timeout), `404`, `5xx`, `4xx`, `net`, `bad` (not JSON), `none` (no slice for the state); `sempty` (the slice had no listings), `x` (the read threw). Web source: `src/core/utils/stateSlices.ts` `SLICE_READS`.
   Web source for every field: `src/utils/feedExposure.ts`, `src/failures/viewSignals.ts`.
3. **view**, once per surface (not per feed load), when the surface is asked to load: `{event: "view", attributes: {surface: "feed" | "ad", view_id}}`. The queue adds the partner code.

The events Lambda reads `feedView` the way it reads `blockerCheck` for these fields (sellwild-tv-playlist-lambda).

## 8. Network

1. A feed fetch (the listings feed, a localized or numbered car file) that got no answer (or none in time), a 5xx, or a body that is not JSON is retried once after 1000 ms, skipping caches. A 4xx is a settled answer and is not retried. Web source: `src/Widget.tsx` `fetchFeed`, `src/core/surfaces/listingsFeed.ts` `isRetryableFeedMiss`.
2. Every fetch above has its own timeout; none blocks the ads. iOS: feed slices 1500 ms, car and sports manifests and slices 1000 ms each, numbered and state files 3000 ms.
3. The feed is drawn in steps, so a slow or dead host never holds the ads back:
   1. The main listings feed answers: draw the listing cards and the ad rows at once. Do not wait for feed slices, cars or sports.
   2. The local files (slices, cars, sports) answer later: mix them in under the same rules as a full load. A row the reader has already had on screen keeps its listing and its place; only rows below it may change. An ad row that exists is kept, never torn down or asked again.
   3. The first try of the main feed misses: draw the ad rows alone at once, then retry as in 1. When the retry answers, the listing cards join the ad rows already there. When it misses too, the ad rows stay.
   4. Events do not change: one `view` per surface, one `firstAdViewed`, `listingsError` only after the last miss, one `feedView` per feed load, with local cards counted once they are drawn.

## 9. Failures

The feed reports through each SDK's logFailure module, per `contracts/FAILURES.md`: one `clientFailure` event per failure, with that contract's shape, caps, sampling and throttling. Never thrown, never printed. Other context goes as `ctx.<key>` (empty values left out), and `httpStatus` when there is one. Codes used here (all in `contracts/failure-codes.json`): `feed.slice.missing` (warn), `listings.item_url.invalid` (warn), `storage.read.exception` (warn), `storage.write.exception` (warn), `localized.slice.http` / `localized.slice.parse` (a car or sports manifest or slice answered 5xx or 4xx other than 403/404, or not JSON; warn), `localized.slice.exception` (the read threw; warn); for a numbered or state file `localized.fetch.http` (not 403/404), `localized.fetch.network`, `localized.fetch.parse` (not JSON), `localized.parse.invalid` (no `result.rs` list), all warn.

## 10. Not copied

1. Feed A/B arms (`FEED_EXPERIMENT`): strategies replaced A/B testing.
2. `pageView` / `pageActivity`: web page events.
