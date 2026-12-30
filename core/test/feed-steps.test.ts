// The feed in steps, on fake timers (spec sections 2.7, 2.8, 8.3): slices
// before the listings feed, the cards before the local listings, nothing of
// the app's own holding them back, and a load that is dropped. Each limit is
// tested on both sides, and so is every answer that comes too late.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { FeedFetcher, FeedSignal, FetchResult, SellwildFeedResult } from '../src'
import { eventQueue } from '../src/event-queue'
import { resetFailures } from './support/failures'
import { FEED, UID, UUID_V4, body, config, eventList, feedFailures, feedFile, http, ids, loadedOk, network, sdk, testStorage, type EventList, type TestStorage } from './support/feed'

const BASE = 'https://cache.sellwild.com'
const MANIFEST = `${BASE}/slices/pubs/examplepub.json`
const slice = (id: string) => `${BASE}/slices/${id}-avif`
const LANE = 'examplecars'
const CAR_MANIFEST = `${BASE}/vehicles/${LANE}/states/tx.json`
const carSlice = (id: string) => `${BASE}/vehicles/${LANE}/s/${id}.json`
const SPORTS_MANIFEST = `${BASE}/sports-slices/states/tx.json`
const sportsSlice = (id: string) => `${BASE}/sports-slices/s/${id}.json`

const manifest = body({ rv: 'r1', slices: ['s-a1', 's-b2', 's-c3'] })
const carManifest = (extra: Record<string, unknown> = {}) => body({ v: 1, lane: LANE, state: 'tx', slices: ['car-a', 'car-b', 'car-c'], ...extra })
const sportsManifest = body({ v: 1, lane: 'sports', state: 'tx', slices: ['sport-a'] })
const CARS = { LOCAL_CAR_LANES: [{ lane: LANE, percent: 50 }] }
const SPORTS = { LOCALIZED_LISTINGS: { baseUrl: `${BASE}/`, urlTemplate: sdk.SPORTS_TEMPLATE, frequency: 50 } }
const TX = { geo: { state: 'TX' } }

interface Call { url: string, at: number, noCache: boolean, signal: FeedSignal }
type Answer = [ms: number, result: FetchResult]

/**
 * A server on the fake clock: each URL answers after its ms (a list: one
 * answer a call, the last repeats); any other never does. An aborted request
 * keeps no timer. Calls carry when they were made and their signal.
 */
function server (routes: Record<string, Answer | Answer[]>): { fetcher: FeedFetcher, calls: Call[], of: (url: string) => Call[] } {
  const started = Date.now()
  const calls: Call[] = []
  const of = (url: string) => calls.filter((c) => c.url === url)
  const fetcher: FeedFetcher = (url, _timeoutMs, noCache, signal) => {
    calls.push({ url, at: Date.now() - started, noCache, signal: signal as FeedSignal })
    const route = routes[url]
    if (!route) return new Promise(() => {})
    const list = (Array.isArray(route[0]) ? route : [route]) as Answer[]
    const [ms, result] = list[Math.min(of(url).length, list.length) - 1]
    return new Promise((resolve) => {
      const timer = setTimeout(() => resolve(result), ms)
      signal?.addEventListener('abort', () => clearTimeout(timer))
    })
  }
  return { fetcher, calls, of }
}

interface Loading {
  result: () => SellwildFeedResult | undefined
  /** The list on screen now: the cards, then the mixed list. */
  shown: () => string[] | undefined
  /** Whether `mixed` has settled, and with what. */
  mixed: () => string[] | null | undefined
  drop: sdk.FeedDrop
  sink: EventList
  storage: TestStorage
}

/** Starts a load and keeps what it gives, as a host would. */
function start (remote: Record<string, unknown>, fetcher: FeedFetcher, options: Partial<sdk.SellwildFeedOptions> & { storage?: TestStorage } = {}, extra: Record<string, unknown> = TX): Loading {
  const drop = new sdk.FeedDrop()
  const sink = eventList()
  const storage = options.storage || testStorage({ _sw_uid: UID })
  let result: SellwildFeedResult | undefined
  let mixed: string[] | null | undefined
  void sdk.loadSellwildFeed(config(remote, extra), { fetcher, sink, rng: () => 0, signal: drop, linkUid: true, ...options, storage }).then((r) => {
    result = r
    if (r.ok) void r.mixed.then((list) => { mixed = list && ids(list) })
  })
  return { result: () => result, mixed: () => mixed, shown: () => mixed || (result?.ok ? ids(result.listings) : undefined), drop, sink, storage }
}

const pass = (ms: number) => vi.advanceTimersByTimeAsync(ms)
const ok = (l: Loading) => loadedOk(l.result() as SellwildFeedResult)

beforeEach(() => {
  vi.useFakeTimers()
  sdk.resetAppRollForTests()
})
afterEach(() => { expect(vi.getTimerCount(), 'timers left running').toBe(0) })

