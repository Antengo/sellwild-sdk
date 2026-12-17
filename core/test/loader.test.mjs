// The feed loader (spec sections 2, 3, 4, 8, 9): the primary feed and its
// retry, slices and every fallback reason, local cars, sports, mixing, and
// storage failures. Network, storage, time and randomness are fakes.

import { test } from 'node:test'
import assert from 'node:assert/strict'
import { sdk, FEED, UID, body, http, network, timeout, feedFile, scriptedFetcher, testStorage, eventList, config, options, ids } from './helpers.mjs'

const BASE = 'https://cache.sellwild.com'
const MANIFEST = `${BASE}/slices/pubs/examplepub.json`
const SLICES = ['s-a1', 's-b2', 's-c3', 's-d4', 's-e5']
const slice = (id) => `${BASE}/slices/${id}-avif`

const withUid = (o) => { o.storage.items.set('_sw_uid', UID); return o }

// ── Primary feed (section 8) ─────────────────────────────────────────────────

test('primary feed: listings, feed config and the base tag', async () => {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2, 3], { rv: 'r7' })) })
  const r = await sdk.loadSellwildFeed(config(), options(f))
  assert.equal(r.ok, true)
  assert.deepEqual(ids(r.listings), ['1', '2', '3'])
  assert.deepEqual(r.session.load.tag, { swx: 'base', swr: 'control', swv: 'r7', swc: '' })
  assert.equal(r.session.load.config.rv, 'r7')
  assert.equal(f.calls.length, 1)
  assert.equal(f.calls[0].noCache, false)
  assert.equal(f.calls[0].timeoutMs, sdk.PRIMARY_TIMEOUT_MS)
})

test('primary feed: no listingsUrl reads the general feed', async () => {
  const f = scriptedFetcher({ [sdk.DEFAULT_LISTINGS_URL]: body(feedFile([1])) })
  const r = await sdk.loadSellwildFeed(config({}, { listingsUrl: undefined }), options(f))
  assert.equal(r.ok, true)
  assert.deepEqual(f.urls(), [sdk.DEFAULT_LISTINGS_URL])
})

for (const [name, first] of [['a 503', http(503)], ['no answer', network()], ['a timeout', timeout()], ['a body that is not JSON', body('<html>')]]) {
  test(`primary feed: ${name} is retried once after 1000 ms, skipping caches`, async () => {
    const f = scriptedFetcher({ [FEED]: [first, body(feedFile([9]))] })
    const o = options(f)
    const r = await sdk.loadSellwildFeed(config(), o)
    assert.equal(r.ok, true)
    assert.deepEqual(ids(r.listings), ['9'])
    assert.deepEqual(o.delays, [1000])
    assert.deepEqual(f.calls.map((c) => c.noCache), [false, true])
  })
}

test('primary feed: a 404 is not retried and fails the load', async () => {
  const f = scriptedFetcher({ [FEED]: http(404) })
  const o = options(f)
  const r = await sdk.loadSellwildFeed(config(), o)
  assert.equal(r.ok, false)
  assert.equal(r.status, 404)
  assert.match(r.error, /HTTP 404/)
  assert.equal(f.calls.length, 1)
  assert.deepEqual(o.delays, [])
})

test('primary feed: two misses fail the load with why', async () => {
  for (const [miss, why] of [[http(502), /HTTP 502/], [network(), /No answer/], [timeout(), /Timed out/], [body('{bad'), /not JSON/]]) {
    const f = scriptedFetcher({ [FEED]: miss })
    const r = await sdk.loadSellwildFeed(config(), options(f))
    assert.equal(r.ok, false)
    assert.match(r.error, why)
    assert.equal(f.calls.length, 2)
  }
})

test('primary feed: a fetcher that throws or rejects reads as no answer', async () => {
  const throwing = () => { throw new Error('boom') }
  const r1 = await sdk.loadSellwildFeed(config(), options(throwing))
  assert.equal(r1.ok, false)
  const rejecting = async () => { throw new Error('boom') }
  const r2 = await sdk.loadSellwildFeed(config(), options(rejecting))
  assert.equal(r2.ok, false)
  assert.match(r2.error, /No answer/)
})

