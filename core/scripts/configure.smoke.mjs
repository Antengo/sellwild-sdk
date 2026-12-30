// Smoke test for `configure()` and the listings-URL fallback.
//
// Run with: `node core/scripts/configure.smoke.mjs` from the repo root.
// Requires `core/dist` to exist — run `npm run build` in core first.

import { configure, clearRemoteConfigCache, fetchRemoteConfig, resolveListingsUrl, resolveAdStack, parseAdStack, setFailureContext, setRemoteConfigLoader } from '../dist/index.js'

let pass = 0
let fail = 0

function check(name, ok, detail) {
  if (ok) {
    pass++
    console.log(`  ok ${name}`)
  } else {
    fail++
    console.error(`  FAIL ${name}`, detail ?? '')
  }
}

function makeFetch(payload, status = 200) {
  const calls = []
  const fn = (url) => {
    calls.push(url)
    if (payload === null) {
      return Promise.resolve(new Response('not found', { status: 404 }))
    }
    return Promise.resolve(new Response(JSON.stringify(payload), { status }))
  }
  fn.calls = calls
  return fn
}

// The tests below fake failures, and the SDK reports failures to
// events.sellwild.com. On 2026-12-29 these ones reached the live error list, so
// the reports are kept here and nothing in this file gets the real fetch back.
const reports = []
setFailureContext({ sink: { push: (event) => reports.push(event), flushNow: () => {} } })

// Test 1 — Successful CDN fetch populates listingsUrl, mobileZids, app identity
{
  clearRemoteConfigCache()
  const mock = makeFetch({
    CODE: 'acme',
    LISTINGS: 'https://cache.sellwild.com/listings-img-data-sm',
    MOBILE_ZID: ['12345', '67890'],
    AD_REFRESH_INTERVAL: 30,
    APP_BUNDLE_ID: 'com.acme.app',
    APP_STORE_URL: 'https://play.google.com/store/apps/details?id=com.acme.app',
  })
  globalThis.fetch = mock

  const config = await configure('acme', 'acme-main')

  check('partnerCode preserved', config.partnerCode === 'acme')
  check('slug preserved', config.slug === 'acme-main')
  check(
    'listingsUrl from CDN',
    config.listingsUrl === 'https://cache.sellwild.com/listings-img-data-sm',
  )
  check(
    'mobileZids from CDN',
    Array.isArray(config.mobileZids) && config.mobileZids.length === 2,
  )
  check('appBundleId from CDN', config.appBundleId === 'com.acme.app')
  check(
    'fetched expected URL',
    mock.calls[0] === 'https://widget.sellwild.com/app/acme/acme-main.json',
    mock.calls[0],
  )
}

// Test 2 — 404 falls back gracefully, listingsUrl resolves deterministically
{
  clearRemoteConfigCache()
  globalThis.fetch = makeFetch(null)
  const config = await configure('newpartner', 'newpartner-main')
  check('404 → partnerCode set', config.partnerCode === 'newpartner')
  check('404 → listingsUrl undefined', config.listingsUrl === undefined)
  check(
    '404 → resolveListingsUrl gives general listings cache default',
    resolveListingsUrl(config) === 'https://cache.sellwild.com/listings-img-data-sm',
  )
}

// Test 3 — overrides win over CDN
{
  clearRemoteConfigCache()
  globalThis.fetch = makeFetch({
    APP_BUNDLE_ID: 'com.cdn.value',
    DEBUG: false,
  })
  const config = await configure('acme', 'acme-main', {
    overrides: { appBundleId: 'com.app.override', debug: true },
  })
  check('override wins over CDN appBundleId', config.appBundleId === 'com.app.override')
  check('override wins over CDN debug', config.debug === true)
}

// Test 4 — cache prevents second fetch
{
  clearRemoteConfigCache()
  const mock = makeFetch({ CODE: 'acme' })
  globalThis.fetch = mock
  await fetchRemoteConfig('acme', 'acme-main')
  await fetchRemoteConfig('acme', 'acme-main')
  check('cache prevents second fetch', mock.calls.length === 1)
}