// UID starts at the first of 3 slices.
const FIRST = 's-a1'
const SECOND = 's-b2'

describe('slices before the listings feed', () => {
  it('asks for the manifest at once and for its slices when it answers, and never for the feed when they come in time', async () => {
    const s = server({ [MANIFEST]: [700, manifest], [slice(FIRST)]: [799, body(feedFile([40]))] })
    const l = start({ SLICES: true }, s.fetcher)
    await pass(0)
    expect(s.calls.map((c) => [c.url, c.at])).toEqual([[MANIFEST, 0]])
    await pass(1498)
    expect(l.shown()).toBeUndefined()
    await pass(1)
    expect(l.shown()).toEqual(['40'])
    await pass(20_000)
    expect(s.calls.map((c) => [c.url, c.at])).toEqual([[MANIFEST, 0], [slice(FIRST), 700]])
  })

  it('asks for the feed once, 1500 ms in, when no slice is here; slices that come before 3000 ms are shown all the same', async () => {
    const s = server({ [MANIFEST]: [1000, manifest], [slice(FIRST)]: [1999, body(feedFile([40]))], [FEED]: [100, body(feedFile([1]))] })
    const l = start({ SLICES: true }, s.fetcher)
    await pass(1499)
    expect(s.of(FEED)).toEqual([])
    await pass(1)
    expect(s.of(FEED)).toHaveLength(1)
    await pass(1498)
    expect(l.shown()).toBeUndefined()
    await pass(1)
    expect(l.shown()).toEqual(['40'])
    expect(ok(l).session.load.tag.swr).toBe(FIRST)
    await pass(20_000)
    expect(s.of(FEED)).toHaveLength(1)
  })

  it('shows the feed at 3000 ms, tagged with timeout and not reported; the slices are dropped, whenever they answer', async () => {
    const s = server({ [MANIFEST]: [1000, manifest], [slice(FIRST)]: [2001, body(feedFile([40]))], [FEED]: [100, body(feedFile([1]))] })
    const l = start({ SLICES: true }, s.fetcher)
    await pass(2999)
    expect(l.shown()).toBeUndefined()
    await pass(1)
    expect(l.shown()).toEqual(['1'])
    expect(ok(l).session.load.tag).toEqual({ swx: 'slices', swr: 'fallback', swv: 'timeout', swc: 'examplepub' })
    expect(s.of(slice(FIRST))[0].signal.aborted).toBe(true)
    await pass(20_000)
    expect(l.shown()).toEqual(['1'])
    expect(feedFailures()).toEqual([])
  })

  it('a slice that fails after the feed was shown is not reported', async () => {
    let answer!: (r: FetchResult) => void
    const s = server({ [FEED]: [100, body(feedFile([1]))] })
    const l = start({ SLICES: true }, (url, ms, noCache, signal) => (url === MANIFEST ? new Promise((resolve) => { answer = resolve }) : s.fetcher(url, ms, noCache, signal)))
    await pass(3000)
    expect(l.shown()).toEqual(['1'])
    answer(http(500))
    await pass(100)
    expect(feedFailures()).toEqual([])
  })

  it('a miss shows the feed as soon as it is in: asked for at the miss, or already on its way', async () => {
    const early = server({ [MANIFEST]: [200, http(404)], [FEED]: [300, body(feedFile([1]))] })
    const l = start({ SLICES: true }, early.fetcher)
    await pass(499)
    expect(l.shown()).toBeUndefined()
    await pass(1)
    expect(l.shown()).toEqual(['1'])
    expect(early.of(FEED).map((c) => c.at)).toEqual([200])

    const late = server({ [MANIFEST]: [1000, manifest], [slice(FIRST)]: [900, http(404)], [FEED]: [100, body(feedFile([2]))] })
    const l2 = start({ SLICES: true }, late.fetcher)
    await pass(1899)
    expect(l2.shown()).toBeUndefined()
    await pass(1)
    expect(l2.shown()).toEqual(['2'])
    expect(ok(l2).session.load.tag.swv).toBe('fetch')
    expect(late.of(FEED)).toHaveLength(1)
    expect(feedFailures('feed.slice.missing').map((e) => [e.attributes['ctx.reason'], e.attributes['ctx.ms']])).toEqual([['manifest', '200'], ['fetch', '1900']])
  })

  it('a feed that failed is no reason to stop waiting: the slices are shown when they come, however late', async () => {
    const s = server({ [MANIFEST]: [4000, manifest], [slice(FIRST)]: [3000, body(feedFile([40]))], [FEED]: [100, http(404)] })
    const l = start({ SLICES: true }, s.fetcher)
    await pass(6999)
    expect(l.result()).toBeUndefined()
    await pass(1)
    expect(l.shown()).toEqual(['40'])
    expect(feedFailures().map((e) => e.action)).toEqual(['listings.fetch.http'])
  })

  it('past 3000 ms the first to come is shown: the feed, or the slices', async () => {
    for (const [feedMs, sliceMs, want] of [[2000, 2600, '1'], [2700, 2100, '40']] as const) {
      const s = server({ [MANIFEST]: [1000, manifest], [slice(FIRST)]: [sliceMs, body(feedFile([40]))], [FEED]: [feedMs, body(feedFile([1]))] })
      const l = start({ SLICES: true }, s.fetcher)
      await pass(3000)
      expect(l.shown()).toBeUndefined()
      await pass(600)
      expect(l.shown()).toEqual([want])
      expect(feedFailures()).toEqual([])
    }
  })

  it('whatever the order of answers in one tick, one list is shown and nothing is reported', async () => {
    for (let n = 0; n < 60; n++) {
      const ticks = n >> 1
      const held = new Map<string, (r: FetchResult) => void>()
      const l = start({ SLICES: true }, (url) => new Promise((resolve) => { held.set(url, resolve) }))
      await pass(100)
      held.get(MANIFEST)?.(manifest)
      await pass(3000)
      const answers = [() => held.get(slice(FIRST))?.(n % 2 ? http(404) : body(feedFile([40]))), () => held.get(FEED)?.(body(feedFile([1])))]
      if (ticks % 2) answers.reverse()
      answers[0]()
      for (let i = 0; i < ticks >> 1; i++) await Promise.resolve()
      answers[1]()
      await pass(0)
      expect([['1'], ['40']], String(n)).toContainEqual(l.shown())
      const reported = feedFailures().map((e) => e.action)
      expect(reported.length === 0 || (l.shown()?.[0] === '1' && ok(l).session.load.tag.swv === 'fetch'), String(n)).toBe(true)
      resetFailures()
    }
  })

  it('a feed that loses is dropped for good: aborted, not asked again, not reported', async () => {
    const s = server({ [MANIFEST]: [1000, manifest], [slice(FIRST)]: [900, body(feedFile([40]))], [FEED]: [100, network()] })
    const l = start({ SLICES: true }, s.fetcher)
    await pass(1700)
    expect(s.of(FEED)).toHaveLength(1) // failed at 1600; its second try is due at 2600
    await pass(200)
    expect(l.shown()).toEqual(['40'])
    expect(vi.getTimerCount()).toBe(0)
    await pass(20_000)
    expect(s.of(FEED)).toHaveLength(1)

    const slow = server({ [MANIFEST]: [1000, manifest], [slice(FIRST)]: [900, body(feedFile([40]))] })
    start({ SLICES: true }, slow.fetcher)
    await pass(1900)
    expect(slow.of(FEED)[0].signal.aborted).toBe(true)
    await pass(20_000)
    expect(feedFailures()).toEqual([])
  })

  it('an extra slice may take what is left of the 3000 ms, then it is left out; the feed is not asked for once the first is in', async () => {
    for (const [ms, want] of [[2499, ['40', '50', '41']], [2501, ['40', '41']]] as const) {
      const s = server({ [MANIFEST]: [500, manifest], [slice(FIRST)]: [500, body(feedFile([40, 41]))], [slice(SECOND)]: [ms, body(feedFile([50]))] })
      const l = start({ SLICES: true, SLICE_COUNT: 2 }, s.fetcher)
      await pass(2998)
      expect(l.shown()).toBeUndefined()
      await pass(2)
      expect(l.shown()).toEqual(want)
      expect(s.of(FEED)).toEqual([])
      expect(s.of(slice(SECOND))[0].signal.aborted).toBe(ms === 2501)
    }
  })

  it('past the 3000 ms an extra slice counts only when it is in already', async () => {
    const s = server({ [MANIFEST]: [2000, manifest], [slice(FIRST)]: [3000, body(feedFile([40]))], [slice(SECOND)]: [2900, body(feedFile([50]))], [slice('s-c3')]: [3001, body(feedFile([60]))], [FEED]: [10, http(404)] })
    const l = start({ SLICES: true, SLICE_COUNT: 3 }, s.fetcher)
    await pass(5000)
    expect(l.shown()).toEqual(['40', '50'])
    feedFailures('listings.fetch.http')
  })

  it('a manifest or slice has 15000 ms of its own when the feed failed', async () => {
    const s = server({ [FEED]: [10, http(404)] })
    const l = start({ SLICES: true }, s.fetcher)
    await pass(14_999)
    expect(l.result()).toBeUndefined()
    await pass(1)
    expect(l.result()).toMatchObject({ ok: false, status: 404 })
    expect(s.of(MANIFEST)).toHaveLength(1)
    expect(feedFailures().map((e) => [e.action, e.attributes['ctx.ms']])).toEqual([['listings.fetch.http', undefined], ['feed.slice.missing', '15000']])
  })

  it('the manifest\'s reply says where the reader is', async () => {
    const s = server({
      [MANIFEST]: [10, { ...manifest, headers: { 'cloudfront-viewer-country-region': 'TX' } } as FetchResult],
      [slice(FIRST)]: [10, body(feedFile([40, 41]))],
      [CAR_MANIFEST]: [10, carManifest()],
      [carSlice('car-a')]: [10, body(feedFile(['c0']))],
    })
    const l = start({ SLICES: true, ...CARS }, s.fetcher, {}, {})
    await pass(50)
    expect(l.shown()).toEqual(['40', 'c0', '41'])
    expect(ok(l).session.load.state).toBe('TX')
  })
})

