// A loaded feed in use (spec sections 1 words, 5, 6, 7, 9): the reader id,
// tap URLs and click events, view and feedView with the pf_* fields, the
// viewable rule, and the failure reporter's limits.

import { test } from 'node:test'
import assert from 'node:assert/strict'
import { sdk, FEED, UID, body, feedFile, scriptedFetcher, testStorage, eventList, config, options } from './helpers.mjs'

const BASE = 'https://cache.sellwild.com'
const MANIFEST = `${BASE}/slices/pubs/examplepub.json`
const SLICES = ['s-a1', 's-b2', 's-c3', 's-d4', 's-e5']
const LANE = 'examplecars'
const CAR_MANIFEST = `${BASE}/vehicles/${LANE}/states/tx.json`

async function loaded (remote = {}, routes = {}, extra = {}, cfg = {}) {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2, 3], { rv: 'r1' }, { 2: { url: 'https://shop.example/item/2' }, 3: { dataSourceId: '31', remote_url: 'https://www.lotlinx.com/?ad=3' } })), ...routes })
  const o = options(f, extra)
  o.storage.items.set('_sw_uid', UID)
  const r = await sdk.loadSellwildFeed(config(remote, cfg), o)
  assert.equal(r.ok, true)
  return { r, o, s: r.session, sink: o.sink }
}

// ── Reader id (words 1) ──────────────────────────────────────────────────────

test('uid: a new reader gets a lower-case UUID v4, stored for good', async () => {
  const o = options(scriptedFetcher({ [FEED]: body(feedFile([1])) }))
  const r = await sdk.loadSellwildFeed(config(), o)
  assert.match(r.uid, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  assert.equal(o.storage.items.get('_sw_uid'), r.uid)
  const again = await sdk.loadSellwildFeed(config(), { ...o })
  assert.equal(again.uid, r.uid)
})

test('uid: one stored upper-case is lower-cased on read and written back', async () => {
  const storage = testStorage({ _sw_uid: ' 2F1C6A0E-8F4B-4C3E-9D2A-1B7E5C9A3F10 ' }, { async: true })
  const o = options(scriptedFetcher({ [FEED]: body(feedFile([1])) }), { storage })
  const r = await sdk.loadSellwildFeed(config(), o)
  assert.equal(r.uid, UID)
  assert.equal(storage.items.get('_sw_uid'), UID)
})

test('uid: storage that fails gives an id for this run and reports it', async () => {
  const sink = eventList()
  const reporter = new sdk.FailureReporter(sink, 'examplepub')
  const broken = testStorage({}, { failRead: true })
  const a = await sdk.readReaderId(broken, reporter)
  const b = await sdk.readReaderId(broken, reporter)
  assert.equal(a, b)
  assert.equal(sink.failures('storage.read.exception')[0].attributes['ctx.op'], 'uid')

  const noWrite = testStorage({}, { failWrite: true, async: true })
  const c = await sdk.readReaderId(noWrite, reporter)
  assert.equal(await sdk.readReaderId(noWrite, reporter), c)
  assert.equal(sink.failures('storage.write.exception').length, 2)
})

test('uid: the default sink puts the reader id on every queued event', async () => {
  sdk.eventQueue.setEnabled(false)
  const storage = testStorage({ _sw_uid: UID })
  const r = await sdk.loadSellwildFeed(config(), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage, delay: async () => {} })
  assert.equal(r.ok, true)
  assert.equal(sdk.eventQueue.getUid(), UID)
  sdk.eventQueue.setEnabled(true)
})