test('primary feed: never throws, even on a broken config', async () => {
  const r = await sdk.loadSellwildFeed(null, options(scriptedFetcher({})))
  assert.equal(r.ok, false)
})

// ── Slices (section 2) ───────────────────────────────────────────────────────

const slicesRemote = (extra = {}) => ({ SLICES: true, ...extra })

test('slices: the reader\'s slice replaces the feed, tagged with its id, the manifest rv and the pub', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2])),
    [MANIFEST]: body({ v: 2, rv: 'r12', slices: SLICES }),
    [slice('s-d4')]: body(feedFile([40, 41], { rv: 'file-rv' })),
  })
  const o = withUid(options(f))
  const r = await sdk.loadSellwildFeed(config(slicesRemote()), o)
  assert.deepEqual(ids(r.listings), ['40', '41'])
  assert.deepEqual(r.session.load.tag, { swx: 'slices', swr: 's-d4', swv: 'r12', swc: 'examplepub' })
  assert.equal(r.session.load.sliceOf(r.listings[0]), 's-d4')
  assert.equal(o.sink.failures().length, 0)
  assert.ok(f.calls.filter((c) => c.url !== FEED).every((c) => c.timeoutMs === 1500))
})

test('slices: no manifest rv uses the first slice file\'s rv; a webp feed reads webp slices', async () => {
  const webp = 'https://cache.sellwild.com/listings-img-data-sm-examplepub'
  const f = scriptedFetcher({
    [webp]: body(feedFile([1])),
    [MANIFEST]: body({ slices: SLICES }),
    [`${BASE}/slices/s-d4`]: body(feedFile([40], { rv: 'file-rv' })),
  })
  const r = await sdk.loadSellwildFeed(config(slicesRemote(), { listingsUrl: webp }), withUid(options(f)))
  assert.equal(r.session.load.tag.swv, 'file-rv')
  assert.deepEqual(ids(r.listings), ['40'])
})

test('slices: SLICE_COUNT joins slices in pick order, dropping repeats; a missing extra is left out, unreported', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1])),
    [MANIFEST]: body({ slices: SLICES }),
    [slice('s-d4')]: body(feedFile([40, 41])),
    [slice('s-e5')]: body(feedFile([41, 50])),
    [slice('s-a1')]: http(500),
  })
  const o = withUid(options(f))
  const r = await sdk.loadSellwildFeed(config(slicesRemote({ SLICE_COUNT: 3 })), o)
  assert.deepEqual(ids(r.listings), ['40', '41', '50'])
  assert.equal(r.session.load.sliceOf(r.listings[2]), 's-e5')
  assert.equal(r.session.load.tag.swr, 's-d4')
  assert.equal(o.sink.failures().length, 0)
})

test('slices: the stored step moves the pick on', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1])),
    [MANIFEST]: body({ slices: SLICES }),
    [slice('s-e5')]: body(feedFile([50])),
  })
  const o = withUid(options(f))
  o.storage.items.set('_sw_slice_step:slices:examplepub', '1')
  const r = await sdk.loadSellwildFeed(config(slicesRemote()), o)
  assert.equal(r.session.load.tag.swr, 's-e5')
})

const fallbackCases = [
  ['no-code', { partnerCode: 'bad code!' }, {}, ''],
  ['manifest', {}, { [MANIFEST]: http(404) }, 'examplepub.json'],
  ['manifest', {}, { [MANIFEST]: network() }, 'examplepub.json'],
  ['manifest', {}, { [MANIFEST]: body('not json') }, 'examplepub.json'],
  ['timeout', {}, { [MANIFEST]: timeout() }, 'examplepub.json'],
  ['no-slices', {}, { [MANIFEST]: body({ slices: ['BAD', 7] }) }, 'examplepub.json'],
  ['fetch', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: http(404) }, 's-d4-avif'],
  ['fetch', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body('{') }, 's-d4-avif'],
  ['timeout', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: timeout() }, 's-d4-avif'],
  ['empty', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body({ result: { rs: [] } }) }, 's-d4-avif'],
  ['empty', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body({ nope: 1 }) }, 's-d4-avif'],
]