describe('the cards before the local listings', () => {
  const routes = {
    [FEED]: [100, body(feedFile([1, 2, 3, 4]))] as Answer,
    [SPORTS_MANIFEST]: [100, sportsManifest] as Answer,
    [sportsSlice('sport-a')]: [100, body(feedFile(['s0']))] as Answer,
    [CAR_MANIFEST]: [100, carManifest()] as Answer,
    [carSlice('car-a')]: [100, body(feedFile(['c0', 'c1']))] as Answer,
  }
  const both = { ...SPORTS, ...CARS }

  it('gives the cards as soon as they are in, then one mixed list: sports first, then cars', async () => {
    const s = server({ ...routes, [sportsSlice('sport-a')]: [900, body(feedFile(['s0']))] })
    const l = start(both, s.fetcher)
    await pass(100)
    expect(l.shown()).toEqual(['1', '2', '3', '4'])
    expect(l.mixed()).toBeUndefined()
    await pass(999) // the cars are in; the sports are not
    expect(l.mixed()).toBeUndefined()
    await pass(1)
    expect(l.mixed()).toEqual(sdk.insertEveryNth(sdk.insertEveryNth(['1', '2', '3', '4'], ['s0'], 2, (x) => x), ['c0', 'c1'], 2, (x) => x))
    expect(ok(l).session.load.sliceReads).toEqual({ local: 'ok', cars: 'ok' })
  })

  it('a local file that is not here 2000 ms after the cards is left out and dropped; one here just in time is not', async () => {
    // The manifest has 1000 ms of its own, so the slice's last ms is the 1999th or the 2000th.
    for (const [ms, want] of [[1000, ['1', 's0', '2', '3', '4']], [999, ['1', 'c0', 's0', 'c1', '2', '3', '4']]] as const) {
      const late = server({ ...routes, [CAR_MANIFEST]: [999, http(404)], [`${BASE}/vehicles/${LANE}/vehicles-img-data-sm-tx-${sdk.rotationSlice(80, UID, Date.now()) ?? 0}.json`]: [ms + 1, body(feedFile(['c0', 'c1']))] })
      const l = start(both, late.fetcher)
      await pass(100)
      await pass(1998)
      expect(l.mixed()).toBeUndefined()
      await pass(1)
      if (ms === 1000) {
        expect(l.mixed()).toBeUndefined()
        await pass(1)
      }
      expect(l.mixed()).toEqual(want)
      // Why the slice was not shown is known all the same.
      expect(ok(l).session.load.sliceReads).toEqual({ local: 'ok', cars: 'm404' })
      expect(late.calls[late.calls.length - 1].signal.aborted).toBe(ms === 1000)
      await pass(20_000)
      expect(l.mixed()).toEqual(want)
    }
  })

  it('with no local file in time there is no mixed list', async () => {
    const s = server({ [FEED]: [100, body(feedFile([1, 2]))] })
    const l = start(both, s.fetcher)
    await pass(2099)
    expect(l.mixed()).toBeUndefined()
    await pass(1)
    expect(l.mixed()).toBeNull()
    expect(l.shown()).toEqual(['1', '2'])
    await pass(20_000)
    expect(feedFailures()).toEqual([])
  })

  it('with nothing local on there is none either, at once', async () => {
    const s = server({ [FEED]: [100, body(feedFile([1, 2]))] })
    const l = start({}, s.fetcher)
    await pass(100)
    expect(l.mixed()).toBeNull()
  })

  it('never moves what has been on screen: a card drawn, viewable or tapped, and all above it, stays', async () => {
    const seen: Array<[string, (s: sdk.FeedSession) => void, string[]]> = [
      ['nothing', () => {}, ['1', 'c0', '2', 'c1', '3', '4']],
      ['the first', (s) => { s.reportVisibility('1', 0.1) }, ['1', 'c0', '2', 'c1', '3', '4']],
      ['the second', (s) => { s.reportVisibility('2', 0.1) }, ['1', '2', 'c0', 'c1', '3', '4']],
      ['the second, then back at the top', (s) => { s.reportVisibility('2', 1); s.reportVisibility('2', 0); s.reportVisibility('1', 1) }, ['1', '2', 'c0', 'c1', '3', '4']],
      ['a tap on the third', (s) => { s.tap('3') }, ['1', '2', '3', 'c0', 'c1', '4']],
      ['the last', (s) => { s.cardDrawn('4') }, ['1', '2', '3', '4', 'c0', 'c1']],
    ]
    for (const [name, look, want] of seen) {
      const s = server(routes)
      const l = start(CARS, s.fetcher)
      await pass(100)
      look(ok(l).session)
      await pass(200)
      expect(l.shown(), name).toEqual(want)
      expect(new Set(l.shown()).size, name).toBe(want.length)
    }
  })

  it('keeps cards with no id in place too, and shows no listing twice', async () => {
    const feed = { result: { rs: [{ id: '1' }, { title: 'no id' }, { id: '2' }, { id: '1' }, { title: 'also no id' }] } }
    const s = server({ ...routes, [FEED]: [100, body(feed)] })
    const l = start(CARS, s.fetcher)
    let shown: string[] = []
    await pass(100)
    const r = ok(l)
    r.session.cardDrawn('1')
    r.session.cardDrawn(r.listings[1])
    void r.mixed.then((list) => { shown = (list || []).map((x) => x.id || x.title) })
    await pass(200)
    expect(shown).toEqual(['1', 'no id', 'c0', 'c1', '2', 'also no id'])
  })

  it('the session knows the listings mixed in: by id, by file, for the reader\'s place, and in its feedView', async () => {
    const s = server(routes)
    const l = start(CARS, s.fetcher)
    await pass(100)
    const { session } = ok(l)
    expect(session.load.localTagOf({ id: 'c0' } as never)).toBeNull()
    expect(session.tap('c0')).toBe(`https://sellwild.com/product/c0?sw_wuid=${UID}`)
    await pass(200)
    expect(session.load.localTagOf({ id: 'c0' } as never)).toEqual({ kind: 'cars', file: 'car-a' })
    expect(session.load.stepFileOf({ id: 'c0' } as never)).toBe('car-a')
    expect(session.load.sliceOf({ id: 'c0' } as never)).toBeNull()
    session.reportVisibility('c0', 1)
    await pass(1000)
    expect(session.tick()).toEqual(['c0'])
    session.tap('c0')
    session.finish()
    expect(l.sink.named('feedView')[0].attributes).toMatchObject({ pf_cf: 'car-a', pf_cs: '1', pf_ck: '1', pf_cr: 'ok' })
    expect(l.sink.named('click').map((e) => e.label)).toEqual(['c0'])
    await pass(0)
    expect(l.storage.items.get(`_sw_slice_step:${LANE}:tx`)).toBe('1')
  })

  it('a car the reader saw in a house card counts as a card of the feed once it is mixed in', async () => {
    const s = server({ ...routes, [carSlice('car-a')]: [100, body(feedFile([70, 71]))] })
    const l = start(CARS, s.fetcher)
    await pass(100)
    const { session } = ok(l)
    session.remember({ id: '70' } as never)
    await pass(200)
    session.cardViewable('70')
    session.finish()
    expect(l.sink.named('feedView')[0].attributes?.pf_ids).toBe('70')
  })

  it('a load that is over gets no mixed list, and what it waited for is dropped', async () => {
    const s = server(routes)
    const l = start(both, s.fetcher)
    await pass(150)
    const { session } = ok(l)
    session.finish()
    await pass(0)
    expect(l.mixed()).toBeNull()
    expect(vi.getTimerCount()).toBe(0)
    expect(s.calls.slice(1).every((c) => c.signal.aborted)).toBe(true)
    const asked = s.calls.length
    await pass(20_000)
    expect(s.calls).toHaveLength(asked)
    expect(session.mixIn([])).toBeNull()
    expect(feedFailures()).toEqual([])
  })

  it('a reader who only went away still gets the mixed list', async () => {
    const s = server(routes)
    const l = start(CARS, s.fetcher)
    await pass(100)
    const { session } = ok(l)
    session.cardViewable('1')
    session.setForeground(false)
    expect(l.sink.named('feedView')).toHaveLength(1)
    await pass(200)
    expect(l.mixed()).toEqual(['1', 'c0', '2', 'c1', '3', '4'])
    session.finish()
    expect(l.sink.named('feedView')).toHaveLength(1)
  })

  it('a mix that throws is reported once, and the cards stay as they were', async () => {
    const s = server(routes)
    const l = start(SPORTS, s.fetcher, { rng: () => { throw new RangeError('no luck') } })
    // One sports listing needs no random number: two do.
    await pass(300)
    expect(l.mixed()).toEqual(['1', 's0', '2', '3', '4'])
    const two = server({ ...routes, [sportsSlice('sport-a')]: [100, body(feedFile(['s0', 's1']))] })
    const l2 = start(SPORTS, two.fetcher, { rng: () => { throw new RangeError('no luck') } })
    await pass(300)
    expect(l2.mixed()).toBeNull()
    expect(l2.shown()).toEqual(['1', '2', '3', '4'])
    const [failure, ...more] = feedFailures()
    expect(more).toEqual([])
    expect(failure).toMatchObject({ action: 'feed.load.exception', attributes: { severity: 'warn', errName: 'RangeError', 'ctx.step': 'mix' } })
  })

  it('the extra cars can still be asked for after the mix gave up on the first file, and are none once the load is over', async () => {
    const s = server({ ...routes, [carSlice('car-a')]: [5000, body(feedFile(['c0']))], [carSlice('car-b')]: [100, body(feedFile(['e0']))], [carSlice('car-c')]: [5000, body(feedFile(['e1']))] })
    const l = start(CARS, s.fetcher)
    await pass(2100)
    const { moreCars } = ok(l).session.load
    if (!moreCars) throw new Error('no moreCars')
    let more: string[] | undefined
    void moreCars().then((list) => { more = ids(list) })
    await pass(100)
    expect(more).toBeUndefined()
    ok(l).session.finish()
    await pass(0)
    expect(more).toEqual([])
    expect(s.of(CAR_MANIFEST)).toHaveLength(1)
  })
})