test('uid: newUid and normalizeUid', () => {
  for (let i = 0; i < 20; i++) assert.match(sdk.newUid(), /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  assert.equal(sdk.normalizeUid('  AB  '), 'ab')
  assert.equal(sdk.normalizeUid('   '), null)
  assert.equal(sdk.normalizeUid(7), null)
})

// ── Links (section 5) and clicks (7.1) ───────────────────────────────────────

test('tap: a feed listing with no link opens the product page with sw= and sw_wuid, and sends click', async () => {
  const { s, r, sink } = await loaded()
  const url = s.tap(r.listings[0])
  assert.equal(url, `https://sellwild.com/product/1?p=examplepub&utm_source=examplepub&sw=${sdk.feedTag('base', 'control', 'r1')}&sw_wuid=${UID}`)
  const [click] = sink.named('click')
  assert.deepEqual(click, {
    event: 'click',
    label: '1',
    attributes: { widgetType: 'app', widgetName: 'examplepub-app', code: 'examplepub', version: sdk.SDK_VERSION, release: sdk.SDK_VERSION, swx: 'base', swr: 'control', swv: 'r1' },
  })
})

test('tap: the car dealer listing sends clickLotlinx and opens its tagged link', async () => {
  const { s, r, sink } = await loaded()
  assert.equal(s.tap(r.listings[2]), 'https://www.lotlinx.com/?ad=3&tag=examplepub')
  assert.equal(sink.named('clickLotlinx').length, 1)
  assert.equal(sink.named('clickLotlinx')[0].label, '3')
})

test('tap: by id works the same as by listing', async () => {
  const { s } = await loaded()
  assert.equal(s.urlFor('2'), 'https://shop.example/item/2')
  assert.equal(s.tap('2'), 'https://shop.example/item/2')
})

test('tap: bhTag tags other links; the sports shop goes through the click tracker with the widget\'s site', async () => {
  const routes = { [FEED]: body(feedFile([5, 6, 7], {}, { 5: { url: 'https://shop.example/a?tag=x' }, 6: { url: 'https://www.sportserver.com/p/6?utm_source=a&k=1' }, 7: { dataSourceId: '35' } })) }
  const { s, r } = await loaded({ TRADEDOUBLER: { siteId: 42 } }, routes, {}, { bhTag: 'bh-1' })
  assert.equal(s.urlFor(r.listings[0]), 'https://shop.example/a?tag=bh-1')
  assert.equal(s.urlFor(r.listings[1]), 'https://clk.tradedoubler.com/click?p=405617&a=42&url=https%3A%2F%2Fwww.sportserver.com%2Fp%2F6%3Fk%3D1')
  assert.match(s.urlFor(r.listings[2]), /^https:\/\/sellwild\.com\/product\/7\?p=examplepub&utm_source=examplepub&sw=[0-9a-z]{6}&tda=42&sw_wuid=/)
})

test('tap: a link that is not http(s) is refused, opens the product page, and is reported', async () => {
  const routes = { [FEED]: body(feedFile([8], {}, { 8: { url: ' JavaScript:alert(1)' } })) }
  const { s, r, sink } = await loaded({}, routes)
  const url = s.tap(r.listings[0])
  assert.match(url, /^https:\/\/sellwild\.com\/product\/8\?p=examplepub/)
  const [f] = sink.failures('listings.item_url.invalid')
  assert.equal(f.label, 'listings')
  assert.equal(f.attributes.severity, 'warn')
})

test('tap: a relative link with a bhTag stays as it is and is reported', async () => {
  const routes = { [FEED]: body(feedFile([8], {}, { 8: { url: '/item/8' } })) }
  const { s, r, sink } = await loaded({}, routes, {}, { bhTag: 'bh-1' })
  assert.equal(s.tap(r.listings[0]), '/item/8')
  assert.equal(sink.failures('listings.item_url.invalid').length, 1)
})

test('tap: a slice reader\'s click carries the slice tag', async () => {
  const routes = { [MANIFEST]: body({ rv: 'r12', slices: SLICES }), [`${BASE}/slices/s-d4-avif`]: body(feedFile([40])) }
  const { s, r, sink } = await loaded({ SLICES: true }, routes)
  s.tap(r.listings[0])
  assert.deepEqual(sink.named('click')[0].attributes, { widgetType: 'app', widgetName: 'examplepub-app', code: 'examplepub', version: sdk.SDK_VERSION, release: sdk.SDK_VERSION, swx: 'slices', swr: 's-d4', swv: 'r12' })
  assert.match(s.urlFor(r.listings[0]), new RegExp(`sw=${sdk.feedTag('slices', 's-d4', 'r12')}&sw_wuid=`))
})

test('links: isOffsite, setSearchParam and removeSearchParams edge cases', () => {
  assert.equal(sdk.isOffsite('https://sellwild.com/p'), false)
  assert.equal(sdk.isOffsite('https://www.sellwild.com/p'), false)
  assert.equal(sdk.isOffsite('https://shop.example/p'), true)
  assert.equal(sdk.isOffsite('https://sellwild.com.evil.example/p'), true)
  assert.equal(sdk.isOffsite('/relative'), false)
  assert.equal(sdk.setSearchParam('https://A.Example', 'tag', 'a b'), 'https://a.example/?tag=a+b')
  assert.equal(sdk.setSearchParam('https://a.example/?tag=1&x=%zz&tag=2#f', 'tag', 'é'), 'https://a.example/?tag=%C3%A9&x=%25zz#f')
  assert.equal(sdk.setSearchParam('relative/path', 'tag', 'x'), null)
  assert.equal(sdk.removeSearchParams('https://a.example/p?a=1', () => false), 'https://a.example/p?a=1')
  assert.equal(sdk.removeSearchParams('https://a.example/p?utm_a=1', (k) => k.startsWith('utm_')), 'https://a.example/p')
  assert.equal(sdk.isCarDealerUrl('https://lotlinx.com.evil.example/x'), false)
  assert.equal(sdk.isCarDealerUrl('https://a.b.lotlinx.com'), true)
  assert.equal(sdk.isWebLink('java\tscript:x'), false)
  assert.equal(sdk.isWebLink('//cdn.example/x'), true)
  assert.equal(sdk.trackerSite('{"siteId":"77","disabled":true}'), '3505126')
  assert.equal(sdk.trackerSite('{bad json'), '3505126')
  assert.equal(sdk.trackerSite({ siteId: 'abc' }), '3505126')
})

// ── view and feedView (7.2, 7.3) ─────────────────────────────────────────────

test('view: once per load, when the first card is drawn', async () => {
  const { s, r, sink } = await loaded()
  s.cardDrawn(r.listings[0])
  s.cardDrawn(r.listings[1])
  s.reportVisibility(r.listings[2], 0.2, 0)
  assert.deepEqual(sink.named('view'), [{ event: 'view', attributes: { surface: 'app', code: 'examplepub', release: sdk.SDK_VERSION } }])
})

test('feedView: nothing seen, nothing sent', async () => {
  const { s, sink } = await loaded()
  s.finish()
  assert.equal(sink.named('feedView').length, 0)
})

test('feedView: sent once, with pf_f* and the clicks, after a viewable card', async () => {
  const { s, r, sink } = await loaded()
  s.reportVisibility(r.listings[0], 0.6, 1000)
  assert.equal(s.reportVisibility(r.listings[0], 0.6, 1999), false)
  assert.equal(s.reportVisibility(r.listings[0], 0.6, 2000), true)
  s.tap(r.listings[0])
  s.tap(r.listings[1])
  s.setForeground(false)
  s.finish()
  const fv = sink.named('feedView')
  assert.equal(fv.length, 1)
  assert.deepEqual(fv[0].attributes, { code: 'examplepub', release: sdk.SDK_VERSION, pf_fx: 'base', pf_fr: 'control', pf_fv: 'r1', pf_fc: 'examplepub', pf_fk: '2', pf_fo: '1' })
})

test('feedView: slice readers send their pub as pf_fc and no empty pf_fv', async () => {
  const routes = { [MANIFEST]: body({ slices: SLICES }), [`${BASE}/slices/s-d4-avif`]: body(feedFile([40])) }
  const { s, r, sink } = await loaded({ SLICES: true }, routes)
  s.cardViewable(r.listings[0])
  s.finish()
  const a = sink.named('feedView')[0].attributes
  assert.equal(a.pf_fx, 'slices')
  assert.equal(a.pf_fr, 's-d4')
  assert.equal(a.pf_fc, 'examplepub')
  assert.equal('pf_fv' in a, false)
})

test('feedView: car cards count under pf_c*, with the read result, extras in pf_cx, and their clicks are not feed clicks', async () => {
  const carFile = (p, n) => feedFile(Array.from({ length: n }, (_, i) => `${p}${i}`), {}, Object.fromEntries(Array.from({ length: n }, (_, i) => [`${p}${i}`, { url: 'https://www.lotlinx.com/?car=1', dataSourceId: '31' }])))
  const routes = {
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: ['examplecars-tx-a', 'examplecars-tx-b', 'examplecars-tx-c', 'examplecars-tx-d', 'examplecars-tx-e'] }),
    [`${BASE}/vehicles/${LANE}/s/examplecars-tx-d.json`]: body(carFile('c', 2)),
    [`${BASE}/vehicles/${LANE}/s/examplecars-tx-e.json`]: body(carFile('e', 1)),
    [`${BASE}/vehicles/${LANE}/s/examplecars-tx-a.json`]: body(carFile('a', 1)),
  }
  const { s, r, sink, o } = await loaded({ LOCAL_CAR_LANES: [{ lane: LANE, percent: 50 }] }, routes, {}, { geo: { state: 'TX' } })
  const cars = r.listings.filter((l) => l.id.startsWith('c'))
  s.cardViewable(r.listings[0])
  s.cardViewable(cars[0])
  s.cardViewable(cars[0])
  s.cardViewable(cars[1])
  s.tap(cars[0])
  const extra = await s.load.moreCars()
  s.remember(extra[0])
  s.cardViewable(extra[0])
  s.tap(extra[0].id)
  s.finish()
  const a = sink.named('feedView')[0].attributes
  assert.equal(a.pf_fk, '0')
  assert.equal(a.pf_cf, 'examplecars-tx-d')
  assert.equal(a.pf_cs, '2')
  assert.equal(a.pf_ck, '1')
  assert.equal(a.pf_co, '1')
  assert.equal(a.pf_cr, 'ok')
  assert.equal(a.pf_cx, 'examplecars-tx-e:1:1:1')
  // Both car slices moved the reader on once each (one count per lane and state).
  await new Promise((resolve) => setImmediate(resolve))
  assert.equal(o.storage.items.get('_sw_slice_step:examplecars:tx'), '2')
  assert.equal(sink.named('clickLotlinx').length, 2)
})

