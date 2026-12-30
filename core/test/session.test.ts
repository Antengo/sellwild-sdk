// A loaded feed in use (spec sections 1 words, 5, 6, 7, 9): the reader id,
// tap URLs and click events, view and feedView with the pf_* fields, the
// viewable rule, and failures through logFailure.

import { describe, expect, it, vi } from 'vitest'
import type { SdkEvent, SellwildFeedOptions, SellwildListing } from '../src'
import { eventQueue } from '../src/event-queue'
import {
  sdk,
  FEED,
  UID,
  UUID_V4,
  body,
  config,
  feedFailures,
  feedFile,
  loadFailed,
  loadedOk,
  options,
  sameExtra,
  scriptedFetcher,
  testStorage,
  EXAMPLE_LINK_RULES,
  type TestOptions,
} from './support/feed'

const BASE = 'https://cache.sellwild.com'
const MANIFEST = `${BASE}/slices/pubs/examplepub.json`
const SLICES = ['s-a1', 's-b2', 's-c3', 's-d4', 's-e5']
const LANE = 'examplecars'
const CAR_MANIFEST = `${BASE}/vehicles/${LANE}/states/tx.json`

/** Remote config with the example link rules (spec 5). */
const RULES = { linkRules: EXAMPLE_LINK_RULES }

async function loaded (remote: Record<string, unknown> = RULES, routes: Record<string, ReturnType<typeof body>> = {}, extra: Partial<TestOptions> = {}, cfg: Record<string, unknown> = {}) {
  const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2, 3], { rv: 'r1' }, { 2: { url: 'https://other.example/item/2' }, 3: { dataSourceId: '31', remote_url: 'https://www.dealer.example/?ad=3' } })), ...routes })
  const o = options(f, { linkUid: true, ...extra })
  o.storage.items.set('_sw_uid', UID)
  const first = loadedOk(await sdk.loadSellwildFeed(config(remote, cfg), o))
  // The list a host shows in the end: the local listings are in.
  const r = { ...first, listings: (await first.mixed) ?? first.listings }
  return { r, o, s: r.session, sink: o.sink }
}

const quiet = () => Promise.resolve()

// ── Reader id (words 1) ──────────────────────────────────────────────────────