for (const [reason, cfg, routes, file] of fallbackCases) {
  test(`slices fallback: ${reason} (${file || 'no file'}) shows the feed, tagged fallback, and reports feed.slice.missing`, async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), ...routes })
    const o = withUid(options(f))
    const r = await sdk.loadSellwildFeed(config(slicesRemote(), cfg), o)
    assert.deepEqual(ids(r.listings), ['1', '2'])
    const tag = r.session.load.tag
    assert.equal(tag.swx, 'slices')
    assert.equal(tag.swr, 'fallback')
    assert.equal(tag.swv, '')
    assert.equal(tag.swc, reason === 'no-code' ? '' : 'examplepub')
    const [failure, ...more] = o.sink.failures('feed.slice.missing')
    assert.equal(more.length, 0)
    assert.equal(failure.label, 'feed')
    assert.equal(failure.attributes['ctx.reason'], reason)
    assert.equal(failure.attributes.severity, 'warn')
    assert.equal(failure.attributes.client, 'rn')
    if (reason !== 'no-code') assert.equal(failure.attributes['ctx.file'], file)
  })
}

test('slices fallback: a miss carries how long the request waited', async () => {
  let t = 1000
  const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: () => { t += 1500; return timeout() } })
  const o = withUid(options(f, { now: () => t }))
  await sdk.loadSellwildFeed(config(slicesRemote()), o)
  assert.equal(o.sink.failures('feed.slice.missing')[0].attributes['ctx.ms'], '1500')
})

test('slices: off unless SLICES is on', async () => {
  for (const value of [undefined, false, 'off', 0]) {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1])) })
    const r = await sdk.loadSellwildFeed(config({ SLICES: value }), options(f))
    assert.equal(r.session.load.tag.swx, 'base')
    assert.deepEqual(f.urls(), [FEED])
  }
})

// ── Steps and storage (words 4, section 9) ───────────────────────────────────

test('steps: a slice moves the reader on once, the first time one of its cards is viewable', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1])),
    [MANIFEST]: body({ slices: SLICES }),
    [slice('s-d4')]: body(feedFile([40, 41])),
  })
  const o = withUid(options(f))
  const r = await sdk.loadSellwildFeed(config(slicesRemote()), o)
  r.session.cardViewable(r.listings[0])
  r.session.cardViewable(r.listings[1])
  await new Promise((resolve) => setImmediate(resolve))
  assert.equal(o.storage.items.get('_sw_slice_step:slices:examplepub'), '1')
})

test('steps: the count wraps at 1e9', async () => {
  const storage = testStorage({ '_sw_slice_step:k': '999999999' })
  const steps = new sdk.SliceSteps(storage, new sdk.FailureReporter(eventList(), 'examplepub'))
  const [picked] = await steps.pickSlices('k', ['s-a1', 's-b2'], UID, 1, () => 0)
  await steps.noteSeen(picked)
  assert.equal(storage.items.get('_sw_slice_step:k'), '0')
})

test('steps: only a picked slice moves the reader on', async () => {
  const storage = testStorage()
  const steps = new sdk.SliceSteps(storage, new sdk.FailureReporter(eventList(), 'examplepub'))
  await steps.pickSlices('k', SLICES, UID, 1, () => 0)
  await steps.noteSeen('s-a1')
  assert.equal(storage.items.size, 0)
})

test('steps: a bad stored step reads as 0', async () => {
  for (const v of ['-3', '1.5', 'x', '']) {
    const steps = new sdk.SliceSteps(testStorage({ '_sw_slice_step:k': v }), new sdk.FailureReporter(eventList(), 'examplepub'))
    assert.equal(await steps.readStep('k'), 0)
  }
})

