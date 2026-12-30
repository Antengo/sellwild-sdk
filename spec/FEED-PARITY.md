# Listings feed: parity with the web widget

The native feed (`SellwildFeedView` on iOS and Android, `useSellwildListings` in core and React Native) shows the same listings as the web widget, in the same order, for the same reader, and reports the same events. This file is the contract. `feed-vectors.json` beside it holds inputs and outputs made by running the web widget's own functions (`node spec/gen-vectors.mjs`, section 11): every platform's tests read it and must give the same output.

Where this file and the web source disagree, the web source wins: fix this file in the same change. The web source paths below are in the `sellwild-widget` repo.

Words used below:

1. **Reader id (uid)**: the stored events id, `_sw_uid`. Lower-case UUID v4. Kept for good in app storage (UserDefaults, SharedPreferences; core takes a storage adapter). An id stored upper-case by an older SDK is lower-cased on read and written back.
2. **Feed URL**: remote config `LISTINGS`, e.g. `https://cache.sellwild.com/listings-img-data-sm-avif-<pub>`.
3. **Partner code**: remote config `CODE`, lower-cased.
4. **Switch**: a remote config on/off value (`SLICES`). Off when missing, null, `false`, `0`, `""`, or the text `false`, `0`, `no` or `off` (any case, spaces around it dropped). Anything else is on. Vectors: `envFlag`.
5. **Step store**: a small integer per key, at storage key `_sw_slice_step:<key>`. Read: a whole number above 0, else 0. Write: `(read + 1) % 1e9`. Storage errors read as 0 and are reported (section 9), never thrown.
6. **WebP copy**: on a device that cannot draw AVIF (Android 11 and older, iOS 15, and React Native on every Android) each listings file is asked for under its WebP copy's name (the SDK's own rule: the web asks every browser for the same files): `listings-img-data-sm-avif...` and `slices/<id>-avif` without the `-avif`, `sports-` and `vehicles-img-data-sm-...` with `-webp` after `sm`, and a sports or car slice as `<id>-webp.json`. The car files name AVIF photos, `vehicles/photos/<id>-480.avif`, each with a `.webp` beside it: that one is shown, from `cache.sellwild.com`. The rest of this file names the files as the web asks for them, and so do the failure reports. Cases: `webp-files.json`.

## 1. Hashes

1. `fnv1a32(s)`: FNV-1a 32-bit over the string's UTF-8 bytes (the web's `TextEncoder`; a lone surrogate encodes as U+FFFD), unsigned. Vectors: `fnv1a32`.
2. `hashKey(s)`: FNV-1a 32-bit over the string's UTF-16 code units (`charCodeAt`), unsigned. Vectors: `hashKey`. Web source: `src/utils/feedArm.ts`.
3. `feedTag(experiment, arm, rv)`: 6 characters, base 36. Vectors: `feedTag`.
4. `rotationSlice(slices, uid, now)`: `1 + (fnv1a32("slices:" + uid) + floor(now / 3600000)) % slices` (an hourly turn); no uid: a random start; `slices` of 1 or less: none. Vectors: `rotationSlice`.

## 2. Feed slices (remote config `SLICES`)

On when `SLICES` is on (Switch, above) and the reader is on the slices side (item 1).