describe('reader id', () => {
  it('uid: a new reader gets a lower-case UUID v4, stored for good', async () => {
    const o = options(scriptedFetcher({ [FEED]: body(feedFile([1])) }))
    const r = loadedOk(await sdk.loadSellwildFeed(config(), o))
    expect(r.uid).toMatch(UUID_V4)
    expect(o.storage.items.get('_sw_uid')).toBe(r.uid)
    const again = loadedOk(await sdk.loadSellwildFeed(config(), { ...o }))
    expect(again.uid).toBe(r.uid)
  })

  it('uid: one stored upper-case is lower-cased on read and written back', async () => {
    const storage = testStorage({ _sw_uid: ' 2F1C6A0E-8F4B-4C3E-9D2A-1B7E5C9A3F10 ' }, { async: true })
    const o = options(scriptedFetcher({ [FEED]: body(feedFile([1])) }), { storage })
    const r = loadedOk(await sdk.loadSellwildFeed(config(), o))
    expect(r.uid).toBe(UID)
    expect(storage.items.get('_sw_uid')).toBe(UID)
  })

  it('uid: storage that fails gives an id for this run and reports it', async () => {
    const broken = testStorage({}, { failRead: true })
    const a = await sdk.readReaderId(broken)
    const b = await sdk.readReaderId(broken)
    expect(a).toBe(b)
    const [read] = feedFailures('storage.read.exception')
    expect(read.attributes['ctx.op']).toBe('uid')
    expect(read.attributes.errName).toBe('TypeError')

    const noWrite = testStorage({}, { failWrite: true, async: true })
    const c = await sdk.readReaderId(noWrite)
    expect(await sdk.readReaderId(noWrite)).toBe(c)
    // Two failed writes, one report: the gate folds a repeat within a minute.
    const write = feedFailures('storage.write.exception')
    expect(write.length).toBe(1)
    expect(write[0].attributes.errName).toBe('RangeError')
  })

  it('uid: two lists that load together share one read and get one id', async () => {
    for (const async of [false, true]) {
      const storage = testStorage({}, { async })
      const getItem = vi.spyOn(storage, 'getItem')
      const [a, b] = await Promise.all([sdk.readReaderId(storage), sdk.readReaderId(storage)])
      expect(a).toBe(b)
      expect(getItem).toHaveBeenCalledTimes(1)
      expect(storage.items.get('_sw_uid')).toBe(a)
    }
  })

  it('uid: two storages have two ids', async () => {
    const [a, b] = await Promise.all([sdk.readReaderId(testStorage()), sdk.readReaderId(testStorage())])
    expect(a).not.toBe(b)
  })

  it('uid: a read that failed is tried again by the next load, and the stored id wins over the one made meanwhile', async () => {
    const storage = testStorage({ _sw_uid: UID }, { async: true })
    const real = storage.getItem.bind(storage)
    vi.spyOn(storage, 'getItem').mockImplementationOnce(() => Promise.reject(new TypeError('not ready'))).mockImplementation(real)
    const [a, b] = await Promise.all([sdk.readReaderId(storage), sdk.readReaderId(storage)])
    expect(a).toBe(b)
    expect(a).not.toBe(UID)
    expect(storage.items.get('_sw_uid')).toBe(UID)
    expect(await sdk.readReaderId(storage)).toBe(UID)
    expect(feedFailures('storage.read.exception')).toHaveLength(1)
  })

  it('uid: no storage keeps one id for the run', async () => {
    const a = await sdk.readReaderId(null, () => 'made-once')
    expect(await sdk.readReaderId(undefined, () => 'made-twice')).toBe(a)
    expect(a).toMatch(/^made-once$|^[0-9a-f-]{36}$/)
  })

  it('uid: the default sink puts the reader id on every queued event', async () => {
    eventQueue.setEnabled(false)
    const storage = testStorage({ _sw_uid: UID })
    const r = await sdk.loadSellwildFeed(config(), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage, delay: quiet })
    expect(r.ok).toBe(true)
    expect(sdk.eventQueue.getUid()).toBe(UID)
  })

  it('uid: newUid and normalizeUid', () => {
    for (let i = 0; i < 20; i++) expect(sdk.newUid()).toMatch(UUID_V4)
    expect(sdk.normalizeUid('  AB  ')).toBe('ab')
    expect(sdk.normalizeUid('   ')).toBeNull()
    expect(sdk.normalizeUid(7)).toBeNull()
  })
})

// ── Links (section 5) and clicks (7.1) ───────────────────────────────────────