test('feedView: pf_cr is sent even when no car card was drawn', async () => {
  const { s, sink } = await loaded({ LOCAL_CAR_LANES: [{ lane: LANE, percent: 10 }] }, {}, {}, { geo: { state: 'TX' } })
  s.finish()
  assert.deepEqual(sink.named('feedView')[0].attributes, { code: 'examplepub', release: sdk.SDK_VERSION, pf_cr: 'm404' })
})

test('exposure: counts cap at 9999 and at most 4 extra files', () => {
  const e = new sdk.FeedExposure(null, FEED)
  e.noteFeedSeen()
  for (let i = 0; i < 10050; i++) e.noteFeedClick(true)
  for (const f of ['f0', 'f1', 'f2', 'f3', 'f4', 'f5']) {
    e.noteLocalDrawn('local', f)
    e.noteLocalSeen('local', f, 'x')
  }
  const a = e.attributes()
  assert.equal(a.pf_fk, '9999')
  assert.equal(a.pf_fx, 'base')
  assert.equal(a.pf_fc, 'examplepub')
  assert.equal(a.pf_lf, 'f0')
  assert.equal(a.pf_lx.split(',').length, 4)
})

// ── Viewable (section 6) ─────────────────────────────────────────────────────

test('viewable: 50% for one continuous second, once per card, timers stop in the background', () => {
  const v = new sdk.ViewabilityTracker()
  assert.equal(v.report('a', 0.49, 0), false)
  assert.equal(v.report('a', 0.5, 100), false)
  assert.equal(v.pending(), true)
  assert.equal(v.report('a', 0.4, 600), false) // dropped below: the second starts again
  assert.equal(v.report('a', 0.9, 700), false)
  assert.deepEqual(v.tick(1699), [])
  assert.deepEqual(v.tick(1700), ['a'])
  assert.equal(v.report('a', 1, 5000), false) // once per card
  assert.equal(v.isViewable('a'), true)
  v.report('b', 1, 0)
  v.setForeground(false)
  assert.equal(v.report('b', 1, 2000), false)
  assert.deepEqual(v.tick(3000), [])
  v.setForeground(true)
  assert.equal(v.report('b', 1, 3000), false)
  assert.equal(v.report('b', 1, 4000), true)
  v.reset()
  assert.equal(v.isViewable('a'), false)
  assert.equal(sdk.visibleShare(100, 100, 100, 50), 0.5)
  assert.equal(sdk.visibleShare(0, 100, 10, 10), 0)
  assert.equal(sdk.visibleShare(100, 100, 200, -5), 0)
})