test('steps: no reader id starts at random and keeps no place', async () => {
  const storage = testStorage()
  const steps = new sdk.SliceSteps(storage, new sdk.FailureReporter(eventList(), 'examplepub'))
  assert.deepEqual(await steps.pickSlices('k', SLICES, null, 1, () => 0.5), ['s-c3'])
  await steps.noteSeen('s-c3')
  assert.equal(storage.items.size, 0)
  assert.equal(await steps.pickNumberedFile('k', 100, '', () => 'tx-1', () => 0.5), 51)
})

for (const async of [false, true]) {
  test(`storage: a ${async ? 'rejecting' : 'throwing'} read is reported and reads as 0; a failing write is reported`, async () => {
    const sink = eventList()
    const reporter = new sdk.FailureReporter(sink, 'examplepub')
    const bad = new sdk.SliceSteps(testStorage({}, { failRead: true, async }), reporter)
    assert.deepEqual(await bad.pickSlices('k', SLICES, UID, 1, () => 0), ['s-d4'])
    const read = sink.failures('storage.read.exception')
    assert.equal(read.length, 1)
    assert.equal(read[0].label, 'storage')
    assert.equal(read[0].attributes['ctx.op'], 'slice_step')
    assert.equal(read[0].attributes['ctx.error'], 'TypeError')

    const noWrite = new sdk.SliceSteps(testStorage({}, { failWrite: true, async }), reporter)
    await noWrite.pickSlices('k', SLICES, UID, 1, () => 0)
    await noWrite.noteSeen('s-d4')
    const write = sink.failures('storage.write.exception')
    assert.equal(write.length, 1)
    assert.equal(write[0].attributes['ctx.error'], 'RangeError')
  })
}

test('storage: a feed load with broken storage still loads, and says so', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1])),
    [MANIFEST]: body({ slices: SLICES }),
    [slice('s-d4')]: body(feedFile([40])),
  })
  const o = options(f, { storage: testStorage({}, { failRead: true, failWrite: true }) })
  const r = await sdk.loadSellwildFeed(config(slicesRemote()), o)
  assert.equal(r.ok, true)
  assert.match(r.uid, /^[0-9a-f-]{36}$/)
  assert.ok(o.sink.failures('storage.read.exception').length >= 1)
})

// ── Local cars (section 3) ───────────────────────────────────────────────────

const LANE = 'examplecars'
const CAR_MANIFEST = `${BASE}/vehicles/${LANE}/states/tx.json`
const CAR_SLICES = ['examplecars-tx-a', 'examplecars-tx-b', 'examplecars-tx-c', 'examplecars-tx-d', 'examplecars-tx-e']
const carSlice = (id) => `${BASE}/vehicles/${LANE}/s/${id}.json`
const carsRemote = (percent = 50) => ({ LOCAL_CAR_LANES: [{ lane: LANE, percent }] })
const carFile = (prefix, n) => feedFile(Array.from({ length: n }, (_, i) => `${prefix}${i}`), {}, Object.fromEntries(Array.from({ length: n }, (_, i) => [`${prefix}${i}`, { locationText: 'Austin, TX' }])))

test('cars: the reader\'s car slice goes in at every Nth place, never replacing a feed listing', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2, 3, 4])),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'TX', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 3)),
  })
  const o = withUid(options(f))
  const r = await sdk.loadSellwildFeed(config(carsRemote(50), { geo: { state: 'tx' } }), o)
  assert.deepEqual(ids(r.listings), ['1', 'c0', '2', 'c1', '3', 'c2', '4'])
  const load = r.session.load
  assert.deepEqual(load.localTagOf(r.listings[1]), { kind: 'cars', file: 'examplecars-tx-d' })
  assert.equal(load.localTagOf(r.listings[0]), null)
  assert.deepEqual(load.sliceReads, { cars: 'ok' })
  assert.equal(load.state, 'TX')
  assert.ok(f.calls.filter((c) => c.url.includes('/vehicles/')).every((c) => c.timeoutMs === 1000))
  assert.deepEqual(r.session.look(r.listings[1]), { carLook: true, place: 'Austin, TX' })
  assert.deepEqual(r.session.look(r.listings[0]), { carLook: false, place: null })
})