describe('taps and links', () => {
  const linkOf = async (linkUid: SellwildFeedOptions['linkUid']) => {
    const { r, s } = await loaded(RULES, {}, { linkUid })
    // The events and slices keep the id either way.
    expect(r.uid).toBe(UID)
    return s.tap(r.listings[0])
  }

  it('the reader id is on a link only when the host says it may be', async () => {
    for (const yes of [true, () => true, () => Promise.resolve(true)]) expect(await linkOf(yes)).toContain(`&sw_wuid=${UID}`)
    for (const no of [undefined, false, () => false, () => Promise.resolve(false)]) expect(await linkOf(no)).not.toContain('sw_wuid')
  })

  it('a linkUid callback that throws is reported, and links go without the id', async () => {
    expect(await linkOf(() => Promise.reject(new Error('no bridge')))).not.toContain('sw_wuid')
    const [failure, ...more] = feedFailures()
    expect(failure).toMatchObject({ action: 'feed.load.exception', attributes: { severity: 'warn', 'ctx.step': 'linkUid' } })
    expect(more).toEqual([])
  })

  it('tap: a feed listing with no link opens the product page with sw= and sw_wuid, and sends click', async () => {
    const { s, r, sink } = await loaded()
    const url = s.tap(r.listings[0])
    expect(url).toBe(`https://sellwild.com/product/1?p=examplepub&utm_source=examplepub&sw=${sdk.feedTag('base', 'control', 'r1')}&sw_wuid=${UID}`)
    const [click] = sink.named('click')
    expect(click).toEqual({
      event: 'click',
      label: '1',
      attributes: { target: 'listing', widgetType: 'app', widgetName: 'examplepub-app', code: 'examplepub', version: sdk.SDK_VERSION, release: sdk.SDK_VERSION, swx: 'base', swr: 'control', swv: 'r1' },
    })
  })

  it('tap: the dealer listing sends the rule\'s click event and opens its tagged link', async () => {
    const { s, r, sink } = await loaded()
    expect(s.tap(r.listings[2])).toBe('https://www.dealer.example/?ad=3&tag=examplepub')
    expect(sink.named('clickDealer').length).toBe(1)
    expect(sink.named('clickDealer')[0].label).toBe('3')
    expect(sink.named('clickDealer')[0].attributes).toMatchObject({ target: 'listing', dataSourceId: '31' })
    // One event per tap, whatever its name.
    expect(sink.events.filter((e) => e.event.startsWith('click'))).toHaveLength(1)
  })

  it('tap: with no linkRules the dealer listing opens its remote_url as given and sends click', async () => {
    const { s, r, sink } = await loaded({})
    expect(s.tap(r.listings[2])).toBe('https://www.dealer.example/?ad=3')
    expect(sink.named('click').length).toBe(1)
    expect(feedFailures()).toEqual([])
  })

  it('tap: a malformed linkRules is the same as none, and not a failure', async () => {
    const { s, r, sink } = await loaded({ linkRules: { dealer: { ...EXAMPLE_LINK_RULES.dealer, hosts: [] } } })
    expect(s.tap(r.listings[2])).toBe('https://www.dealer.example/?ad=3')
    expect(sink.named('click').length).toBe(1)
    expect(feedFailures()).toEqual([])
  })

  it('tap: by id works the same as by listing', async () => {
    const { s } = await loaded()
    expect(s.urlFor('2')).toBe('https://other.example/item/2')
    expect(s.tap('2')).toBe('https://other.example/item/2')
  })

  it('tap: an id the load does not know opens its product page and sends no click', async () => {
    const { s, sink } = await loaded()
    expect(s.tap('99')).toBe(`https://sellwild.com/product/99?sw_wuid=${UID}`)
    expect(sink.named('click')).toEqual([])
    expect(s.urlFor({ title: 'x' } as unknown as SellwildListing)).toMatch(/^https:\/\/sellwild\.com\/product\/\?/)
  })

  it('tap: bhTag tags other links; a shop link goes through the click tracker; a shop product page gets the product query', async () => {
    const routes = { [FEED]: body(feedFile([5, 6, 7], {}, { 5: { url: 'https://other.example/a?tag=x' }, 6: { url: 'https://www.shop.example/p/6?utm_source=a&k=1' }, 7: { dataSourceId: '35' } })) }
    const remote = { linkRules: { ...EXAMPLE_LINK_RULES, shop: { ...EXAMPLE_LINK_RULES.shop, clickUrl: 'https://clicks.example/click?p=100001&a=42&url=', productQuery: '&tda=42' } } }
    const { s, r } = await loaded(remote, routes, {}, { bhTag: 'bh-1' })
    expect(s.urlFor(r.listings[0])).toBe('https://other.example/a?tag=bh-1')
    expect(s.urlFor(r.listings[1])).toBe('https://clicks.example/click?p=100001&a=42&url=https%3A%2F%2Fwww.shop.example%2Fp%2F6%3Fk%3D1')
    expect(s.urlFor(r.listings[2])).toMatch(/^https:\/\/sellwild\.com\/product\/7\?p=examplepub&utm_source=examplepub&sw=[0-9a-z]{6}&tda=42&sw_wuid=/)
  })

  it('tap: a slug and bhTag the app changed are on the next link and click, with no new load', async () => {
    const { s, r, o } = await loaded({}, {}, {}, { bhTag: 'bh-1' })
    expect(s.urlFor('2')).toBe('https://other.example/item/2?tag=bh-1')
    s.update({ slug: 'other-app', bhTag: 'bh-2' })
    expect(s.tap(r.listings[1])).toBe('https://other.example/item/2?tag=bh-2')
    s.update({})
    expect(s.tap(r.listings[1])).toBe('https://other.example/item/2')
    expect(o.sink.named('click').map((e) => e.attributes?.widgetName)).toEqual(['other-app', undefined])
    expect((o.fetcher as ReturnType<typeof scriptedFetcher>).calls).toHaveLength(1)
  })

  it('tap: a local card tapped before it was reported as drawn is counted as drawn and clicked', async () => {
    const routes = {
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: ['examplecars-tx-a'] }),
      [`${BASE}/vehicles/${LANE}/s/examplecars-tx-a.json`]: body(feedFile(['c0'])),
    }
    const { s, sink } = await loaded({ LOCAL_CAR_LANES: [{ lane: LANE, percent: 50 }] }, routes, {}, { geo: { state: 'TX' } })
    s.tap('c0')
    s.finish()
    expect(sink.named('feedView')[0].attributes).toMatchObject({ pf_cf: 'examplecars-tx-a', pf_cs: '0', pf_ck: '1', pf_co: '0' })
  })

  it('tap: a link that is not http(s) is refused, opens the product page, and is reported', async () => {
    const routes = { [FEED]: body(feedFile([8], {}, { 8: { url: ' JavaScript:alert(1)' } })) }
    const { s, r } = await loaded({}, routes)
    const url = s.tap(r.listings[0])
    expect(url).toMatch(/^https:\/\/sellwild\.com\/product\/8\?p=examplepub/)
    const [f] = feedFailures('listings.item_url.invalid')
    expect(f.label).toBe('listings')
    expect(f.attributes.severity).toBe('warn')
  })

  it('tap: a relative link opens the product page and is reported once', async () => {
    const routes = { [FEED]: body(feedFile([8], {}, { 8: { url: '/item/8' } })) }
    const { s, r } = await loaded({}, routes, {}, { bhTag: 'bh-1' })
    expect(s.tap(r.listings[0])).toMatch(/^https:\/\/sellwild\.com\/product\/8\?p=examplepub&/)
    expect(feedFailures('listings.item_url.invalid').length).toBe(1)
  })

  it('tap: a slice reader\'s click carries the slice tag', async () => {
    const routes = { [MANIFEST]: body({ rv: 'r12', slices: SLICES }), [`${BASE}/slices/s-d4-avif`]: body(feedFile([40])) }
    const { s, r, sink } = await loaded({ SLICES: true }, routes)
    s.tap(r.listings[0])
    expect(sink.named('click')[0].attributes).toEqual({ target: 'listing', widgetType: 'app', widgetName: 'examplepub-app', code: 'examplepub', version: sdk.SDK_VERSION, release: sdk.SDK_VERSION, swx: 'slices', swr: 's-d4', swv: 'r12' })
    expect(s.urlFor(r.listings[0])).toMatch(new RegExp(`sw=${sdk.feedTag('slices', 's-d4', 'r12')}&sw_wuid=`))
  })

  it('links: isOffsite, setSearchParam and removeSearchParams edge cases', () => {
    expect(sdk.isOffsite('https://sellwild.com/p')).toBe(false)
    expect(sdk.isOffsite('https://www.sellwild.com/p')).toBe(false)
    expect(sdk.isOffsite('https://shop.example/p')).toBe(true)
    expect(sdk.isOffsite('https://sellwild.com.evil.example/p')).toBe(true)
    expect(sdk.isOffsite('/relative')).toBe(false)
    expect(sdk.setSearchParam('https://A.Example', 'tag', 'a b')).toBe('https://a.example/?tag=a+b')
    expect(sdk.setSearchParam('https://a.example/?tag=1&x=%zz&tag=2#f', 'tag', 'é')).toBe('https://a.example/?tag=%C3%A9&x=%25zz#f')
    expect(sdk.setSearchParam('relative/path', 'tag', 'x')).toBeNull()
    expect(sdk.removeSearchParams('https://a.example/p?a=1', () => false)).toBe('https://a.example/p?a=1')
    expect(sdk.removeSearchParams('https://a.example/p?utm_a=1', (k) => k.startsWith('utm_'))).toBe('https://a.example/p')
    expect(feedFailures()).toEqual([])
  })
})