1. Share: `SLICES_SHARE` percent of readers get slices; the rest get the normal feed exactly as with `SLICES` off (experiment `base`, not a fallback, nothing reported). `slicesShareOf`: a whole number from 0 to 100, as a number or as 1 to 3 digits of text; anything else is 100. `onSlicesSide(share, uid, random)`: 100 is always yes, 0 always no; with a uid `fnv1a32(uid + ":slices-share") % 100 < share`, so a reader stays on one side; with none `random * 100 < share`, one random number per app run. Vectors: `slicesShareOf`, `onSlicesSide`.
2. Count: `SLICE_COUNT`, read by `sliceCountOf` (whole number 1..4, else 1). Vectors: `sliceCountOf`.
3. Manifest: `cacheBase(LISTINGS) + "/slices/pubs/<code>.json"`. `cacheBase` is the feed URL up to its last `/` (the folder the feed file sits in). Read with `manifestSliceIds`: the `slices` array's entries, each a string or an array whose first item is the id; keep ids matching `^s-[a-z0-9]{1,12}$`, first time only, in order. Vectors: `manifestSliceIds`, `urls`. Its reply headers say where the reader is, as the feed's do (section 3.3): the feed may not be asked for at all.
4. Pick: `stepSlices(ids, sliceStart(ids.length, uid), step, n)` with step from the step store, key `slices:<code>`. No uid: a random start, no step read or written. Vectors: `sliceStart`, `stepSlices`, `sliceStartNoId`.
5. Slice file: `cacheBase + "/slices/<id>"`, plus `-avif` when the feed URL contains `-avif`. The body is a feed response (`{result: {rs: [...]}}`).
6. Join (`joinSlices`): one listing from each slice in turn, in pick order: the first of each, then the second of each, and so on. A listing id already placed is dropped, and counts for the slice that placed it. A slice is one kind of thing, so slice after slice would fill a phone's screen with one kind. Vectors: `joinSlices`.
7. Slices come first: the manifest is asked for when the load starts, and its slices the moment it answers. The normal feed (`LISTINGS`) is not asked for when they come. It is asked for, once, when the slices miss or 1500 ms after the load started with no slice here yet (`SLICES_BACKUP_MS`). It is shown when the slices miss, or 3000 ms after the load started (`SLICES_WAIT_MS`), whichever feed is in then; a normal feed that failed is no reason to stop waiting for the slices. Once one of the two is shown the other is dropped, whenever it answers. No request has a shorter time limit of its own. An extra slice (2nd and on) may take what is left of the 3000 ms after the first is in, then it is left out.
8. A manifest or slice request that got no answer, or whose body was cut off, is asked once more at once, past any cache. An HTTP error or a body that is not JSON is a settled answer.
9. The step goes up once per slice, the first time a card from that slice is viewable (section 6).
10. Fallback: the normal feed shown to a reader on the slices side. Its reason is one of `no-code` (no valid partner code), `manifest` (it failed or is not JSON), `no-slices` (it lists none), `fetch` (the first slice failed or is not JSON), `empty` (the first slice has no listings), `timeout` (3000 ms passed). Each but `timeout` is reported once as `feed.slice.missing` (section 9) with context `reason`, `file` and `ms` (sent as `ctx.reason`, `ctx.file`, `ctx.ms`); a slow slice is only counted (item 11). An extra slice that fails is left out, not reported.
11. Feed config sent with clicks and views (section 7): slices shown `swx=slices`, `swr=<first slice id>`, `swv=<rv from the manifest, else the first slice file's rv, else empty>`, `swc=<partner code>`; fallback `swx=slices`, `swr=fallback`, `swv=<the reason>`, `swc=<partner code>` when it is a valid code. Vectors: `fallbackTag`.

Web source: `src/utils/slices.ts`, `src/utils/slicesShare.ts`, `src/utils/sliceSteps.ts`, `src/Widget.tsx` (`fetchSlicesFirst`).

## 3. Local cars (remote config `LOCAL_CAR_LANES`)