test('cars: the state comes from the feed\'s CloudFront region header when the host has none', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2]), { 'cloudfront-viewer-country-region': 'TX' }),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
  })
  const r = await sdk.loadSellwildFeed(config(carsRemote(50)), withUid(options(f)))
  assert.deepEqual(ids(r.listings), ['1', 'c0', '2'])
})

test('cars: the host\'s geoState wins', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2]), { 'cloudfront-viewer-country-region': 'OR' }),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
  })
  const r = await sdk.loadSellwildFeed(config(carsRemote(50)), withUid(options(f, { geoState: async () => 'TX' })))
  assert.deepEqual(ids(r.listings), ['1', 'c0', '2'])
})

test('cars: no state, no cars', async () => {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])) })
  const r = await sdk.loadSellwildFeed(config(carsRemote(50)), withUid(options(f)))
  assert.deepEqual(ids(r.listings), ['1', '2'])
  assert.deepEqual(f.urls(), [FEED])
})

const carFallbacks = [
  ['m404', { [CAR_MANIFEST]: http(404) }, null],
  ['m404', { [CAR_MANIFEST]: http(403) }, null],
  ['m5xx', { [CAR_MANIFEST]: http(503) }, 'localized.slice.http'],
  ['m4xx', { [CAR_MANIFEST]: http(410) }, 'localized.slice.http'],
  ['mnet', { [CAR_MANIFEST]: network() }, null],
  ['mto', { [CAR_MANIFEST]: timeout() }, null],
  ['mbad', { [CAR_MANIFEST]: body('<xml/>') }, 'localized.slice.parse'],
  ['mnone', { [CAR_MANIFEST]: body({ v: 1, lane: 'other', state: 'tx', slices: CAR_SLICES }) }, null],
  ['s404', { [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }) }, null],
  ['sto', { [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }), [carSlice('examplecars-tx-d')]: timeout() }, null],
  ['sbad', { [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }), [carSlice('examplecars-tx-d')]: body('nope') }, 'localized.slice.parse'],
  ['sempty', { [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }), [carSlice('examplecars-tx-d')]: body({ result: { rs: [] } }) }, null],
]

for (const [why, routes, failure] of carFallbacks) {
  test(`cars fallback: ${why} reads this hour's numbered file${failure ? ` and reports ${failure}` : ''}`, async () => {
    const o = withUid(options(null))
    const n = sdk.rotationSlice(80, UID, o.now())
    const numbered = `${BASE}/vehicles/${LANE}/vehicles-img-data-sm-tx-${n}.json`
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), ...routes, [numbered]: body(carFile('n', 1)) })
    o.fetcher = f
    const r = await sdk.loadSellwildFeed(config(carsRemote(50), { geo: { state: 'TX' } }), o)
    assert.deepEqual(ids(r.listings), ['1', 'n0', '2'])
    assert.deepEqual(r.session.load.localTagOf(r.listings[1]), { kind: 'cars', file: `examplecars-tx-${n}` })
    assert.deepEqual(r.session.load.sliceReads, { cars: why })
    const reported = o.sink.failures().filter((e) => e.action.startsWith('localized.'))
    if (failure) {
      assert.equal(reported.length, 1)
      assert.equal(reported[0].action, failure)
      assert.equal(reported[0].attributes['ctx.kind'], 'cars')
      if (failure === 'localized.slice.http') assert.ok(reported[0].attributes.httpStatus)
    } else {
      assert.equal(reported.length, 0)
    }
  })
}

test('cars fallback: a numbered file that fails too leaves the feed as it was', async () => {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [CAR_MANIFEST]: http(404) })
  const r = await sdk.loadSellwildFeed(config(carsRemote(50), { geo: { state: 'TX' } }), withUid(options(f)))
  assert.deepEqual(ids(r.listings), ['1', '2'])
})

test('cars: a car already in the feed is not shown twice', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile(['c0', 2, 3])),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 2)),
  })
  const r = await sdk.loadSellwildFeed(config(carsRemote(50), { geo: { state: 'TX' } }), withUid(options(f)))
  assert.deepEqual(ids(r.listings), ['c0', 'c1', '2', '3'])
  assert.equal(new Set(ids(r.listings)).size, r.listings.length)
})