test('viewable: the session ticks cards that stopped moving, and background sends feedView', async () => {
  const { s, r, sink } = await loaded()
  s.reportVisibility(r.listings[1], 1, 0)
  assert.deepEqual(s.tick(500), [])
  assert.deepEqual(s.tick(1000), ['2'])
  s.setForeground(false)
  s.setForeground(false)
  assert.equal(sink.named('feedView').length, 1)
  assert.equal(s.reportVisibility('unknown-id', 1, 0), false)
})

// ── Failures (section 9) ─────────────────────────────────────────────────────

test('failures: clientFailure shape; empty attributes left out; at most 3 per code and 20 in all', () => {
  const sink = eventList()
  const rep = new sdk.FailureReporter(sink, 'examplepub', 'rn')
  rep.report({ code: 'a.b', component: 'feed', severity: 'warn', message: 'm', context: { z: 1, a: '', n: null }, httpStatus: 503 })
  assert.deepEqual(sink.events[0], {
    event: 'clientFailure',
    action: 'a.b',
    label: 'feed',
    attributes: { code: 'examplepub', client: 'rn', clientVersion: sdk.SDK_VERSION, severity: 'warn', msg: 'm', httpStatus: '503', 'ctx.z': '1' },
  })
  for (let i = 0; i < 5; i++) rep.report({ code: 'a.b', component: 'feed', severity: 'warn', message: 'm' })
  assert.equal(sink.failures('a.b').length, 3)
  for (let i = 0; i < 40; i++) rep.report({ code: `c${i}`, component: 'feed', severity: 'warn', message: 'm' })
  assert.equal(sink.events.length, 20)
})