// ── view and feedView (7.2, 7.3) ─────────────────────────────────────────────

describe('view and feedView', () => {
  it('view: once, when the feed is asked to load, with the surface and its id; a drawn card sends none', async () => {
    const { s, r, sink } = await loaded()
    const view = { event: 'view', attributes: { surface: 'feed', view_id: expect.stringMatching(UUID_V4) as string, code: 'examplepub' } }
    expect(sink.events).toEqual([view])
    s.cardDrawn(r.listings[0])
    s.cardDrawn(r.listings[1])
    s.cardDrawn('unknown')
    s.cardViewable('unknown')
    s.reportVisibility(r.listings[2], 0.2, 0)
    expect(sink.named('view')).toEqual([view])
  })

  it('view: needs no listings, and goes once per surface however often it loads', async () => {
    const surface = new sdk.FeedSurface()
    const o = options(scriptedFetcher({ [FEED]: { kind: 'http', status: 404 } }), { surface })
    loadFailed(await sdk.loadSellwildFeed(config(), o))
    loadFailed(await sdk.loadSellwildFeed(config(), o))
    expect(o.sink.events).toEqual([{ event: 'view', attributes: { surface: 'feed', view_id: surface.viewId, code: 'examplepub' } }])
    feedFailures('listings.fetch.http')
    // Another surface has its own id.
    expect(new sdk.FeedSurface().viewId).not.toBe(surface.viewId)
  })

  it("view: goes out under the feed's own partner, as its click does, whichever partner was configured last", async () => {
    eventQueue.setPartnerCode('otherpub')
    const sent: SdkEvent[] = []
    vi.stubGlobal('fetch', vi.fn((_url: string, init: RequestInit) => {
      sent.push(...(JSON.parse(init.body as string) as SdkEvent[]))
      return Promise.resolve(new Response())
    }))
    try {
      const r = loadedOk(await sdk.loadSellwildFeed(config(), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage: testStorage(), delay: quiet }))
      r.session.tap(r.listings[0])
      eventQueue.flush()
      expect(sent.map((e) => [e.event, e.attributes?.code])).toEqual([['view', 'examplepub'], ['click', 'examplepub']])
    } finally {
      eventQueue.setPartnerCode('')
      vi.unstubAllGlobals()
    }
  })

  it('view: the partner code is trimmed and lower-cased, as on the click and the feedView', async () => {
    const { s, r, sink } = await loaded({}, {}, {}, { partnerCode: ' ExamplePub ' })
    s.tap(r.listings[0])
    s.cardViewable(r.listings[0])
    s.finish()
    expect(sink.events.map((e) => [e.event, e.attributes?.code])).toEqual([['view', 'examplepub'], ['click', 'examplepub'], ['feedView', 'examplepub']])
  })

  it('view: a feed with no partner code leaves it out, for the events queue to stamp', () => {
    expect(new sdk.FeedSurface().viewEvent('')?.attributes).not.toHaveProperty('code')
  })

  it('feedView: nothing seen, nothing sent', async () => {
    const { s, sink } = await loaded()
    s.finish()
    expect(sink.named('feedView').length).toBe(0)
  })

  it('feedView: a reader who leaves before anything counts and comes back still gets one', async () => {
    const { s, r, sink } = await loaded()
    s.setForeground(false)
    expect(sink.named('feedView')).toEqual([])
    s.setForeground(true)
    s.reportVisibility(r.listings[0], 1, 1000)
    s.reportVisibility(r.listings[0], 1, 2000)
    s.tap(r.listings[0])
    s.setForeground(false)
    s.finish()
    expect(sink.named('feedView').map((e) => e.attributes?.pf_fk)).toEqual(['1'])
  })

  it('feedView: with only a read result to say, going to the background waits for the reader; the end of the load sends it', async () => {
    const cars = { [CAR_MANIFEST]: { kind: 'http' as const, status: 503 } }
    const remote = { LOCAL_CAR_LANES: [{ lane: LANE, percent: 10 }] }
    const back = await loaded(remote, cars, {}, { geo: { state: 'TX' } })
    back.s.setForeground(false)
    expect(back.sink.named('feedView')).toEqual([])
    back.s.setForeground(true)
    back.s.cardViewable(back.r.listings[0])
    back.s.tap(back.r.listings[0])
    back.s.setForeground(false)
    back.s.finish()
    expect(back.sink.named('feedView').map((e) => e.attributes)).toEqual([expect.objectContaining({ pf_fx: 'base', pf_fk: '1', pf_cr: 'm5xx' })])

    const gone = await loaded(remote, cars, {}, { geo: { state: 'TX' } })
    gone.s.setForeground(false)
    gone.s.finish()
    expect(gone.sink.named('feedView').map((e) => e.attributes?.pf_cr)).toEqual(['m5xx'])
    feedFailures('localized.slice.http')
  })

  it('exposure: a card seen or a local card tapped is the reader\'s doing; a read result or a card drawn is not', () => {
    const e = new sdk.FeedExposure(null, FEED)
    e.noteSliceRead('cars', 'ok')
    e.noteLocalDrawn('cars', 'f0')
    expect(e.hasCounts()).toBe(false)
    e.noteLocalClick('cars', 'f0', true)
    expect(e.hasCounts()).toBe(true)
    const seen = new sdk.FeedExposure(null, FEED)
    seen.noteFeedSeen()
    expect(seen.hasCounts()).toBe(true)
  })

  it('feedView: sent once, with pf_f* and the clicks, after a viewable card', async () => {
    const { s, r, sink } = await loaded()
    s.reportVisibility(r.listings[0], 0.6, 1000)
    expect(s.reportVisibility(r.listings[0], 0.6, 1999)).toBe(false)
    expect(s.reportVisibility(r.listings[0], 0.6, 2000)).toBe(true)
    s.tap(r.listings[0])
    s.tap(r.listings[1])
    s.setForeground(false)
    s.finish()
    const fv = sink.named('feedView')
    expect(fv.length).toBe(1)
    expect(fv[0].attributes).toEqual({ code: 'examplepub', release: sdk.SDK_VERSION, pf_fx: 'base', pf_fr: 'control', pf_fv: 'r1', pf_fc: 'examplepub', pf_fk: '2', pf_fo: '1', pf_ids: '1' })
  })

  it('feedView: pf_ids are the viewable cards\' listings, not one only drawn, and not a house card\'s', async () => {
    const { s, r, sink } = await loaded()
    s.cardViewable(r.listings[2])
    s.cardViewable(r.listings[0])
    s.cardViewable(r.listings[2])
    s.cardDrawn(r.listings[1])
    const house = { id: '900', title: 'extra car' } as unknown as SellwildListing
    s.remember(house)
    s.cardViewable(house)
    s.cardViewable('900')
    s.finish()
    expect(sink.named('feedView')[0].attributes?.pf_ids).toBe('3,1')
  })

  it('feedView: slice readers send their pub as pf_fc and no empty pf_fv', async () => {
    const routes = { [MANIFEST]: body({ slices: SLICES }), [`${BASE}/slices/s-d4-avif`]: body(feedFile([40])) }
    const { s, r, sink } = await loaded({ SLICES: true }, routes)
    s.cardViewable(r.listings[0])
    s.finish()
    const a = sink.named('feedView')[0].attributes ?? {}
    expect(a.pf_fx).toBe('slices')
    expect(a.pf_fr).toBe('s-d4')
    expect(a.pf_fc).toBe('examplepub')
    expect('pf_fv' in a).toBe(false)
  })

  it('feedView: car cards count under pf_c*, with the read result, extras in pf_cx, and their clicks are not feed clicks', async () => {
    const carFile = (p: string, n: number) => {
      const carIds = Array.from({ length: n }, (_, i) => `${p}${i}`)
      return feedFile(carIds, {}, sameExtra(carIds, { url: 'https://www.dealer.example/?car=1', dataSourceId: '31' }))
    }
    const routes = {
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: ['examplecars-tx-a', 'examplecars-tx-b', 'examplecars-tx-c', 'examplecars-tx-d', 'examplecars-tx-e'] }),
      [`${BASE}/vehicles/${LANE}/s/examplecars-tx-d.json`]: body(carFile('c', 2)),
      [`${BASE}/vehicles/${LANE}/s/examplecars-tx-e.json`]: body(carFile('e', 1)),
      [`${BASE}/vehicles/${LANE}/s/examplecars-tx-a.json`]: body(carFile('a', 1)),
    }
    const { s, r, sink, o } = await loaded({ ...RULES, LOCAL_CAR_LANES: [{ lane: LANE, percent: 50 }] }, routes, {}, { geo: { state: 'TX' } })
    const cars = r.listings.filter((l) => String(l.id).startsWith('c'))
    s.cardViewable(r.listings[0])
    s.cardViewable(cars[0])
    s.cardViewable(cars[0])
    s.cardViewable(cars[1])
    s.tap(cars[0])
    const moreCars = s.load.moreCars
    if (!moreCars) throw new Error('no moreCars')
    const extra = await moreCars()
    s.remember(extra[0])
    s.remember(extra[0])
    s.remember({ title: 'no id' } as unknown as SellwildListing)
    s.cardViewable(extra[0])
    s.tap(String(extra[0].id))
    s.finish()
    const a = sink.named('feedView')[0].attributes ?? {}
    expect(a.pf_fk).toBe('0')
    expect(a.pf_cf).toBe('examplecars-tx-d')
    expect(a.pf_cs).toBe('2')
    expect(a.pf_ck).toBe('1')
    expect(a.pf_co).toBe('1')
    expect(a.pf_cr).toBe('ok')
    expect(a.pf_cx).toBe('examplecars-tx-e:1:1:1')
    // Both car slices moved the reader on once each (one count per lane and state).
    await new Promise((resolve) => { setTimeout(resolve, 0) })
    expect(o.storage.items.get('_sw_slice_step:examplecars:tx')).toBe('2')
    expect(sink.named('clickDealer').length).toBe(2)
  })

  it('feedView: pf_cr is sent even when no car card was drawn', async () => {
    const { s, sink } = await loaded({ LOCAL_CAR_LANES: [{ lane: LANE, percent: 10 }] }, {}, {}, { geo: { state: 'TX' } })
    s.finish()
    expect(sink.named('feedView')[0].attributes).toEqual({ code: 'examplepub', release: sdk.SDK_VERSION, pf_cr: 'm404' })
  })

  it('look: slice cards beside car lanes take the car look; a card with no place keeps none', async () => {
    const routes = {
      [MANIFEST]: body({ slices: SLICES }),
      [`${BASE}/slices/s-d4-avif`]: body(feedFile([40, 41], {}, { 40: { locationText: ' Austin, TX ' } })),
    }
    const { s, r } = await loaded({ SLICES: true, LOCAL_CAR_LANES: [{ lane: LANE, percent: 10 }] }, routes, {}, { geo: { state: 'TX' } })
    expect(s.look(r.listings[0])).toEqual({ carLook: true, place: 'Austin, TX' })
    expect(s.look(r.listings[1])).toEqual({ carLook: true, place: null })
    expect(s.look('unknown')).toEqual({ carLook: false, place: null })
  })

  it('exposure: counts cap at 9999 and at most 4 extra files', () => {
    const e = new sdk.FeedExposure(null, FEED)
    e.noteFeedSeen()
    for (let i = 0; i < 10050; i++) e.noteFeedClick(true)
    for (const f of ['f0', 'f1', 'f2', 'f3', 'f4', 'f5']) {
      e.noteLocalDrawn('local', f)
      e.noteLocalSeen('local', f, 'x')
    }
    const a = e.attributes()
    expect(a.pf_fk).toBe('9999')
    expect(a.pf_fx).toBe('base')
    expect(a.pf_fc).toBe('examplepub')
    expect(a.pf_lf).toBe('f0')
    expect(a.pf_lx.split(',').length).toBe(4)
  })
})