// Test 5 — config.remote contains raw CDN payload (passthrough for unmapped keys)
{
  clearRemoteConfigCache()
  const raw = {
    CODE: 'acme',
    LISTINGS: 'https://cache.sellwild.com/listings-img-data-sm',
    // Unmapped CMS keys (no entry in KEY_MAP) — must still flow through:
    BIDDER2: { cid: 'cid-1' },
    BIDDER4: { tagId: 'tag-1' },
    BIDDER7: { tagid: 12345 },
    BIDDER8: { pubId: 'abc' },
    BIDDER9: { placementId: 'placement-1' },
  }
  globalThis.fetch = makeFetch(raw)
  const config = await configure('acme', 'acme-main')
  check('remote populated', config.remote && typeof config.remote === 'object')
  check('remote carries unmapped BIDDER2', config.remote?.BIDDER2?.cid === 'cid-1')
  check('remote carries unmapped BIDDER4', config.remote?.BIDDER4?.tagId === 'tag-1')
  check('remote carries unmapped BIDDER7', config.remote?.BIDDER7?.tagid === 12345)
}

// Test 6 — IAB_CATS scalar from CDN is coerced to string[] (regression: $configIabCats.join is not a function)
{
  clearRemoteConfigCache()
  globalThis.fetch = makeFetch({
    CODE: 'acme',
    IAB_CATS: 'IAB15', // CMS ships scalar; SDK type is string[]
  })
  const config = await configure('acme', 'acme-iab-scalar')
  check('iabCats coerced from string to array', Array.isArray(config.iabCats))
  check('iabCats has expected single value', config.iabCats?.length === 1 && config.iabCats[0] === 'IAB15')

  clearRemoteConfigCache()
  globalThis.fetch = makeFetch({
    CODE: 'acme',
    IAB_CATS: 'IAB15, IAB15-10 ,IAB7',
  })
  const config2 = await configure('acme', 'acme-iab-csv')
  check(
    'iabCats coerced from CSV string',
    Array.isArray(config2.iabCats) &&
      config2.iabCats.length === 3 &&
      config2.iabCats[0] === 'IAB15' &&
      config2.iabCats[1] === 'IAB15-10' &&
      config2.iabCats[2] === 'IAB7',
  )
}

// Test 7 — ad-stack parse tolerance
{
  check('parseAdStack BOTH', parseAdStack('BOTH') === 'both')
  check('parseAdStack alias google → gamOnly', parseAdStack('google') === 'gamOnly')
  check('parseAdStack PREBID_ONLY → prebidOnly', parseAdStack('PREBID_ONLY') === 'prebidOnly')
  check('parseAdStack gam-only (hyphen) → gamOnly', parseAdStack('gam-only') === 'gamOnly')
  check('parseAdStack unknown → undefined', parseAdStack('xyz') === undefined)
}

// Test 8 — ad-stack mapping from CDN + resolution precedence
{
  clearRemoteConfigCache()
  globalThis.fetch = makeFetch({
    CODE: 'acme',
    AD_STACK: 'PREBID',
    AD_STACK_BY_ZONE: { '43': 'GAM', '44': 'BOTH' },
  })
  const config = await configure('acme', 'acme-adstack')
  check('AD_STACK mapped to adStack', config.adStack === 'prebidOnly')
  check('AD_STACK_BY_ZONE mapped', config.adStackByZone?.['43'] === 'gamOnly')
  // Global hard-wins over per-zone.
  check('global hard-wins over per-zone', resolveAdStack(config, '43') === 'prebidOnly')
  check('global hard-wins (no zone)', resolveAdStack(config) === 'prebidOnly')
}

// Test 9 — per-zone applies when no global; default prebidOnly
{
  clearRemoteConfigCache()
  globalThis.fetch = makeFetch({
    CODE: 'acme',
    AD_STACK_BY_ZONE: { '43': 'gamOnly', '99': 'prebidOnly' },
  })
  const config = await configure('acme', 'acme-perzone')
  check('per-zone 43 → gamOnly', resolveAdStack(config, '43') === 'gamOnly')
  check('per-zone 99 → prebidOnly', resolveAdStack(config, 99) === 'prebidOnly')
  check('unlisted zone → prebidOnly', resolveAdStack(config, '7') === 'prebidOnly')
  check('no zone, no global → prebidOnly', resolveAdStack(config) === 'prebidOnly')
}