test('failures: a sink that throws never reaches the caller; no sink is fine', () => {
  const rep = new sdk.FailureReporter(() => { throw new Error('x') }, 'examplepub')
  rep.report({ code: 'a', component: 'b', severity: 'warn', message: 'm' })
  new sdk.FailureReporter(null, 'examplepub').report({ code: 'a', component: 'b', severity: 'warn', message: 'm' })
  assert.equal(sdk.errorName(new TypeError('x')), 'TypeError')
  assert.equal(sdk.errorName('text'), 'string')
})

test('session: a sink that throws never breaks a tap or a view', async () => {
  const sink = () => { throw new Error('x') }
  const { s, r } = await loaded({}, {}, { sink })
  assert.match(s.tap(r.listings[0]), /^https:\/\/sellwild\.com\/product\/1/)
  s.cardDrawn(r.listings[0])
  s.cardViewable(r.listings[0])
  s.finish()
})

test('session: events off in config send nothing on the default queue', async () => {
  const pushed = []
  const orig = sdk.eventQueue.push
  sdk.eventQueue.push = (e) => pushed.push(e)
  try {
    const r = await sdk.loadSellwildFeed(config({}, { eventsEnabled: false }), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage: testStorage(), delay: async () => {} })
    r.session.cardDrawn(r.listings[0])
    r.session.tap(r.listings[0])
    assert.equal(pushed.length, 0)
    const on = await sdk.loadSellwildFeed(config(), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage: testStorage(), delay: async () => {} })
    on.session.cardDrawn(on.listings[0])
    assert.equal(pushed.length, 1)
  } finally {
    sdk.eventQueue.push = orig
  }
})