1. Lanes: `localCarLanes(LOCAL_CAR_LANES)`: a list (or JSON text of one) of `{lane, percent}`; lane matches `^[a-z0-9][a-z0-9-]{0,24}$`, percent a number or numeric text above 0 (`true` reads as 10); repeats of a lane add up; each lane and the total cap at 100. Vectors: `localCarLanes`.
2. One lane per feed load, weighted by percent: `localCarsIntegration(lanes, rng)`. Its `frequency` is the sum of all lanes' percents. Vectors: `localCarsIntegration` (rng is a fixed value).
3. The reader's state: the app's own location when it gave one, else the `CloudFront-Viewer-Country-Region` header of the reply that brought the cards (the slice manifest or the feed file), two upper-case letters (`normState`). No state: no cars.
4. Manifest: `https://cache.sellwild.com/vehicles/<lane>/states/<st>.json`, state lower-case; read with `manifestSlices(json, lane, st)` (v 1, lane and state must match). Slice: `.../vehicles/<lane>/s/<id>.json`. Pick 3 (1 plus 2 extra) with step key `<lane>:<st>`: the first goes in the feed, the 2 extras are fetched only for house-ad fallback cards. Timeouts 1000 ms. When the manifest's `perSlice` is a number above 3 (`bigSlices`), the light file is read in place of the slice, for the first and the extras: `.../vehicles/<lane>/s/<id>-webp.json`, the same cars with photo addresses, not the photos inside (about 1 KB against 114 KB). A light file's photo address that starts with the bucket's own `https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/` is read from `https://cache.sellwild.com/` instead (`photoOnCdn`). A light file that misses is a slice that missed: go on to item 5. Vectors: `manifestSlices`, `bigSlices`, `photoOnCdn`, `urls`.
5. Fallback when the manifest or the first slice fails: this hour's numbered file `vehicles/<lane>/vehicles-img-data-sm-<st>-<n>.json`, `n = rotationSlice(80, uid, now)` (section 1); the extras are the next 2 numbered files (`nextSlices`, vectors). No un-numbered file for cars. Its arm is `localCarsFileId(lane, st, n)`.
6. Mix: `insertEveryNth(feed, cars, everyNth(frequency))`: each car once, none already in the feed, at every Nth place; the feed keeps every listing. Vectors: `everyNth`, `insertEveryNth`.
7. A car card shows its `locationText` on the price line when it has one.
8. House cards: when a card ad slot first gets no ad and no house image is set, the 2 extra files are fetched (once a feed load, a missing extra slice falling to its numbered file, unreported) and the slot waits for them 1500 ms at most. It shows (`pickExtraCar`) the first extra car, in file order, with a photo, whose id and title (`titleKey`: lower case, letters and digits only) no card shows and whose kind (`carKind`: the first two words of the title after a leading year) no card shows; else the first whose kind differs from the cards just before and after the slot; else the feed's own pick. The cards of other house slots count as cards on the page. A slot picks once a load: drawing the same row again shows the same car and counts nothing new. When the extras fail, the slot is filled from the feed, never left empty. Its card counts for its file (`pf_cx`). Vectors: `titleKey`, `carKind`, `pickExtraCar`. Web source: `src/ads/houseAd.ts`, `src/ads/houseAdPlan.ts`.

Web source: `src/core/utils/localizedListings.ts`, `src/core/utils/localizedMix.ts`, `src/core/utils/stateSlices.ts`.

## 4. Sports listings (`LOCALIZED_LISTINGS` with `urlTemplate` `sports-img-data-sm-{state}.json`)

1. Slices first: manifest `<baseUrl>/sports-slices/states/<st>.json`, slice `<baseUrl>/sports-slices/s/<id>.json` (`baseUrl` from `LOCALIZED_LISTINGS`), step key `sports:<st>`, same rules as cars (1 slice, no extras).
2. Fallback: the numbered file over 100 files (`pickNumberedFile`: `1 + (sliceStart(100, uid) + step) % 100`, same step key), then the state file from `urlTemplate` (numbered by `rotationSlice` only when `LOCALIZED_LISTINGS.slices` is above 1; more than 10000 reads as 10000).
3. Mix with `insertShuffled`: shuffle the sports listings, then `insertEveryNth`. Never replace a feed listing, never show one twice. Vectors: `insertShuffled` (a fixed random number).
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

A host matches when the link is http(s), its host is one of `hosts` or a subdomain of one, and it has no port or user info. A missing, malformed or partial `linkRules` (or a missing `dealer` or `shop`) turns that rule off: links open as they are and taps send `click`. A bad value is never reported as a failure; it is the same as no rule. With no `dealer` rule, a data source `31` listing with no `url` still opens its `remote_url` as it is, as every SDK did before there were rules.

