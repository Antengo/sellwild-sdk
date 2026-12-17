# Listings feed: parity with the web widget

The native feed (`SellwildFeedView` on iOS and Android, `useSellwildListings` in core and React Native) shows the same listings as the web widget, in the same order, for the same reader, and reports the same events. This file is the contract. `feed-vectors.json` beside it holds inputs and outputs made by running the web widget's own functions: every platform's tests read it and must give the same output.

Where this file and the web source disagree, the web source wins: fix this file in the same change. The web source paths below are in the `sellwild-widget` repo.

Words used below:

1. **Reader id (uid)**: the stored events id, `_sw_uid`. Lower-case UUID v4. Kept for good in app storage (UserDefaults, SharedPreferences; core takes a storage adapter). An id stored upper-case by an older SDK is lower-cased on read and written back.
2. **Feed URL**: remote config `LISTINGS`, e.g. `https://cache.sellwild.com/listings-img-data-sm-avif-<pub>`.
3. **Partner code**: remote config `CODE`, lower-cased.
4. **Step store**: a small integer per key, at storage key `_sw_slice_step:<key>`. Read: a whole number above 0, else 0. Write: `(read + 1) % 1e9`. Storage errors read as 0 and are reported (section 9), never thrown.

## 1. Hashes

1. `fnv1a32(s)`: FNV-1a 32-bit over the string's UTF-16 code units (the web's `charCodeAt`), unsigned. Vectors: `fnv1a32`.
2. `hashKey(s)`: vectors `hashKey`. Web source: `src/utils/feedArm.ts`.
3. `feedTag(experiment, arm, rv)`: 6 characters, base 36. Vectors: `feedTag`.

## 2. Feed slices (remote config `SLICES`)

On when `SLICES` is true and the partner code is set.

1. Count: `SLICE_COUNT`, read by `sliceCountOf` (whole number 1..4, else 1). Vectors: `sliceCountOf`.
2. Manifest: `cacheBase(LISTINGS) + "/slices/pubs/<code>.json"`. `cacheBase` is the URL's origin. Read with `manifestSliceIds`: the `slices` array's entries, each a string or an array whose first item is the id; keep ids matching `^s-[a-z0-9]{1,12}$`, first time only, in order. Vectors: `manifestSliceIds`, `urls`.
3. Pick: `stepSlices(ids, sliceStart(ids.length, uid), step, n)` with step from the step store, key `slices:<code>`. No uid: a random start, no step read or written. Vectors: `sliceStart`, `stepSlices`, `sliceStartNoId`.
4. Slice file: `cacheBase + "/slices/<id>"`, plus `-avif` when the feed URL contains `-avif`. The body is a feed response (`{rs: [...]}`). Join the `n` files' listings in pick order and drop ids seen before.
5. Each fetch (manifest, slice) times out after 1500 ms.
6. The step goes up once per slice, the first time a card from that slice is viewable (section 6).
7. Fallback: any failure (no code, manifest fetch fails or times out, no ids, a slice fails, all slices empty) shows the normal feed from `LISTINGS` and reports `feed.slice.missing` (section 9) with context `reason` one of `no-code`, `manifest`, `no-slices`, `fetch`, `timeout`, `empty`, plus `file` and `ms`.
8. Feed config sent with clicks and views (section 7): slices shown `swx=slices`, `swr=<first slice id>`, `swv=<rv from the manifest, if any>`, `swc=<n>`; fallback `swx=slices`, `swr=fallback`.

Web source: `src/utils/slices.ts`, `src/utils/sliceSteps.ts`, `src/core/utils/stateSlices.ts`.

## 3. Local cars (remote config `LOCAL_CAR_LANES`)

1. Lanes: `localCarLanes(LOCAL_CAR_LANES)`: a list (or JSON text of one) of `{lane, percent}`; lane matches `^[a-z0-9-]{1,40}$`, percent a number or numeric text above 0; repeats of a lane add up. Vectors: `localCarLanes`.
2. One lane per feed load, weighted by percent: `localCarsIntegration(lanes, rng)`. Its `frequency` is the sum of all lanes' percents. Vectors: `localCarsIntegration` (rng is a fixed value).
3. The reader's state: from the geo lookup the SDK already makes, two upper-case letters (`normState`). No state: no cars.
4. Manifest: `https://cache.sellwild.com/vehicles/<lane>/states/<st>.json`, state lower-case; read with `manifestSlices(json, lane, st)` (v 1, lane and state must match). Slice: `.../vehicles/<lane>/s/<id>.json`. Pick 3 (1 plus 2 extra) with step key `<lane>:<st>`. Timeouts 1000 ms. Vectors: `manifestSlices`, `urls`.
5. Fallback when the manifest or every slice fails: the numbered file `vehicles/<lane>/vehicles-img-data-sm-<st>-<n>.json`, `n` from `pickNumberedFile` over 80 files (`1 + (sliceStart(80, uid) + step) % 80`, same step key), then the un-numbered file. Its arm is `localCarsFileId(lane, st, n)`.
6. Mix: `insertEveryNth(feed, cars, everyNth(frequency))`: each car once, none already in the feed, at every Nth place; the feed keeps every listing. Vectors: `everyNth`, `insertEveryNth`.
7. A car card shows its `locationText` on the price line when it has one.