// ── Viewable (section 6) ─────────────────────────────────────────────────────

describe('viewable', () => {
  it('viewable: 50% for one continuous second, once per card, timers stop in the background', () => {
    const v = new sdk.ViewabilityTracker()
    expect(v.report('a', 0.49, 0)).toBe(false)
    expect(v.report('a', 0.5, 100)).toBe(false)
    expect(v.pending()).toBe(true)
    expect(v.report('a', 0.4, 600)).toBe(false) // dropped below: the second starts again
    expect(v.report('a', 0.9, 700)).toBe(false)
    expect(v.tick(1699)).toEqual([])
    expect(v.tick(1700)).toEqual(['a'])
    expect(v.report('a', 1, 5000)).toBe(false) // once per card
    expect(v.isViewable('a')).toBe(true)
    v.report('b', 1, 0)
    v.setForeground(false)
    expect(v.report('b', 1, 2000)).toBe(false)
    expect(v.tick(3000)).toEqual([])
    v.setForeground(true)
    expect(v.report('b', 1, 3000)).toBe(false)
    expect(v.report('b', 1, 4000)).toBe(true)
    v.reset()
    expect(v.isViewable('a')).toBe(false)
    expect(sdk.visibleShare(100, 100, 100, 50)).toBe(0.5)
    expect(sdk.visibleShare(0, 100, 10, 10)).toBe(0)
    expect(sdk.visibleShare(100, 100, 200, -5)).toBe(0)
  })

  it('viewable: the session ticks cards that stopped moving, and background sends feedView', async () => {
    const { s, r, sink } = await loaded()
    s.reportVisibility(r.listings[1], 1, 0)
    expect(s.tick(500)).toEqual([])
    expect(s.tick(1000)).toEqual(['2'])
    s.setForeground(false)
    s.setForeground(false)
    s.setForeground(true)
    expect(sink.named('feedView').length).toBe(1)
    expect(s.reportVisibility('unknown-id', 1, 0)).toBe(false)
    expect(s.reportVisibility({ title: 'no id' } as unknown as SellwildListing, 1, 0)).toBe(false)
  })

  it('viewable: the session clock is used when no time is given', async () => {
    let t = 0
    const { s, r } = await loaded({}, {}, { now: () => t })
    expect(s.reportVisibility(r.listings[0], 1)).toBe(false)
    t = 1000
    expect(s.tick()).toEqual(['1'])
  })
})