// Test 10 — absent keys fall back to prebidOnly (never a GAM request)
{
  clearRemoteConfigCache()
  globalThis.fetch = makeFetch({ CODE: 'acme' })
  const config = await configure('acme', 'acme-default')
  check('no AD_STACK keys → adStack undefined', config.adStack === undefined)
  check('no AD_STACK keys → resolves prebidOnly', resolveAdStack(config, '43') === 'prebidOnly')
}

// Tests 11 to 17 — when it downloads and when it reuses. The iOS and Android
// SellwildConfigLoader tests check the same cases.
{
  const realNow = Date.now
  let now = 1_000_000
  Date.now = () => now
  // Answers are used in order; the last one repeats. A number is a status code,
  // null a network error.
  const cdn = (answers, delayMs = 0) => {
    const fn = async (url) => {
      fn.calls.push(url)
      const next = answers.length > 1 ? answers.shift() : answers[0]
      if (delayMs) await new Promise((r) => setTimeout(r, delayMs))
      if (next === null) throw new Error('offline')
      if (typeof next === 'number') return new Response('', { status: next })
      return new Response(JSON.stringify({ TITLE: next }), { status: 200 })
    }
    fn.calls = []
    clearRemoteConfigCache()
    globalThis.fetch = fn
    return fn
  }
  const title = async (slug = 'main', options) => (await fetchRemoteConfig('acme', slug, options)).title

  let mock = cdn(['one', 'two'])
  await title()
  now += 299_999
  check('reused within five minutes', (await title()) === 'one' && mock.calls.length === 1)
  now += 1
  check('downloaded again after five minutes', (await title()) === 'two' && mock.calls.length === 2)

  mock = cdn(['one'], 50)
  const together = await Promise.all(Array.from({ length: 8 }, () => title()))
  check('calls made together share one download', together.every((t) => t === 'one') && mock.calls.length === 1)

  cdn(['one', 'two'])
  await title()
  check('another slug downloads its own', (await title('other')) === 'two')

  cdn(['one', null, 'two'])
  await title()
  now += 300_000
  check('a failure uses the last good config', (await title()) === 'one')
  check('a failure is not reused', (await title()) === 'two')

  cdn(['one', 404, null])
  await title()
  now += 300_000
  check('a removed config is not used', (await title()) === undefined && (await title()) === undefined)

  cdn(['one', 403])
  await title()
  now += 300_000
  const refused = [await title(), await title(), await title()]
  check('three 403s in a row mean removed', refused.join() === 'one,one,', refused)

  mock = cdn(['one'], 50)
  const abort = new AbortController()
  const [aborted, shared] = [title('main', { signal: abort.signal }), title()]
  abort.abort()
  check('abort ends only its own call', (await aborted) === undefined && (await shared) === 'one' && mock.calls.length === 1)

  // Test 18 — React Native: the native SDK answers instead of fetch.
  mock = cdn(['fetched'])
  const asked = []
  let cleared = 0
  setRemoteConfigLoader({
    load: async (...args) => { asked.push(args); return JSON.stringify({ TITLE: 'native' }) },
    clear: () => { cleared++ },
  })
  const native = await configure('acme', 'main', { timeout: 900, useCachedConfigFirst: true })
  check('loader answers instead of fetch', native.title === 'native' && mock.calls.length === 0)
  check('loader gets the options', JSON.stringify(asked) === JSON.stringify([['acme', 'main', { timeout: 900, useCachedConfigFirst: true }]]), asked)
  clearRemoteConfigCache()
  check('clear reaches the loader', cleared === 1)
  setRemoteConfigLoader({ load: async () => null, clear: () => {} })
  check('loader with nothing gives defaults', (await configure('acme', 'main')).partnerCode === 'acme')
  setRemoteConfigLoader(null)
  Date.now = realNow
}

// Test 19 — the faked failures were reported, and only to this file.
check('faked failures stay here', reports.length > 0)

// Not the real fetch: anything still queued when the process ends goes nowhere.
globalThis.fetch = async () => new Response('', { status: 204 })

console.log(`\n${pass} passed, ${fail} failed`)
if (fail > 0) process.exit(1)