1. A dealer link (`dealer.hosts`) gets `<tagParam>=<partner code>` (replacing any). A partner code that is not `^[a-z0-9_-]{1,40}$` after trimming and lower-casing leaves the link alone. A listing with no `url` of its own opens its `remote_url` only for data source `dealer.dataSource`: tagged when it is a dealer link, as it is otherwise.
2. A shop link (`shop.hosts`) opens `shop.clickUrl` followed by the link, URI-encoded, with its `utm_*` parameters (any case) dropped first. A product page of a `shop.dataSource` listing also gets `shop.productQuery` (empty when the app has no tracker site of its own).
3. A listing with no link opens `https://sellwild.com/product/<id>?p=<code>&utm_source=<code>&sw=<feedTag(swx or "base", swr or "control", swv)>`. Any https link whose host is `sellwild.com` or `www.sellwild.com` also gets `sw_wuid=<uid>` (replacing one already there); no other subdomain does.
4. A link that is not http or https, or is relative (an app has no page to read it against), is refused: open the sellwild.com product page instead, and report `listings.item_url.invalid`.
5. A listing's own link that is not a dealer or shop link gets `tag=<bhTag>` when the theme sets one (replacing any tag).
6. No link carries `sw_wuid` for a person who refused tracking (the SDKs' own rule; the web has no such setting to read). Refused is any of: Apple's tracking prompt denied or restricted; Android's advertising ID limited or deleted; the consent form (IAB TCF) says no to purpose 1, or GDPR applies and it has no answer yet. A setting that could not be read yet counts as refused. A person the app never asked, and a phone with no Google Play services, refused nothing. Events and slices keep the reader id. Cases: `link-id.json`.

Web source: `src/core/customizations/urls.ts`.

## 6. Viewable

A card is viewable once at least 50% of it is on screen for 1 continuous second while the app is in the foreground. Count each card once per feed load. Nothing is timed or counted while the app is in the background.

## 7. Events

Sent on the SDK's existing events queue to the events endpoint. Every attribute is a string; empty ones are left out.

1. **Click**, exactly one on every listing tap, also when the host app handles the tap:
   `{event: "<linkRules.dealer.clickEvent>" | "click", label: "<listing id>", attributes: {target: "listing", dataSourceId, widgetType: "app", widgetName: "<slug>", code: "<partner code>", version: "<sdk version>", release: "<sdk version>", swx, swr, swv}, uid, createdTime}`. `linkRules.dealer.clickEvent` when the listing's `dataSourceId` is `linkRules.dealer.dataSource` (the car dealer feed) and the rule is set; `click` otherwise.
2. **feedView**, once per feed load, when the app goes to the background, the feed leaves the screen or a new feed load replaces it (and at most once; a load with no field to send yet sends nothing and can still send later): the web's `blockerCheck` feed fields, with the same names, under `attributes`. A reader who only went away may come back, so going to the background, or a feed that left the screen and can return, sends it only once a card was viewable or a local card was tapped, not for a `pf_cr` or `pf_lr` alone; the end of the load sends those too. The fields:
   1. `pf_fx` feed experiment (`slices`, or `base`), `pf_fr` arm (first slice id, `fallback`, or `control`), `pf_fv` rv, `pf_fc` feed code (`swc` for slice readers, else `feedCode(LISTINGS)`, vectors `feedCode`). Sent only once a feed card was viewable.
   2. `pf_fk` clicks on feed cards, `pf_fo` clicks that left sellwild.com. A tap counts here also when the host app handles it.
   3. Cars: `pf_cf` first file or slice id drawn, `pf_cs` car cards viewable, `pf_ck` car clicks, `pf_co` car clicks that left sellwild.com, `pf_cx` extra files as `file:seen:clicks:offsite`, comma-joined (at most 4), `pf_cr` read result. Counts cap at 9999.
   4. Sports: the same with `pf_l*` (`pf_lf`, `pf_ls`, `pf_lk`, `pf_lo`, `pf_lr`).
   5. `pf_ids` the listings whose cards were viewable, in the order seen, comma-joined: ids of 1 to 20 digits only, each once, at most 40. A house card's listing is not one of them.
   6. `pf_cr` / `pf_lr` read codes: `ok` shown; else `m` (manifest) or `s` (slice) followed by `to` (timeout), `404`, `5xx`, `4xx`, `net`, `bad` (not JSON), `none` (no slice for the state); `sempty` (the slice had no listings), `x` (the read threw). Web source: `src/core/utils/stateSlices.ts` `SLICE_READS`.
   Vectors for the read codes: `sliceReadCode`. Web source for every field: `src/utils/feedExposure.ts`, `src/failures/perf.ts`.
3. **view**, once per surface (not per feed load), when the surface is asked to load: `{event: "view", attributes: {surface: "feed" | "ad", view_id}}`. The queue adds the partner code.

The events Lambda (sellwild-tv-playlist-lambda) must read `feedView` the way it reads `blockerCheck` for these fields before an SDK release sends it. Until then a `feedView` is counted by nobody.

## 8. Network

1. A feed fetch (the listings feed, a localized or numbered car file) that got no answer (or none in time), a 5xx, or a body that is not JSON is retried once after 1000 ms, skipping caches. A 4xx is a settled answer and is not retried. Web source: `src/Widget.tsx` `fetchFeed`, `src/core/surfaces/listingsFeed.ts` `isRetryableFeedMiss`.
2. None of these fetches blocks the ads. Time limits: the listings feed, the slice manifest and the slices 15000 ms (sections 2.7 and 8.3 decide long before), car and sports manifests and slices 1000 ms each, numbered and state files 3000 ms.
3. The feed is drawn in steps, so a slow or dead host never holds the ads back:
   1. The load starts: ask for the slices (section 2.7), or for the listings feed when the reader has no slices. Nothing of the app's own is waited on for more than 1000 ms first (a storage read, a location callback): it then counts as having given nothing.
   2. The cards are in (the slices, or the listings feed): draw the listing cards and the ad rows at once. Do not wait for cars or sports. These base listings do not change for the rest of the load.
   3. The first cards missed (the slices, or the first try of the listings feed), or 1500 ms went by with none: draw the ad rows alone. When cards come they join the ad rows already there. When none come the ad rows stay.
   4. The local files (cars, sports): one clock for all of them, 2000 ms from when the cards came (`LOCAL_WAIT_MS`). When every one has answered, or at 2000 ms, mix in those that are here, once: sports first, then cars. One that comes later is left out. Web source: `src/Widget.tsx` `LOCAL_WAIT_MS`.
   5. A mix never moves what the reader has seen. The rows from the top down to the last one that has been on screen are kept: each listing in its place, and a listing slot that was empty among them stays empty. The kept listings come out of the mixed list, and the rest of it fills the slots below, in its order. An ad row that exists is kept, never torn down or asked again.
   6. Events do not change: one `view` per surface, one `firstAdViewed`, `listingsError` only after the last miss, one `feedView` per feed load, with local cards counted once they are drawn. A refresh that fails keeps the cards on screen and their load: it can still send its `feedView`.
4. A host list on core or React Native gets the same steps: the listings at once, then the mixed list. A load that a newer one replaced, or whose list is gone, sends no `feedView` of its own and its requests are dropped.

## 9. Failures

The feed reports through each SDK's logFailure module, per `contracts/FAILURES.md`: one `clientFailure` event per failure, with that contract's shape, caps, sampling and throttling. Never thrown, never printed. Other context goes as `ctx.<key>` (empty values left out), and `httpStatus` when there is one. Codes used here (all in `contracts/failure-codes.json`): `feed.slice.missing` (warn), `listings.item_url.invalid` (warn), `storage.read.exception` (warn), `storage.write.exception` (warn), `localized.slice.http` / `localized.slice.parse` (a car or sports manifest or slice answered 5xx or 4xx other than 403/404, or not JSON; warn), `localized.slice.exception` (the read threw; warn); `feed.slice_share.exception` is the web's alone; for a numbered or state file `localized.fetch.http` (not 403/404), `localized.fetch.network`, `localized.fetch.parse` (not JSON), `localized.parse.invalid` (no `result.rs` list), all warn.

## 10. Not copied

1. Feed A/B arms (`FEED_EXPERIMENT`): strategies replaced A/B testing.
2. `pageView` / `pageActivity`: web page events.

## 11. Vectors

`feed-vectors.json` is made by `gen-vectors.mjs`, never by hand. The file holds each case's inputs; the script runs the web widget's own functions on them and writes the outputs.

1. Add a case: put its inputs in the file, then run `node spec/gen-vectors.mjs --widget <a sellwild-widget checkout>`. It reads the checkout's `origin/master`, not its working files (`--ref` for another).
2. Check for drift: the same command with `--check` writes nothing and fails when an output differs from what the web gives today. Run it before a release, and after a change to any web source named above.
3. The link cases use made-up hosts. The script unpacks the web's source into a temporary folder and writes its own made-up link rules over the web's there, before it bundles the functions. So no real host reaches the vectors.
4. The case for this repo's CI: the widget repo is private, so CI cannot run the check; every platform's tests do run on the outputs in the file.