// ── Failures (section 9) ─────────────────────────────────────────────────────

describe('failures', () => {
  it('failures: feed failures are clientFailure events from logFailure, with the registry code and the context\'s partner', async () => {
    sdk.setFailureContext({ partnerCode: 'examplepub' })
    const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: { kind: 'http', status: 503 } })
    loadedOk(await sdk.loadSellwildFeed(config({ SLICES: true }), options(f)))
    const [failure, ...more] = feedFailures()
    expect(more).toEqual([])
    expect(failure).toMatchObject({
      event: 'clientFailure',
      action: 'feed.slice.missing',
      label: 'feed',
      attributes: { code: 'examplepub', client: 'core', clientVersion: sdk.SDK_VERSION, severity: 'warn', 'ctx.reason': 'manifest', 'ctx.file': 'examplepub.json' },
    })
    expect(sdk.FAILURE_CODES).toContain(failure.action)
  })

  it('failures: the same failure again within a minute is folded by the gate, not sent twice', async () => {
    for (let i = 0; i < 3; i++) {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: { kind: 'http', status: 404 } })
      loadedOk(await sdk.loadSellwildFeed(config({ SLICES: true }), withUid(options(f))))
    }
    expect(feedFailures('feed.slice.missing').length).toBe(1)
  })

  it('session: a sink that throws never breaks a tap or a view, and is reported', async () => {
    const sink = Object.assign(() => {
      throw new Error('x')
    }, { events: [] as SdkEvent[], named: () => [] as SdkEvent[] })
    const { s, r } = await loaded({}, {}, { sink })
    expect(s.tap(r.listings[0])).toMatch(/^https:\/\/sellwild\.com\/product\/1/)
    s.cardDrawn(r.listings[0])
    s.cardViewable(r.listings[0])
    s.finish()
    const [failure] = feedFailures('feed.sink.exception')
    expect(failure.label).toBe('feed')
    expect(failure.attributes.severity).toBe('warn')
    expect(failure.attributes.errName).toBe('Error')
  })

  it('session: events off in config, also as text, send nothing on the default queue', async () => {
    const push = vi.spyOn(eventQueue, 'push').mockImplementation(() => undefined)
    await sdk.loadSellwildFeed(config({}, { eventsEnabled: 'off' }), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage: testStorage() })
    expect(push).not.toHaveBeenCalled()
  })

  it('session: events off in config send nothing on the default queue', async () => {
    const pushed: SdkEvent[] = []
    vi.spyOn(eventQueue, 'push').mockImplementation((e) => {
      pushed.push(e)
    })
    const r = loadedOk(await sdk.loadSellwildFeed(config({}, { eventsEnabled: false }), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage: testStorage(), delay: quiet }))
    r.session.tap(r.listings[0])
    expect(pushed.length).toBe(0)
    const on = loadedOk(await sdk.loadSellwildFeed(config(), { fetcher: scriptedFetcher({ [FEED]: body(feedFile([1])) }), storage: testStorage(), delay: quiet }))
    on.session.tap(on.listings[0])
    expect(pushed.map((e) => e.event)).toEqual(['view', 'click'])
  })
})

function withUid (o: TestOptions): TestOptions {
  o.storage.items.set('_sw_uid', UID)
  return o
}