test('cars: moreCars fetches the next 2 slices once, tagged with their own ids', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2])),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
    [carSlice('examplecars-tx-e')]: body(carFile('e', 1)),
    [carSlice('examplecars-tx-a')]: body(carFile('a', 1)),
  })
  const r = await sdk.loadSellwildFeed(config(carsRemote(50), { geo: { state: 'TX' } }), withUid(options(f)))
  const before = f.calls.length
  const more = await r.session.load.moreCars()
  await r.session.load.moreCars()
  assert.deepEqual(ids(more), ['e0', 'a0'])
  assert.equal(f.calls.length - before, 2)
  assert.deepEqual(r.session.load.localTagOf(more[0]), { kind: 'cars', file: 'examplecars-tx-e' })
  assert.equal(f.urls().filter((u) => u === CAR_MANIFEST).length, 1)
})

test('cars: with no manifest, moreCars reads the 2 numbered files after this hour\'s', async () => {
  const o = withUid(options(null))
  const n = sdk.rotationSlice(80, UID, o.now())
  const [n1, n2] = sdk.nextSlices(n, 80, 2)
  const file = (k) => `${BASE}/vehicles/${LANE}/vehicles-img-data-sm-tx-${k}.json`
  o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1])), [file(n)]: body(carFile('n', 1)), [file(n1)]: body(carFile('x', 1)), [file(n2)]: http(404) })
  const r = await sdk.loadSellwildFeed(config(carsRemote(100), { geo: { state: 'TX' } }), o)
  const more = await r.session.load.moreCars()
  assert.deepEqual(ids(more), ['x0'])
  assert.deepEqual(r.session.load.localTagOf(more[0]), { kind: 'cars', file: `examplecars-tx-${n1}` })
})

test('cars: a step store that throws on read is reported, and the car slice still shows', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2])),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
  })
  const o = withUid(options(f))
  o.storage = testStorage({ _sw_uid: UID }, {})
  const original = o.storage.getItem
  o.storage.getItem = (key) => (key.startsWith('_sw_slice_step:') ? (() => { throw new Error('x') })() : original.call(o.storage, key))
  const r = await sdk.loadSellwildFeed(config(carsRemote(50), { geo: { state: 'TX' } }), o)
  assert.deepEqual(ids(r.listings), ['1', 'c0', '2'])
  assert.equal(o.sink.failures('storage.read.exception').length, 1)
})

test('cars: a lane setting that is not on adds nothing', async () => {
  for (const value of [[], 'not json', [{ lane: 'Bad Lane', percent: 10 }], [{ lane: LANE, percent: 0 }]]) {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1])) })
    const r = await sdk.loadSellwildFeed(config({ LOCAL_CAR_LANES: value }, { geo: { state: 'TX' } }), options(f))
    assert.equal(r.session.load.hasCarLanes, false)
    assert.deepEqual(f.urls(), [FEED])
  }
})

// ── Sports (section 4) ───────────────────────────────────────────────────────

const SPORTS_BASE = 'https://cache.sellwild.com/'
const sportsRemote = (extra = {}) => ({ LOCALIZED_LISTINGS: { baseUrl: SPORTS_BASE, urlTemplate: 'sports-img-data-sm-{state}.json', frequency: 50, ...extra } })
const SPORTS_MANIFEST = `${SPORTS_BASE}sports-slices/states/tx.json`
const sportsSlice = (id) => `${SPORTS_BASE}sports-slices/s/${id}.json`