describe('light car files', () => {
  const light = (id: string) => `${BASE}/vehicles/${LANE}/s/${id}-webp.json`
  const bucket = 'https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/'
  const cars = (...names: string[]) => body({ result: { rs: names.map((id) => ({ id, title: id, photos: [{ url: `${bucket}photos/${id}.webp`, width: 9 }, null, { other: 1 }] })) } })

  it('a manifest of big slices has the first and the extras read from their light files, photos through the CDN', async () => {
    const s = server({
      [FEED]: [10, body(feedFile([1, 2]))],
      [CAR_MANIFEST]: [10, carManifest({ perSlice: 10 })],
      [light('car-a')]: [10, cars('c0')],
      [light('car-b')]: [10, cars('e0')],
      [light('car-c')]: [10, body({ result: { rs: [{ id: 'e1', title: 'no photos' }] } })],
    })
    const l = start(CARS, s.fetcher)
    await pass(50)
    expect(l.shown()).toEqual(['1', 'c0', '2'])
    const r = ok(l)
    const mixed = await r.mixed
    expect(mixed?.[1].photos).toEqual([{ url: `${BASE}/photos/c0.webp`, width: 9 }, null, { other: 1 }])
    expect(r.session.load.localTagOf(mixed![1])).toEqual({ kind: 'cars', file: 'car-a' })
    const extra = r.session.load.moreCars!()
    await pass(10)
    const more = await extra
    expect(more.map((c) => [c.id, c.photos?.[0]?.url])).toEqual([['e0', `${BASE}/photos/e0.webp`], ['e1', undefined]])
    expect(r.session.load.localTagOf(more[0])).toEqual({ kind: 'cars', file: 'car-b' })
    expect(s.calls.map((c) => c.url)).toEqual([FEED, CAR_MANIFEST, light('car-a'), light('car-b'), light('car-c')])
  })

  it('a light file that misses is a slice that missed: this hour\'s numbered file is next', async () => {
    const n = sdk.rotationSlice(80, UID, Date.now()) as number
    const s = server({
      [FEED]: [10, body(feedFile([1, 2]))],
      [CAR_MANIFEST]: [10, carManifest({ perSlice: 4 })],
      [light('car-a')]: [10, http(404)],
      [`${BASE}/vehicles/${LANE}/vehicles-img-data-sm-tx-${n}.json`]: [10, body(feedFile(['n0']))],
    })
    const l = start(CARS, s.fetcher)
    await pass(50)
    expect(l.shown()).toEqual(['1', 'n0', '2'])
    expect(ok(l).session.load.sliceReads).toEqual({ cars: 's404' })
    expect(s.of(carSlice('car-a'))).toEqual([])
  })

  it('small slices are read whole, their photos as they are', async () => {
    const s = server({ [FEED]: [10, body(feedFile([1, 2]))], [CAR_MANIFEST]: [10, carManifest({ perSlice: 3 })], [carSlice('car-a')]: [10, cars('c0')] })
    const l = start(CARS, s.fetcher)
    await pass(50)
    expect((await ok(l).mixed)?.[1].photos[0].url).toBe(`${bucket}photos/c0.webp`)
  })
})