Web source: `src/core/utils/localizedListings.ts`, `src/core/utils/localizedMix.ts`, `src/core/utils/stateSlices.ts`.

## 4. Sports listings (`LOCALIZED_LISTINGS` with `urlTemplate` `sports-img-data-sm-{state}.json`)

1. Slices first: manifest `https://cache.sellwild.com/sports-slices/states/<st>.json`, slice `.../sports-slices/s/<id>.json`, step key `sports:<st>`, same rules as cars.
2. Fallback: the numbered file over 100 files (`pickNumberedFile`), then the un-numbered file.
3. Mix with `insertShuffled`: shuffle the sports listings, then `insertEveryNth`. Never replace a feed listing, never show one twice.

## 5. Links

The URL a tap opens. Vectors: `listingUrl`, `lotlinxTaggedUrl`, `tradedoublerClickUrl`, `withWidgetUid`.

1. A LotLinx link (host `lotlinx.com` or a subdomain) gets `tag=<partner code>` (replacing any tag). A partner code that is not `^[a-z0-9_-]+$` after lower-casing leaves the link alone.
2. A SportServer link goes through Tradedoubler: `https://clk.tradedoubler.com/click?p=405617&a=<site>&url=<link>`, site from remote config `TRADEDOUBLER` (default `3505126`). The link's `utm_*` parameters are dropped first.
3. A listing with no link opens `https://sellwild.com/product/<id>?p=<code>&utm_source=<code>&sw=<feedTag(swx or "base", swr or "control", swv)>`. Any sellwild.com link also gets `sw_wuid=<uid>` (replacing one already there).
4. A link that is not http or https is refused: open the sellwild.com product page instead, and report `listings.item_url.refused`.

Web source: `src/core/customizations/urls.ts`.

## 6. Viewable

A card is viewable once at least 50% of it is on screen for 1 continuous second while the app is in the foreground. Count each card once per feed load.

## 7. Events

Sent on the SDK's existing events queue to the events endpoint. Every attribute is a string; empty ones are left out.

1. **Click**, on every tap that opens a link:
   `{event: "clickLotlinx" | "click", label: "<listing id>", attributes: {widgetType: "app", widgetName: "<slug>", code: "<partner code>", version: "<sdk version>", release: "<sdk version>", swx, swr, swv}, uid, createdTime}`. `clickLotlinx` when the listing's link is a LotLinx link.
2. **feedView**, once per feed load, when the app goes to the background or the feed leaves the screen (and at most once): the web's `blockerCheck` feed fields, with the same names, under `attributes`:
   1. `pf_fx` feed experiment (`slices`, or `base`), `pf_fr` arm (first slice id, `fallback`, or `control`), `pf_fv` rv, `pf_fc` feed code (`feedCode(LISTINGS)`, vectors `feedCode`).
   2. `pf_fk` clicks on feed cards, `pf_fo` clicks that left the app.
   3. Cars: `pf_cf` file or slice id shown, `pf_cs` cars shown, `pf_ck` car clicks, `pf_co` car cards viewable, `pf_cx` lane, `pf_cr` read result.
   4. Sports: the same with `pf_l*` (`pf_lf`, `pf_ls`, `pf_lk`, `pf_lo`, `pf_lr`).
   5. `pf_cr` / `pf_lr` read codes: `ok` shown; else `m` (manifest) or `s` (slice) followed by `to` (timeout), `404`, `5xx`, `4xx`, `net`, `bad` (not JSON), `none` (no slice for the state). Web source: `src/core/utils/stateSlices.ts` `SLICE_READS`.
   Web source for every field: `src/utils/feedExposure.ts`, `src/failures/viewSignals.ts`.
3. **view**, once per feed load when the first card is drawn: `{event: "view", attributes: {surface: "app", code, release: "<sdk version>"}}`.

The events Lambda reads `feedView` the way it reads `blockerCheck` for these fields (sellwild-tv-playlist-lambda).

## 8. Network

1. A failed feed fetch (network error, non-2xx, body not JSON) is retried once after 1000 ms, ignoring caches.
2. Every fetch above has its own timeout; none blocks the ads.

## 9. Failures

Failures are reported as `clientFailure` events (the web's `docs/LOGFAILURE.md` section 4 shape): `action` the code, `label` the component, `attributes` `{code, client: "ios"|"android"|"rn", clientVersion, severity, msg}`. Never thrown, never printed. Codes used here: `feed.slice.missing` (warn), `listings.item_url.refused` (warn), `storage.read.exception` (warn), `storage.write.exception` (warn).

## 10. Not copied

1. Feed A/B arms (`FEED_EXPERIMENT`): strategies replaced A/B testing.
2. `pageView` / `pageActivity`: web page events.