test('sports: the reader\'s sports slice is shuffled in, every Nth, nothing replaced', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2, 3])),
    [SPORTS_MANIFEST]: body({ v: 1, lane: 'sports', state: 'TX', slices: ['sports-tx-1', 'sports-tx-2', 'sports-tx-3', 'sports-tx-4', 'sports-tx-5'] }),
    [sportsSlice('sports-tx-4')]: body(feedFile(['s0', 's1'])),
  })
  const r = await sdk.loadSellwildFeed(config(sportsRemote(), { geo: { state: 'TX' } }), withUid(options(f)))
  // rng 0 shuffles [s0, s1] to [s1, s0].
  assert.deepEqual(ids(r.listings), ['1', 's1', '2', 's0', '3'])
  assert.deepEqual(r.session.load.localTagOf(r.listings[1]), { kind: 'local', file: 'sports-tx-4' })
  assert.deepEqual(r.session.load.sliceReads, { local: 'ok' })
})

test('sports fallback: the numbered file at the reader\'s place, then the state file', async () => {
  const o = withUid(options(null))
  const n = 1 + (sdk.sliceStart(100, UID) % 100)
  const numbered = `${SPORTS_BASE}sports-img-data-sm-tx-${n}.json`
  o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [numbered]: body(feedFile(['s0'])) })
  const r = await sdk.loadSellwildFeed(config(sportsRemote(), { geo: { state: 'TX' } }), o)
  assert.deepEqual(ids(r.listings), ['1', 's0', '2'])
  assert.deepEqual(r.session.load.localTagOf(r.listings[1]), { kind: 'local', file: `tx-${n}` })
  assert.deepEqual(r.session.load.sliceReads, { local: 'm404' })

  const o2 = withUid(options(null))
  o2.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}sports-img-data-sm-tx.json`]: body(feedFile(['st'])) })
  const r2 = await sdk.loadSellwildFeed(config(sportsRemote(), { geo: { state: 'TX' } }), o2)
  assert.deepEqual(ids(r2.listings), ['1', 'st', '2'])
  assert.deepEqual(r2.session.load.localTagOf(r2.listings[1]), { kind: 'local', file: 'tx' })
})

test('sports: with slices set, the last fallback is this hour\'s numbered state file', async () => {
  const o = withUid(options(null))
  const n = sdk.rotationSlice(10, UID, o.now())
  o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}sports-img-data-sm-tx-${n}.json`]: body(feedFile(['h'])) })
  const r = await sdk.loadSellwildFeed(config(sportsRemote({ slices: 10 }), { geo: { state: 'TX' } }), o)
  assert.deepEqual(ids(r.listings), ['1', 'h', '2'])
  assert.deepEqual(r.session.load.localTagOf(r.listings[1]), { kind: 'local', file: `tx-${n}` })
})

test('sports: another localized template reads its state file only', async () => {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}other-{state}.json`.replace('{state}', 'tx')]: body(feedFile(['o'])) })
  const r = await sdk.loadSellwildFeed(config({ LOCALIZED_LISTINGS: JSON.stringify({ baseUrl: SPORTS_BASE, urlTemplate: 'other-{state}.json', frequency: 50 }) }, { geo: { state: 'TX' } }), withUid(options(f)))
  assert.deepEqual(ids(r.listings), ['1', 'o', '2'])
  assert.deepEqual(r.session.load.sliceReads, {})
})

test('sports and cars: sports go in first, then cars', async () => {
  const f = scriptedFetcher({
    [FEED]: body(feedFile([1, 2, 3, 4])),
    [`${SPORTS_BASE}sports-img-data-sm-tx.json`]: body(feedFile(['s'])),
    [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
    [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
  })
  const remote = { ...sportsRemote(), ...carsRemote(25) }
  const r = await sdk.loadSellwildFeed(config(remote, { geo: { state: 'TX' } }), withUid(options(f)))
  const sportsFirst = sdk.insertEveryNth(['1', '2', '3', '4'], ['s'], 2, (s) => s)
  assert.deepEqual(ids(r.listings), sdk.insertEveryNth(sportsFirst, ['c0'], 4, (s) => s))
})

test('sports: frequency 0 or no state reads nothing', async () => {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1])) })
  await sdk.loadSellwildFeed(config(sportsRemote({ frequency: 0 }), { geo: { state: 'TX' } }), options(f))
  await sdk.loadSellwildFeed(config(sportsRemote()), options(f))
  assert.deepEqual(f.urls(), [FEED, FEED])
})