describe('nothing of the app\'s own holds the feed back over 1000 ms', () => {
  /** Storage whose reads answer when `answer` is called, by key. */
  function heldStorage (initial: Record<string, string> = {}, held: (key: string) => boolean = (key) => key === '_sw_uid') {
    const storage = testStorage(initial)
    const read = storage.getItem.bind(storage)
    const waiting: Array<{ give: (value?: string | null) => void, fail: (e: Error) => void }> = []
    storage.getItem = (key) => (held(key) ? new Promise<string | null | undefined>((resolve, reject) => { waiting.push({ give: (value = read(key) as string | null) => resolve(value), fail: reject }) }) : read(key))
    return { storage, waiting }
  }
  const feed = { [FEED]: [100, body(feedFile([1, 2]))] as Answer }

  it('a storage that never gives the reader id: the load goes on without one at 1000 ms, and says so once', async () => {
    const s = server(feed)
    const { storage, waiting } = heldStorage()
    const l = start({}, s.fetcher, { storage })
    await pass(999)
    expect(s.calls).toEqual([])
    expect(l.sink.events).toEqual([])
    await pass(1)
    expect(s.calls).toHaveLength(1)
    expect(l.sink.named('view')).toHaveLength(1)
    await pass(100)
    const r = ok(l)
    expect(r.uid).toBeNull()
    expect(r.session.urlFor('1')).not.toContain('sw_wuid')
    expect(storage.items.size).toBe(0)
    const [failure, ...more] = feedFailures()
    expect(more).toEqual([])
    expect(failure).toMatchObject({ action: 'storage.read.exception', attributes: { severity: 'warn', 'ctx.op': 'uid' } })
    // The next load asks again.
    start({}, s.fetcher, { storage })
    await pass(0)
    expect(waiting).toHaveLength(2)
    await pass(1100)
    resetFailures()
    feedFailures()
  })

  it('an id read just in time is used', async () => {
    const s = server(feed)
    const { storage, waiting } = heldStorage({ _sw_uid: UID })
    const l = start({}, s.fetcher, { storage })
    await pass(999)
    waiting[0].give()
    await pass(100)
    expect(ok(l).uid).toBe(UID)
  })

  it('an id that comes late starts nothing over: a random slice, no place kept, the stored id left alone, and later events carry it', async () => {
    const setUid = vi.spyOn(eventQueue, 'setUid')
    vi.spyOn(eventQueue, 'push').mockImplementation(() => undefined)
    const s = server({ [MANIFEST]: [10, manifest], [slice('s-b2')]: [10, body(feedFile([50]))] })
    const { storage, waiting } = heldStorage({ _sw_uid: UID })
    const l = start({ SLICES: true, SLICES_SHARE: 50 }, s.fetcher, { storage, sink: undefined, rng: () => 0.4 })
    await pass(1020)
    // 0.4 of 3 slices is the second, where the id's own is the first; and 0.4 is under the share.
    expect(ok(l).session.load.tag.swr).toBe('s-b2')
    expect(setUid).not.toHaveBeenCalled()
    waiting[0].give()
    await pass(0)
    expect(setUid.mock.calls).toEqual([[UID]])
    ok(l).session.cardViewable('50')
    await pass(0)
    expect([...storage.items]).toEqual([['_sw_uid', UID]])
    feedFailures('storage.read.exception')
  })

  it('a new reader whose first read is late gets one id, kept for the next load, also when two reads are open', async () => {
    const s = server(feed)
    const { storage, waiting } = heldStorage()
    start({}, s.fetcher, { storage })
    await pass(1100)
    const l = start({}, s.fetcher, { storage })
    await pass(10)
    waiting[1].give()
    await pass(100)
    const uid = ok(l).uid as string
    expect(uid).toMatch(UUID_V4)
    expect(storage.items.get('_sw_uid')).toBe(uid)
    // The first read began before that id was stored, and found none.
    waiting[0].give(null)
    await pass(0)
    expect(storage.items.get('_sw_uid')).toBe(uid)
    feedFailures('storage.read.exception')
  })

  it('two lists mounted together that both give up on one read say so once', async () => {
    const s = server(feed)
    const { storage, waiting } = heldStorage()
    const lists = [start({}, s.fetcher, { storage }), start({}, s.fetcher, { storage })]
    await pass(1100)
    expect(waiting).toHaveLength(1)
    expect(lists.map((l) => ok(l).uid)).toEqual([null, null])
    expect(feedFailures().map((e) => [e.action, e.attributes.repeat])).toEqual([['storage.read.exception', '1']])
  })

  it('a read that fails after the load gave up on it is not reported a second time', async () => {
    const s = server({ [MANIFEST]: [10, manifest], [slice(FIRST)]: [10, body(feedFile([40]))], [FEED]: [10, body(feedFile([1]))] })
    const uid = heldStorage()
    start({}, s.fetcher, { storage: uid.storage })
    await pass(1000)
    uid.waiting[0].fail(new Error('gone'))
    await pass(100)
    expect(feedFailures().map((e) => e.attributes['ctx.op'])).toEqual(['uid'])

    const step = heldStorage({ _sw_uid: UID }, (key) => key.startsWith('_sw_slice_step:'))
    start({ SLICES: true }, s.fetcher, { storage: step.storage })
    await pass(1010)
    step.waiting[0].fail(new Error('gone'))
    await pass(100)
    expect(feedFailures().map((e) => e.attributes['ctx.op'])).toEqual(['slice_step'])
  })

  it('a step read that takes over 1000 ms reads as 0; the step stored later is still one more than the real one', async () => {
    const s = server({ [MANIFEST]: [10, manifest], [slice(FIRST)]: [10, body(feedFile([40]))] })
    const key = '_sw_slice_step:slices:examplepub'
    const { storage, waiting } = heldStorage({ _sw_uid: UID, [key]: '7' }, (k) => k === key)
    const l = start({ SLICES: true }, s.fetcher, { storage })
    await pass(1009)
    expect(s.of(slice(FIRST))).toEqual([])
    await pass(1)
    expect(s.of(slice(FIRST))).toHaveLength(1)
    await pass(10)
    ok(l).session.cardViewable('40')
    await pass(5000)
    expect(storage.items.get(key)).toBe('7')
    for (const w of waiting) w.give()
    await pass(0)
    expect(storage.items.get(key)).toBe('8')
    expect(feedFailures('storage.read.exception')).toHaveLength(1)
  })

  it('a location callback that never answers is not waited on, and shares the one second with the id', async () => {
    const s = server({ ...feed, [CAR_MANIFEST]: [10, carManifest()], [carSlice('car-a')]: [10, body(feedFile(['c0']))] })
    const { storage } = heldStorage()
    const l = start(CARS, s.fetcher, { storage, geoState: () => new Promise(() => {}) })
    await pass(999)
    expect(s.calls).toEqual([])
    await pass(1)
    expect(s.calls).toHaveLength(1)
    await pass(200)
    // It counts as having given nothing: the config's state is used.
    expect(ok(l).session.load.state).toBe('TX')
    expect(feedFailures().map((e) => e.action)).toEqual(['storage.read.exception'])
  })

  it('a linkUid callback that never answers is not waited on: links go without the reader id', async () => {
    const s = server({ ...feed })
    const l = start({}, s.fetcher, { linkUid: () => new Promise(() => {}) })
    await pass(999)
    expect(s.calls).toEqual([])
    await pass(101)
    const r = ok(l)
    expect(r.uid).toBe(UID)
    expect(r.session.urlFor(r.listings[0])).not.toContain('sw_wuid')
    expect(feedFailures()).toEqual([])
  })

  it('a location that comes in time is used, and one that comes late is not', async () => {
    for (const [ms, state] of [[999, 'OR'], [1001, 'TX']] as const) {
      const s = server(feed)
      const l = start(CARS, s.fetcher, { geoState: () => new Promise((resolve) => { setTimeout(() => resolve('OR'), ms) }) })
      await pass(1200)
      expect(ok(l).session.load.state).toBe(state)
      await pass(2000)
    }
    feedFailures()
  })
})

describe('a load that is dropped', () => {
  const dropped = { ok: false, error: 'the load was dropped', dropped: true }

  it('before its first request: none is made; the surface was asked to load, so its view went out', async () => {
    const s = server({ [FEED]: [10, body(feedFile([1]))] })
    const storage = testStorage({ _sw_uid: UID })
    const read = storage.getItem.bind(storage)
    storage.getItem = (key) => new Promise((resolve) => { setTimeout(() => resolve(read(key)), 500) })
    const l = start({ SLICES: true }, s.fetcher, { storage })
    await pass(100)
    l.drop.abort()
    await pass(0)
    expect(l.result()).toEqual(dropped)
    await pass(5000)
    expect(s.calls).toEqual([])
    expect(l.sink.events.map((e) => e.event)).toEqual(['view'])
  })

  it('with a signal that had gone off already: nothing is asked', async () => {
    const s = server({})
    const drop = new sdk.FeedDrop()
    drop.abort()
    const l = start({}, s.fetcher, { signal: drop })
    await pass(0)
    expect(l.result()).toEqual(dropped)
    expect(s.calls).toEqual([])
  })

  it('while the feed or the slices are on their way: aborted, no timer left, nothing reported or sent', async () => {
    for (const remote of [{}, { SLICES: true }]) {
      for (const at of [50, 1050, 1600, 3100]) {
        const s = server({ [FEED]: [100, network()], [MANIFEST]: [1000, manifest] })
        const l = start(remote, s.fetcher)
        await pass(at)
        if (l.result()) continue
        feedFailures() // what failed before the drop
        l.drop.abort()
        await pass(0)
        expect(l.result()).toEqual(dropped)
        expect(vi.getTimerCount(), `${JSON.stringify(remote)} at ${at}`).toBe(0)
        const asked = s.calls.length
        await pass(20_000)
        expect(s.calls).toHaveLength(asked)
        expect(l.sink.events.map((e) => e.event)).toEqual(['view'])
        expect(feedFailures()).toEqual([])
      }
    }
    feedFailures()
  })

  it('after its cards were shown: the mix is dropped, and finish() still sends its feedView', async () => {
    const s = server({ [FEED]: [100, body(feedFile([1, 2]))] })
    const l = start(CARS, s.fetcher)
    await pass(200)
    ok(l).session.cardViewable('1')
    l.drop.abort()
    await pass(0)
    expect(l.mixed()).toBeNull()
    ok(l).session.finish()
    expect(l.sink.named('feedView')).toHaveLength(1)
  })
})
