// The feed loader (spec sections 2, 3, 4, 8, 9): the primary feed and its
// retry, slices and every fallback reason, local cars, sports, mixing, and
// storage failures. Network, storage, time and randomness are fakes.
// Failures go through logFailure; feedFailures() drains what it recorded.

import { describe, expect, it } from 'vitest'
import type { FetchResult, SellwildConfig, SellwildListing } from '../src'
import {
  sdk,
  FEED,
  UID,
  body,
  config,
  feedFailures,
  feedFile,
  http,
  ids,
  loadFailed,
  loadedOk,
  network,
  options,
  sameExtra,
  scriptedFetcher,
  testStorage,
  timeout,
  type TestOptions,
} from './support/feed'
import { setTimingContext } from '../src/timing'
import { resetFailures } from './support/failures'
import { takeTimingEvents } from './support/timing'

const BASE = 'https://cache.sellwild.com'
const MANIFEST = `${BASE}/slices/pubs/examplepub.json`
const SLICES = ['s-a1', 's-b2', 's-c3', 's-d4', 's-e5']
const slice = (id: string) => `${BASE}/slices/${id}-avif`

const withUid = (o: TestOptions) => {
  o.storage.items.set('_sw_uid', UID)
  return o
}

const load = async (cfg: SellwildConfig, o: TestOptions) => loadedOk(await sdk.loadSellwildFeed(cfg, o))

/** A load with its local listings mixed in: `listings` is the list a host shows in the end. */
const loadMixed = async (cfg: SellwildConfig, o: TestOptions) => {
  const r = await load(cfg, o)
  return { ...r, first: r.listings, listings: (await r.mixed) ?? r.listings }
}

// ── Primary feed (section 8) ─────────────────────────────────────────────────

describe('primary feed', () => {
  it('primary feed: listings, feed config and the base tag', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2, 3], { rv: 'r7' })) })
    const r = await load(config(), options(f))
    expect(ids(r.listings)).toEqual(['1', '2', '3'])
    expect(r.session.load.tag).toEqual({ swx: 'base', swr: 'control', swv: 'r7', swc: '' })
    expect(r.session.load.config.rv).toBe('r7')
    expect(f.calls.length).toBe(1)
    expect(f.calls[0].noCache).toBe(false)
    expect(f.calls[0].timeoutMs).toBe(sdk.PRIMARY_TIMEOUT_MS)
    expect(feedFailures()).toEqual([])
  })

  it('primary feed: no listingsUrl reads the general feed', async () => {
    const f = scriptedFetcher({ [sdk.DEFAULT_LISTINGS_URL]: body(feedFile([1])) })
    await load(config({}, { listingsUrl: undefined }), options(f))
    expect(f.urls()).toEqual([sdk.DEFAULT_LISTINGS_URL])
  })

  for (const [name, first] of [['a 503', http(503)], ['no answer', network()], ['a timeout', timeout()], ['a body that is not JSON', body('<html>')]] as Array<[string, FetchResult]>) {
    it(`primary feed: ${name} is retried once after 1000 ms, skipping caches`, async () => {
      const f = scriptedFetcher({ [FEED]: [first, body(feedFile([9]))] })
      const o = options(f)
      const r = await load(config(), o)
      expect(ids(r.listings)).toEqual(['9'])
      expect(o.delays).toEqual([1000])
      expect(f.calls.map((c) => c.noCache)).toEqual([false, true])
      expect(feedFailures()).toEqual([])
    })
  }

  it('primary feed: a 404 is not retried, fails the load and is reported', async () => {
    const f = scriptedFetcher({ [FEED]: http(404) })
    const o = options(f)
    const r = loadFailed(await sdk.loadSellwildFeed(config(), o))
    expect(r.status).toBe(404)
    expect(r.error).toMatch(/HTTP 404/)
    expect(f.calls.length).toBe(1)
    expect(o.delays).toEqual([])
    const [failure, ...more] = feedFailures()
    expect(more).toEqual([])
    expect(failure.action).toBe('listings.fetch.http')
    expect(failure.label).toBe('listings')
    expect(failure.attributes.httpStatus).toBe('404')
    expect(failure.attributes.host).toBe('cache.sellwild.com')
    expect(failure.attributes['ctx.file']).toBe('listings-img-data-sm-avif-examplepub')
  })

  it('primary feed: two misses fail the load with why, reported once with its code', async () => {
    const misses: Array<[FetchResult, RegExp, string]> = [
      [http(502), /HTTP 502/, 'listings.fetch.http'],
      [network(), /No answer/, 'listings.fetch.network'],
      [timeout(), /Timed out/, 'listings.fetch.timeout'],
      [body('{bad'), /not JSON/, 'listings.fetch.parse'],
    ]
    for (const [miss, why, code] of misses) {
      const f = scriptedFetcher({ [FEED]: miss })
      const r = loadFailed(await sdk.loadSellwildFeed(config(), options(f)))
      expect(r.error).toMatch(why)
      expect(f.calls.length).toBe(2)
      expect(feedFailures().map((e) => e.action)).toEqual([code])
    }
  })

  it('primary feed: a body that is not JSON sends the parse error\'s name only', async () => {
    const f = scriptedFetcher({ [FEED]: body('{"secret": tok') })
    loadFailed(await sdk.loadSellwildFeed(config(), options(f)))
    const [failure] = feedFailures('listings.fetch.parse')
    expect(failure.attributes.errName).toBe('SyntaxError')
    expect(JSON.stringify(failure)).not.toContain('secret')
  })

  it('primary feed: JSON with no listings array loads as no listings and is reported', async () => {
    for (const json of [{ result: { config: {} } }, [1, 2], null]) {
      const f = scriptedFetcher({ [FEED]: body(json) })
      const r = await load(config(), options(f))
      expect(r.listings).toEqual([])
      expect(feedFailures().map((e) => e.action)).toEqual(['listings.parse.invalid'])
      resetFailures() // a repeat within a minute would be folded
    }
  })

  it('primary feed: result.listings is read when there is no result.rs; non-objects are dropped', async () => {
    const f = scriptedFetcher({ [FEED]: body({ result: { listings: [{ id: 'a' }, null, 'x', { id: 'b' }], widgetCacheVersionId: 'w9', config: 'no' } }) })
    const r = await load(config(), options(f))
    expect(ids(r.listings)).toEqual(['a', 'b'])
    expect(r.session.load.widgetCacheVersionId).toBe('w9')
    expect(r.session.load.config).toEqual({})
  })

  it('primary feed: a fetcher that throws or rejects reads as no answer, reported with the error', async () => {
    const throwing = () => {
      throw new Error('boom')
    }
    loadFailed(await sdk.loadSellwildFeed(config(), options(throwing)))
    const rejecting = () => Promise.reject(new Error('boom'))
    const r2 = loadFailed(await sdk.loadSellwildFeed(config(), options(rejecting)))
    expect(r2.error).toMatch(/No answer/)
    const failures = feedFailures()
    expect(failures.length).toBeGreaterThanOrEqual(1)
    for (const failure of failures) {
      expect(failure.action).toBe('listings.fetch.network')
      expect(failure.attributes.errName).toBe('Error')
    }
  })

  it('primary feed: never throws, even on a broken config, and reports feed.load.exception', async () => {
    const r = loadFailed(await sdk.loadSellwildFeed(null as unknown as SellwildConfig, options(scriptedFetcher({}))))
    expect(r.error).toMatch(/null/)
    const [failure] = feedFailures('feed.load.exception')
    expect(failure.label).toBe('feed')
    expect(failure.attributes.errName).toBe('TypeError')
  })

  it('primary feed: a load that throws something that is not an Error still answers', async () => {
    const o = options(scriptedFetcher({ [FEED]: body(feedFile([1])) }))
    o.storage.getItem = () => 'x'
    o.storage.setItem = () => undefined
    const cfg = config()
    Object.defineProperty(cfg, 'listingsUrl', {
      get () {
        throw 'not an error' // eslint-disable-line @typescript-eslint/only-throw-error -- a host value that throws a string
      },
    })
    const r = loadFailed(await sdk.loadSellwildFeed(cfg, o))
    expect(r.error).toBe('feed load failed')
    expect(feedFailures().map((e) => e.action)).toEqual(['feed.load.exception'])
  })
})

// ── Slices (section 2) ───────────────────────────────────────────────────────

const slicesRemote = (extra: Record<string, unknown> = {}) => ({ SLICES: true, ...extra })

describe('load times', () => {
  /** Every timing sent, on a clock the test moves. */
  function clock () {
    let t = 0
    setTimingContext({ timingSampleRate: 1, monotonic: () => t })
    return (ms: number) => { t += ms }
  }
  const timings = () => takeTimingEvents().map((e) => [e.action, e.attributes.ms])

  it('times the download and the read of the listings, and reports a download over its budget', async () => {
    const pass = clock()
    const f = scriptedFetcher({ [FEED]: () => { pass(4200); return body(feedFile([1])) } })
    await load(config(), options(f))
    expect(timings()).toEqual([['listings.fetch', '4200'], ['listings.decode', '0']])
    const [slow, ...more] = feedFailures()
    expect(more).toEqual([])
    expect(slow.action).toBe('listings.fetch.slow')
    expect(slow.attributes).toMatchObject({ 'ctx.ms': '4200', 'ctx.budgetMs': '4000' })
  })

  it('a retry counts in the time; a feed with no answer has none, and one that is not JSON has no read time', async () => {
    const pass = clock()
    const answers = [network(), body(feedFile([1]))]
    const f = scriptedFetcher({ [FEED]: () => { pass(100); return answers.shift()! } })
    await load(config(), options(f, { delay: (ms) => { pass(ms); return Promise.resolve() } }))
    expect(timings()).toEqual([['listings.fetch', '1200'], ['listings.decode', '0']])

    loadFailed(await sdk.loadSellwildFeed(config(), options(scriptedFetcher({ [FEED]: network() }))))
    expect(timings()).toEqual([])
    loadFailed(await sdk.loadSellwildFeed(config(), options(scriptedFetcher({ [FEED]: body('<html>') }))))
    expect(timings()).toEqual([['listings.fetch', '0']])
    expect(feedFailures().map((e) => e.action)).toEqual(['listings.fetch.network', 'listings.fetch.parse'])
  })
})

describe('slices', () => {
  it('slices: the reader\'s slice is shown, tagged with its id, the manifest rv and the pub; the feed is never asked for', async () => {
    const f = scriptedFetcher({
      [MANIFEST]: body({ v: 2, rv: 'r12', slices: SLICES }),
      [slice('s-d4')]: body(feedFile([40, 41], { rv: 'file-rv' })),
    })
    const o = withUid(options(f))
    const r = await load(config(slicesRemote()), o)
    expect(ids(r.listings)).toEqual(['40', '41'])
    expect(r.session.load.tag).toEqual({ swx: 'slices', swr: 's-d4', swv: 'r12', swc: 'examplepub' })
    expect(r.session.load.sliceOf(r.listings[0])).toBe('s-d4')
    expect(r.session.load.sliceOf({ title: 'no id' } as unknown as SellwildListing)).toBeNull()
    expect(r.session.load.sliceOf({ id: 'not-here' } as unknown as SellwildListing)).toBeNull()
    expect(feedFailures()).toEqual([])
    expect(f.calls).toEqual([{ url: MANIFEST, timeoutMs: 15000, noCache: false }, { url: slice('s-d4'), timeoutMs: 15000, noCache: false }])
    // The cards' own file gives the config; the mix has nothing to add.
    expect(r.session.load.config).toEqual({ rv: 'file-rv' })
    expect(await r.mixed).toBeNull()
  })

  it('slices: no manifest rv uses the first slice file\'s rv; a webp feed reads webp slices', async () => {
    const webp = 'https://cache.sellwild.com/listings-img-data-sm-examplepub'
    const f = scriptedFetcher({
      [webp]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [`${BASE}/slices/s-d4`]: body(feedFile([40], { rv: 'file-rv' })),
    })
    const r = await load(config(slicesRemote(), { listingsUrl: webp }), withUid(options(f)))
    expect(r.session.load.tag.swv).toBe('file-rv')
    expect(ids(r.listings)).toEqual(['40'])
  })

  it('slices: no rv in the manifest or the slice file is an empty swv', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-d4')]: body({ result: { rs: [{ id: '40' }, { title: 'no id' }] } }),
    })
    const r = await load(config(slicesRemote()), withUid(options(f)))
    expect(r.session.load.tag.swv).toBe('')
    expect(r.listings.length).toBe(2)
  })

  it('slices: SLICE_COUNT mixes the slices, one listing from each in turn, dropping repeats; a missing extra is left out, unreported', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-d4')]: body(feedFile([40, 41, 42])),
      [slice('s-e5')]: body(feedFile([50, 41, 51])),
      [slice('s-a1')]: http(500),
    })
    const o = withUid(options(f))
    const r = await load(config(slicesRemote({ SLICE_COUNT: 3 })), o)
    expect(ids(r.listings)).toEqual(['40', '50', '41', '42', '51'])
    expect(r.listings.map((l) => r.session.load.sliceOf(l))).toEqual(['s-d4', 's-e5', 's-d4', 's-d4', 's-e5'])
    expect(f.urls().filter((u) => u === slice('s-a1'))).toHaveLength(1)
    expect(r.session.load.tag.swr).toBe('s-d4')
    expect(feedFailures()).toEqual([])
  })

  it('slices: an extra slice that is not JSON is left out too, unreported', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-d4')]: body(feedFile([40])),
      [slice('s-e5')]: body('not json'),
    })
    const r = await load(config(slicesRemote({ SLICE_COUNT: 2 })), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['40'])
    expect(feedFailures()).toEqual([])
  })

  it('slices: an extra slice whose fetch rejects is left out too', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-d4')]: body(feedFile([40])),
      [slice('s-e5')]: () => Promise.reject(new Error('gone')),
    })
    const r = await load(config(slicesRemote({ SLICE_COUNT: 2 })), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['40'])
    expect(feedFailures()).toEqual([])
  })

  it('slices: the stored step moves the pick on', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-e5')]: body(feedFile([50])),
    })
    const o = withUid(options(f))
    o.storage.items.set('_sw_slice_step:slices:examplepub', '1')
    const r = await load(config(slicesRemote()), o)
    expect(r.session.load.tag.swr).toBe('s-e5')
  })

  const fallbackCases: Array<[string, Record<string, unknown>, Record<string, FetchResult>, string]> = [
    ['no-code', { partnerCode: 'bad code!' }, {}, ''],
    ['manifest', {}, { [MANIFEST]: http(404) }, 'examplepub.json'],
    ['manifest', {}, { [MANIFEST]: network() }, 'examplepub.json'],
    ['manifest', {}, { [MANIFEST]: body('not json') }, 'examplepub.json'],
    ['manifest', {}, { [MANIFEST]: timeout() }, 'examplepub.json'],
    ['no-slices', {}, { [MANIFEST]: body({ slices: ['BAD', 7] }) }, 'examplepub.json'],
    ['fetch', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: http(404) }, 's-d4-avif'],
    ['fetch', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body('{') }, 's-d4-avif'],
    ['fetch', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: timeout() }, 's-d4-avif'],
    ['fetch', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: network() }, 's-d4-avif'],
    ['empty', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body({ result: { rs: [] } }) }, 's-d4-avif'],
    ['empty', {}, { [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body({ nope: 1 }) }, 's-d4-avif'],
  ]

  for (const [reason, cfg, routes, file] of fallbackCases) {
    it(`slices fallback: ${reason} (${file || 'no file'}) shows the feed, tagged fallback with why, and reports feed.slice.missing once`, async () => {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), ...routes })
      const o = withUid(options(f))
      const r = await load(config(slicesRemote(), cfg), o)
      expect(ids(r.listings)).toEqual(['1', '2'])
      const tag = r.session.load.tag
      expect(tag.swx).toBe('slices')
      expect(tag.swr).toBe('fallback')
      expect(tag.swv).toBe(reason)
      expect(tag.swc).toBe(reason === 'no-code' ? '' : 'examplepub')
      const [failure, ...more] = feedFailures('feed.slice.missing')
      expect(more.length).toBe(0)
      expect(failure.label).toBe('feed')
      expect(failure.attributes['ctx.reason']).toBe(reason)
      expect(failure.attributes.severity).toBe('warn')
      expect(failure.attributes.client).toBe('core')
      if (reason !== 'no-code') expect(failure.attributes['ctx.file']).toBe(file)
      expect('ctx.ms' in failure.attributes).toBe(reason === 'manifest' || reason === 'fetch')
      expect(f.urls().filter((u) => u === FEED)).toHaveLength(1)
    })
  }

  it('slices: no answer is asked for once more at once, past the caches; an HTTP error, bad JSON and a time-out are not', async () => {
    const again: Array<[FetchResult, boolean]> = [[network(), true], [http(503), false], [body('{cut'), false], [timeout(), false]]
    for (const [miss, retried] of again) {
      for (const url of [MANIFEST, slice('s-d4')]) {
        const f = scriptedFetcher({
          [FEED]: body(feedFile([1])),
          [MANIFEST]: body({ slices: SLICES }),
          [slice('s-d4')]: body(feedFile([40])),
          [url]: [miss, url === MANIFEST ? body({ slices: SLICES }) : body(feedFile([40]))],
        })
        const o = withUid(options(f))
        const r = await load(config(slicesRemote()), o)
        const asked = f.calls.filter((c) => c.url === url).map((c) => c.noCache)
        expect(asked, `${miss.kind} for ${url}`).toEqual(retried ? [false, true] : [false])
        expect(ids(r.listings), `${miss.kind} for ${url}`).toEqual(retried ? ['40'] : ['1'])
        expect(o.delays).toEqual([])
        expect(feedFailures('feed.slice.missing')).toHaveLength(retried ? 0 : 1)
        resetFailures()
      }
    }
  })

  it('slices fallback: an HTTP miss carries its status; a body that is not JSON only the error\'s name', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: [http(503), body('{"secret": tok')] })
    await load(config(slicesRemote()), withUid(options(f)))
    expect(feedFailures('feed.slice.missing')[0].attributes.httpStatus).toBe('503')
    resetFailures()
    await load(config(slicesRemote()), withUid(options(f)))
    const [failure] = feedFailures('feed.slice.missing')
    expect(failure.attributes.errName).toBe('SyntaxError')
    expect(JSON.stringify(failure)).not.toContain('secret')
  })

  it('slices: an app\'s fetcher that gives no headers still shows them; the reader\'s state is just not known', async () => {
    const bare = (value: unknown): FetchResult => ({ kind: 'body', text: JSON.stringify(value) } as FetchResult)
    const f = scriptedFetcher({ [MANIFEST]: bare({ slices: SLICES }), [slice('s-d4')]: bare(feedFile([40])) })
    const r = await load(config(slicesRemote()), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['40'])
    expect(r.session.load.state).toBeNull()
  })

  it('slices: when they miss and the feed fails too, the load fails with the feed\'s reason', async () => {
    const f = scriptedFetcher({ [FEED]: http(404), [MANIFEST]: http(404) })
    const r = loadFailed(await sdk.loadSellwildFeed(config(slicesRemote()), withUid(options(f))))
    expect(r.status).toBe(404)
    expect(r.dropped).toBeUndefined()
    expect(feedFailures().map((e) => e.action).sort()).toEqual(['feed.slice.missing', 'listings.fetch.http'])
  })

  it('slices: a random number source that throws is a miss, reported with the error; the feed is shown', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: body({ slices: SLICES }) })
    const steps = new sdk.SliceSteps(testStorage())
    const rng = () => { throw new RangeError('no luck') }
    const loader = new sdk.FeedLoader({ fetcher: f, steps, readerId: null, rng })
    const r = await loader.load(config(slicesRemote({ SLICES_SHARE: 100 })))
    expect(r.ok && r.load.tag.swv).toBe('empty')
    const [failure] = feedFailures('feed.slice.missing')
    expect(failure.attributes.errName).toBe('RangeError')
  })

  it('slices: a reader on the other side of SLICES_SHARE gets the plain feed: base, untagged, nothing asked or reported', async () => {
    const routes = { [FEED]: body(feedFile([1], { rv: 'r7' })), [MANIFEST]: body({ slices: SLICES }), [slice('s-d4')]: body(feedFile([40])) }
    // Where UID falls, 0 to 99.
    const place = sdk.fnv1a32(`${UID}:slices-share`) % 100
    for (const [share, on] of [[0, false], [place, false], [place + 1, true], [100, true], ['half', true], [undefined, true]] as Array<[unknown, boolean]>) {
      const f = scriptedFetcher(routes)
      const r = await load(config(slicesRemote({ SLICES_SHARE: share })), withUid(options(f)))
      expect(r.session.load.tag, String(share)).toEqual(on ? { swx: 'slices', swr: 's-d4', swv: '', swc: 'examplepub' } : { swx: 'base', swr: 'control', swv: 'r7', swc: '' })
      if (!on) expect(f.urls()).toEqual([FEED])
    }
    expect(feedFailures()).toEqual([])
  })

  it('slices: a reader with no id is placed by one random number for the whole app run', async () => {
    sdk.resetAppRollForTests()
    const sideOf = async (roll: number) => {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: body({ slices: ['s-a1'] }), [slice('s-a1')]: body(feedFile([40])) })
      const loader = new sdk.FeedLoader({ fetcher: f, steps: new sdk.SliceSteps(null), readerId: null, rng: () => roll })
      const r = await loader.load(config(slicesRemote({ SLICES_SHARE: 50 })))
      return r.ok && r.load.tag.swx
    }
    expect(await sideOf(0.4)).toBe('slices')
    // Another number now, and the same side: the first one stands.
    expect(await sideOf(0.9)).toBe('slices')
    sdk.resetAppRollForTests()
    expect(await sideOf(0.5)).toBe('base')
    expect(await sideOf(0.1)).toBe('base')
    sdk.resetAppRollForTests()
    expect(sdk.appRoll()).toBeGreaterThanOrEqual(0)
    expect(sdk.appRoll()).toBeLessThan(1)
    sdk.resetAppRollForTests()
  })

  it('slices fallback: a miss carries how long the request waited', async () => {
    let t = 1000
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: () => {
        t += 1500
        return timeout()
      },
    })
    const o = withUid(options(f, { now: () => t }))
    await sdk.loadSellwildFeed(config(slicesRemote()), o)
    expect(feedFailures('feed.slice.missing')[0].attributes['ctx.ms']).toBe('1500')
  })

  it('slices: off unless SLICES is on', async () => {
    for (const value of [undefined, false, 'off', ' No ', '0', 0, null, '']) {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1])) })
      const r = await load(config({ SLICES: value }), options(f))
      expect(r.session.load.tag.swx).toBe('base')
      expect(f.urls()).toEqual([FEED])
    }
  })

  it('slices: on for true, a non-zero number or any text that is not an off-word', async () => {
    for (const value of [true, 1, 2, 'on', ' Yes ', 'enabled']) {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1])), [MANIFEST]: http(404) })
      const r = await load(config({ SLICES: value }), withUid(options(f)))
      expect(r.session.load.tag.swx).toBe('slices')
      expect(feedFailures('feed.slice.missing').length).toBe(1)
      resetFailures() // a repeat within a minute would be folded
    }
  })
})

// ── Steps and storage (words 5, section 9) ───────────────────────────────────

describe('steps and storage', () => {
  it('steps: a slice moves the reader on once, the first time one of its cards is viewable', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-d4')]: body(feedFile([40, 41])),
    })
    const o = withUid(options(f))
    const r = await load(config(slicesRemote()), o)
    r.session.cardViewable(r.listings[0])
    r.session.cardViewable(r.listings[1])
    await new Promise((resolve) => { setTimeout(resolve, 0) })
    expect(o.storage.items.get('_sw_slice_step:slices:examplepub')).toBe('1')
  })

  it('steps: the count wraps at 1e9', async () => {
    const storage = testStorage({ '_sw_slice_step:k': '999999999' })
    const steps = new sdk.SliceSteps(storage)
    const [picked] = await steps.pickSlices('k', ['s-a1', 's-b2'], UID, 1, () => 0)
    await steps.noteSeen(picked)
    expect(storage.items.get('_sw_slice_step:k')).toBe('0')
  })

  it('steps: only a picked slice moves the reader on', async () => {
    const storage = testStorage()
    const steps = new sdk.SliceSteps(storage)
    await steps.pickSlices('k', SLICES, UID, 1, () => 0)
    await steps.noteSeen('s-a1')
    expect(storage.items.size).toBe(0)
  })

  it('steps: a bad stored step reads as 0', async () => {
    for (const v of ['-3', '1.5', 'x', '']) {
      const steps = new sdk.SliceSteps(testStorage({ '_sw_slice_step:k': v }))
      expect(await steps.readStep('k')).toBe(0)
    }
  })

  it('steps: no storage reads 0 and keeps nothing', async () => {
    const steps = new sdk.SliceSteps(null)
    expect(await steps.readStep('k')).toBe(0)
    const [picked] = await steps.pickSlices('k', SLICES, UID, 1, () => 0)
    await steps.noteSeen(picked)
    expect(feedFailures()).toEqual([])
  })

  it('steps: no reader id starts at random and keeps no place', async () => {
    const storage = testStorage()
    const steps = new sdk.SliceSteps(storage)
    expect(await steps.pickSlices('k', SLICES, null, 1, () => 0.5)).toEqual(['s-c3'])
    await steps.noteSeen('s-c3')
    expect(storage.items.size).toBe(0)
    expect(await steps.pickNumberedFile('k', 100, '', () => 'tx-1', () => 0.5)).toBe(51)
  })

  it('steps: a numbered file with a reader id is picked once, and none for no files', async () => {
    const storage = testStorage({ '_sw_slice_step:k': '2' })
    const steps = new sdk.SliceSteps(storage)
    const n = await steps.pickNumberedFile('k', 100, UID, (k) => `tx-${k}`, () => 0)
    expect(n).toBe(1 + ((sdk.sliceStart(100, UID) + 2) % 100))
    expect(await steps.pickNumberedFile('k', 100, UID, (k) => `tx-${k}`, () => 0)).toBe(n)
    expect(await steps.pickNumberedFile('k', 100, UID, () => null, () => 0)).toBe(n)
    expect(await steps.pickNumberedFile('k', 0, UID, () => 'x', () => 0)).toBe(1)
    await steps.noteSeen(`tx-${n}`)
    expect(storage.items.get('_sw_slice_step:k')).toBe('3')
  })

  for (const async of [false, true]) {
    it(`storage: a ${async ? 'rejecting' : 'throwing'} read is reported and reads as 0; a failing write is reported`, async () => {
      const bad = new sdk.SliceSteps(testStorage({}, { failRead: true, async }))
      expect(await bad.pickSlices('k', SLICES, UID, 1, () => 0)).toEqual(['s-d4'])
      const read = feedFailures('storage.read.exception')
      expect(read.length).toBe(1)
      expect(read[0].label).toBe('storage')
      expect(read[0].attributes['ctx.op']).toBe('slice_step')
      expect(read[0].attributes.errName).toBe('TypeError')

      const noWrite = new sdk.SliceSteps(testStorage({}, { failWrite: true, async }))
      await noWrite.pickSlices('k', SLICES, UID, 1, () => 0)
      await noWrite.noteSeen('s-d4')
      const write = feedFailures('storage.write.exception')
      expect(write.length).toBe(1)
      expect(write[0].attributes.errName).toBe('RangeError')
    })
  }

  it('storage: a feed load with broken storage still loads, and says so', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1])),
      [MANIFEST]: body({ slices: SLICES }),
      [slice('s-d4')]: body(feedFile([40])),
    })
    const o = options(f, { storage: testStorage({}, { failRead: true, failWrite: true }) })
    const r = await load(config(slicesRemote()), o)
    expect(r.uid).toMatch(/^[0-9a-f-]{36}$/)
    expect(feedFailures('storage.read.exception').length).toBeGreaterThanOrEqual(1)
  })
})

// ── Local cars (section 3) ───────────────────────────────────────────────────

const LANE = 'examplecars'
const CAR_MANIFEST = `${BASE}/vehicles/${LANE}/states/tx.json`
const CAR_SLICES = ['examplecars-tx-a', 'examplecars-tx-b', 'examplecars-tx-c', 'examplecars-tx-d', 'examplecars-tx-e']
const carSlice = (id: string) => `${BASE}/vehicles/${LANE}/s/${id}.json`
const carsRemote = (percent = 50) => ({ LOCAL_CAR_LANES: [{ lane: LANE, percent }] })
const carFile = (prefix: string, n: number) => {
  const carIds = Array.from({ length: n }, (_, i) => `${prefix}${i}`)
  return feedFile(carIds, {}, sameExtra(carIds, { locationText: 'Austin, TX' }))
}
const numberedCars = (n: number | null) => `${BASE}/vehicles/${LANE}/vehicles-img-data-sm-tx-${n}.json`

describe('local cars', () => {
  it('cars: the reader\'s car slice goes in at every Nth place, never replacing a feed listing', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2, 3, 4])),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'TX', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 3)),
    })
    const o = withUid(options(f))
    const r = await loadMixed(config(carsRemote(50), { geo: { state: 'tx' } }), o)
    expect(ids(r.listings)).toEqual(['1', 'c0', '2', 'c1', '3', 'c2', '4'])
    const l = r.session.load
    expect(l.localTagOf(r.listings[1])).toEqual({ kind: 'cars', file: 'examplecars-tx-d' })
    expect(l.localTagOf(r.listings[0])).toBeNull()
    expect(l.sliceReads).toEqual({ cars: 'ok' })
    expect(l.state).toBe('TX')
    expect(l.hasCarLanes).toBe(true)
    expect(f.calls.filter((c) => c.url.includes('/vehicles/')).every((c) => c.timeoutMs === 1000)).toBe(true)
    expect(r.session.look(r.listings[1])).toEqual({ carLook: true, place: 'Austin, TX' })
    expect(r.session.look(r.listings[0])).toEqual({ carLook: false, place: null })
    // A copy of a car (another object, same id) still finds its file; one with no id finds none.
    expect(l.localTagOf({ ...r.listings[1] })).toEqual({ kind: 'cars', file: 'examplecars-tx-d' })
    expect(l.localTagOf({ title: 'no id' } as unknown as SellwildListing)).toBeNull()
    expect(l.stepFileOf({ ...r.listings[1] })).toBe('examplecars-tx-d')
    expect(l.stepFileOf(r.listings[0])).toBeNull()
    expect(l.stepFileOf({ title: 'no id' } as unknown as SellwildListing)).toBeNull()
  })

  it('cars: the state comes from the feed\'s CloudFront region header when the host has none', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2]), { 'cloudfront-viewer-country-region': 'TX' }),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
    })
    const r = await loadMixed(config(carsRemote(50)), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['1', 'c0', '2'])
  })

  it('cars: the host\'s geoState wins', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2]), { 'cloudfront-viewer-country-region': 'OR' }),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
    })
    const r = await loadMixed(config(carsRemote(50)), withUid(options(f, { geoState: () => Promise.resolve('TX') })))
    expect(ids(r.listings)).toEqual(['1', 'c0', '2'])
    const plain = await loadMixed(config(carsRemote(50)), withUid(options(f, { geoState: 'TX' })))
    expect(ids(plain.listings)).toEqual(['1', 'c0', '2'])
  })

  it('cars: a geoState callback that throws is reported, and the feed\'s state is used', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2]), { 'cloudfront-viewer-country-region': 'TX' }),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
    })
    const geoState = () => {
      throw new Error('no location')
    }
    const r = await loadMixed(config(carsRemote(50)), withUid(options(f, { geoState })))
    expect(ids(r.listings)).toEqual(['1', 'c0', '2'])
    const [failure] = feedFailures('feed.load.exception')
    expect(failure.label).toBe('geo')
    expect(failure.attributes.severity).toBe('warn')
    expect(failure.attributes['ctx.step']).toBe('geo')
  })

  it('cars: a blank geoState reads as none', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])) })
    const r = await loadMixed(config(carsRemote(50)), withUid(options(f, { geoState: '  ' })))
    expect(ids(r.listings)).toEqual(['1', '2'])
  })

  it('cars: no state, no cars', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])) })
    const r = await loadMixed(config(carsRemote(50)), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['1', '2'])
    expect(f.urls()).toEqual([FEED])
    expect(r.session.load.moreCars).toBeNull()
  })

  const carFallbacks: Array<[string, Record<string, FetchResult>, string | null]> = [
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
    it(`cars fallback: ${why} reads this hour's numbered file${failure ? ` and reports ${failure}` : ''}`, async () => {
      const o = withUid(options(null))
      const n = sdk.rotationSlice(80, UID, o.now())
      const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), ...routes, [numberedCars(n)]: body(carFile('n', 1)) })
      o.fetcher = f
      const r = await loadMixed(config(carsRemote(50), { geo: { state: 'TX' } }), o)
      expect(ids(r.listings)).toEqual(['1', 'n0', '2'])
      expect(r.session.load.localTagOf(r.listings[1])).toEqual({ kind: 'cars', file: `examplecars-tx-${n}` })
      expect(r.session.load.sliceReads).toEqual({ cars: why })
      const reported = feedFailures().filter((e) => e.action.startsWith('localized.'))
      if (failure) {
        expect(reported.length).toBe(1)
        expect(reported[0].action).toBe(failure)
        expect(reported[0].attributes['ctx.kind']).toBe('cars')
        if (failure === 'localized.slice.http') expect(reported[0].attributes.httpStatus).toBeTruthy()
      } else {
        expect(reported.length).toBe(0)
      }
    })
  }

  it('cars fallback: a numbered file that fails too leaves the feed as it was', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [CAR_MANIFEST]: http(404) })
    const r = await loadMixed(config(carsRemote(50), { geo: { state: 'TX' } }), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['1', '2'])
    expect(feedFailures()).toEqual([])
  })

  it('cars: a car already in the feed is not shown twice', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile(['c0', 2, 3])),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 2)),
    })
    const r = await loadMixed(config(carsRemote(50), { geo: { state: 'TX' } }), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['c0', 'c1', '2', '3'])
    expect(new Set(ids(r.listings)).size).toBe(r.listings.length)
  })

  it('cars: moreCars fetches the next 2 slices once, tagged with their own ids', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2])),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
      [carSlice('examplecars-tx-e')]: body(carFile('e', 1)),
      [carSlice('examplecars-tx-a')]: body(carFile('a', 1)),
    })
    const r = await loadMixed(config(carsRemote(50), { geo: { state: 'TX' } }), withUid(options(f)))
    const before = f.calls.length
    const moreCars = r.session.load.moreCars
    if (!moreCars) throw new Error('no moreCars')
    const more = await moreCars()
    await moreCars()
    expect(ids(more)).toEqual(['e0', 'a0'])
    expect(f.calls.length - before).toBe(2)
    expect(r.session.load.localTagOf(more[0])).toEqual({ kind: 'cars', file: 'examplecars-tx-e' })
    expect(f.urls().filter((u) => u === CAR_MANIFEST).length).toBe(1)
  })

  it('cars: with no manifest, moreCars reads the 2 numbered files after this hour\'s', async () => {
    const o = withUid(options(null))
    const n = sdk.rotationSlice(80, UID, o.now())
    const [n1, n2] = sdk.nextSlices(n, 80, 2)
    o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1])), [numberedCars(n)]: body(carFile('n', 1)), [numberedCars(n1)]: body(carFile('x', 1)), [numberedCars(n2)]: http(404) })
    const r = await loadMixed(config(carsRemote(100), { geo: { state: 'TX' } }), o)
    const moreCars = r.session.load.moreCars
    if (!moreCars) throw new Error('no moreCars')
    const more = await moreCars()
    expect(ids(more)).toEqual(['x0'])
    expect(r.session.load.localTagOf(more[0])).toEqual({ kind: 'cars', file: `examplecars-tx-${n1}` })
  })

  it('cars: with no reader id there is no hour\'s file, so no numbered fallback', async () => {
    const o = options(null, { storage: testStorage() })
    o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [CAR_MANIFEST]: http(404) })
    const steps = new sdk.SliceSteps(o.storage)
    const loader = new sdk.FeedLoader({ fetcher: o.fetcher, steps, readerId: null, rng: () => 0, now: o.now, delay: o.delay })
    const cars = sdk.localCarsIntegration([{ lane: LANE, percent: 50 }], () => 0)
    if (!cars) throw new Error('no cars')
    const side = loader.carSide({ ...cars, slices: 1 }, 'TX')
    expect(await side.first()).toEqual({ list: null, arm: null })
    expect(await side.more()).toEqual([])
  })

  it('cars: a step store that throws on read is reported, and the car slice still shows', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2])),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
    })
    const o = withUid(options(f))
    o.storage = testStorage({ _sw_uid: UID }, {})
    const original = o.storage.getItem.bind(o.storage)
    o.storage.getItem = (key) => {
      if (key.startsWith('_sw_slice_step:')) throw new Error('x')
      return original(key)
    }
    const r = await loadMixed(config(carsRemote(50), { geo: { state: 'TX' } }), o)
    expect(ids(r.listings)).toEqual(['1', 'c0', '2'])
    expect(feedFailures('storage.read.exception').length).toBe(1)
  })

  it('cars: a slice read that throws is reported once as localized.slice.exception; the hour\'s file shows, and the next two are the extras', async () => {
    const o = withUid(options(null))
    const n = sdk.rotationSlice(80, UID, o.now()) as number
    const next = sdk.nextSlices(n, 80, 2)
    o.fetcher = scriptedFetcher({
      [FEED]: body(feedFile([1, 2])),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [numberedCars(n)]: body(carFile('n', 1)),
      [numberedCars(next[0])]: body(carFile('m', 1)),
      [numberedCars(next[1])]: body(carFile('o', 1)),
    })
    const steps = new sdk.SliceSteps(o.storage)
    steps.pickSlices = () => Promise.reject(new RangeError('picks broke'))
    const loader = new sdk.FeedLoader({ fetcher: o.fetcher, steps, readerId: UID, rng: () => 0, now: o.now, delay: o.delay })
    const cars = sdk.localCarsIntegration([{ lane: LANE, percent: 50 }], () => 0)
    if (!cars) throw new Error('no cars')
    const side = loader.carSide(cars, 'TX')
    expect((await side.first()).arm).toBe(`examplecars-tx-${n}`)
    expect((await side.more()).map((f) => f.arm)).toEqual(next.map((k) => `examplecars-tx-${k}`))
    const [failure, ...more] = feedFailures('localized.slice.exception')
    expect(more).toEqual([])
    expect(failure.attributes['ctx.kind']).toBe('cars')
    expect(failure.attributes.errName).toBe('RangeError')
  })

  it('cars: a lane setting that is not on adds nothing', async () => {
    for (const value of [[], 'not json', [{ lane: 'Bad Lane', percent: 10 }], [{ lane: LANE, percent: 0 }]]) {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1])) })
      const r = await loadMixed(config({ LOCAL_CAR_LANES: value }, { geo: { state: 'TX' } }), options(f))
      expect(r.session.load.hasCarLanes).toBe(false)
      expect(f.urls()).toEqual([FEED])
    }
  })
})

// ── Local files: what a file of ours that answered wrong reports ─────────────

describe('local files', () => {
  const sportsState = `https://cache.sellwild.com/other-tx.json`
  const otherRemote = { LOCALIZED_LISTINGS: { baseUrl: 'https://cache.sellwild.com/', urlTemplate: 'other-{state}.json', frequency: 50 } }
  const cases: Array<[string, FetchResult, string | null, Record<string, string>]> = [
    ['a 500', http(500), 'localized.fetch.http', { httpStatus: '500' }],
    ['a 404', http(404), null, {}],
    ['a 403', http(403), null, {}],
    ['no answer', network(), 'localized.fetch.network', {}],
    ['a timeout', timeout(), null, {}],
    ['a body that is not JSON', body('<html>'), 'localized.fetch.parse', { errName: 'SyntaxError' }],
  ]
  for (const [name, result, code, attributes] of cases) {
    it(`local file: ${name} leaves the feed as it was${code ? ` and reports ${code}` : ', unreported'}`, async () => {
      const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [sportsState]: result })
      const r = await loadMixed(config(otherRemote, { geo: { state: 'TX' } }), withUid(options(f)))
      expect(ids(r.listings)).toEqual(['1', '2'])
      const reported = feedFailures()
      if (!code) {
        expect(reported).toEqual([])
        return
      }
      expect(reported.map((e) => e.action)).toEqual([code])
      expect(reported[0].label).toBe('localized')
      expect(reported[0].attributes.severity).toBe('warn')
      expect(reported[0].attributes['ctx.file']).toBe('other-tx.json')
      expect(reported[0].attributes).toMatchObject(attributes)
    })
  }

  it('local file: JSON with no result.rs list is reported as localized.parse.invalid', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [sportsState]: body({ result: {} }) })
    const r = await loadMixed(config(otherRemote, { geo: { state: 'TX' } }), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['1', '2'])
    expect(feedFailures().map((e) => e.action)).toEqual(['localized.parse.invalid'])
  })
})

// ── Sports (section 4) ───────────────────────────────────────────────────────

const SPORTS_BASE = 'https://cache.sellwild.com/'
const sportsRemote = (extra: Record<string, unknown> = {}) => ({ LOCALIZED_LISTINGS: { baseUrl: SPORTS_BASE, urlTemplate: 'sports-img-data-sm-{state}.json', frequency: 50, ...extra } })
const SPORTS_MANIFEST = `${SPORTS_BASE}sports-slices/states/tx.json`
const sportsSlice = (id: string) => `${SPORTS_BASE}sports-slices/s/${id}.json`

describe('sports', () => {
  it('sports: the reader\'s sports slice is shuffled in, every Nth, nothing replaced', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2, 3])),
      [SPORTS_MANIFEST]: body({ v: 1, lane: 'sports', state: 'TX', slices: ['sports-tx-1', 'sports-tx-2', 'sports-tx-3', 'sports-tx-4', 'sports-tx-5'] }),
      [sportsSlice('sports-tx-4')]: body(feedFile(['s0', 's1'])),
    })
    const r = await loadMixed(config(sportsRemote(), { geo: { state: 'TX' } }), withUid(options(f)))
    // rng 0 shuffles [s0, s1] to [s1, s0].
    expect(ids(r.listings)).toEqual(['1', 's1', '2', 's0', '3'])
    expect(r.session.load.localTagOf(r.listings[1])).toEqual({ kind: 'local', file: 'sports-tx-4' })
    expect(r.session.load.sliceReads).toEqual({ local: 'ok' })
  })

  it('sports fallback: the numbered file at the reader\'s place, then the state file', async () => {
    const o = withUid(options(null))
    const n = 1 + (sdk.sliceStart(100, UID) % 100)
    const numbered = `${SPORTS_BASE}sports-img-data-sm-tx-${n}.json`
    o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [numbered]: body(feedFile(['s0'])) })
    const r = await loadMixed(config(sportsRemote(), { geo: { state: 'TX' } }), o)
    expect(ids(r.listings)).toEqual(['1', 's0', '2'])
    expect(r.session.load.localTagOf(r.listings[1])).toEqual({ kind: 'local', file: `tx-${n}` })
    expect(r.session.load.sliceReads).toEqual({ local: 'm404' })

    const o2 = withUid(options(null))
    o2.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}sports-img-data-sm-tx.json`]: body(feedFile(['st'])) })
    const r2 = await loadMixed(config(sportsRemote(), { geo: { state: 'TX' } }), o2)
    expect(ids(r2.listings)).toEqual(['1', 'st', '2'])
    expect(r2.session.load.localTagOf(r2.listings[1])).toEqual({ kind: 'local', file: 'tx' })
  })

  it('sports: with slices set, the last fallback is this hour\'s numbered state file', async () => {
    const o = withUid(options(null))
    const n = sdk.rotationSlice(10, UID, o.now())
    o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}sports-img-data-sm-tx-${n}.json`]: body(feedFile(['h'])) })
    const r = await loadMixed(config(sportsRemote({ slices: 10 }), { geo: { state: 'TX' } }), o)
    expect(ids(r.listings)).toEqual(['1', 'h', '2'])
    expect(r.session.load.localTagOf(r.listings[1])).toEqual({ kind: 'local', file: `tx-${n}` })
  })

  it('sports: a slice read that throws is reported, and the state file shows', async () => {
    const o = withUid(options(null))
    o.fetcher = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}sports-img-data-sm-tx.json`]: body(feedFile(['st'])) })
    const steps = new sdk.SliceSteps(o.storage)
    steps.pickNumberedFile = () => Promise.reject(new RangeError('steps broke'))
    const loader = new sdk.FeedLoader({ fetcher: o.fetcher, steps, readerId: UID, rng: () => 0, now: o.now, delay: o.delay })
    const localized = sdk.resolveLocalizedListings(config(sportsRemote()))
    if (!localized) throw new Error('no localized')
    const file = await loader.stateSide(localized, 'TX')
    expect(file).toEqual({ list: [expect.objectContaining({ id: 'st' })], arm: 'tx' })
    const [failure] = feedFailures('localized.slice.exception')
    expect(failure.attributes['ctx.kind']).toBe('local')
  })

  it('sports: another localized template reads its state file only', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1, 2])), [`${SPORTS_BASE}other-tx.json`]: body(feedFile(['o'])) })
    const r = await loadMixed(config({ LOCALIZED_LISTINGS: JSON.stringify({ baseUrl: SPORTS_BASE, urlTemplate: 'other-{state}.json', frequency: 50 }) }, { geo: { state: 'TX' } }), withUid(options(f)))
    expect(ids(r.listings)).toEqual(['1', 'o', '2'])
    expect(r.session.load.sliceReads).toEqual({})
  })

  it('sports and cars: sports go in first, then cars', async () => {
    const f = scriptedFetcher({
      [FEED]: body(feedFile([1, 2, 3, 4])),
      [`${SPORTS_BASE}sports-img-data-sm-tx.json`]: body(feedFile(['s'])),
      [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: CAR_SLICES }),
      [carSlice('examplecars-tx-d')]: body(carFile('c', 1)),
    })
    const remote = { ...sportsRemote(), ...carsRemote(25) }
    const r = await loadMixed(config(remote, { geo: { state: 'TX' } }), withUid(options(f)))
    const sportsFirst = sdk.insertEveryNth(['1', '2', '3', '4'], ['s'], 2, (s) => s)
    expect(ids(r.listings)).toEqual(sdk.insertEveryNth(sportsFirst, ['c0'], 4, (s) => s))
    expect(r.session.load.state).toBe('TX')
  })

  it('sports: frequency 0 or no state reads nothing', async () => {
    const f = scriptedFetcher({ [FEED]: body(feedFile([1])) })
    await sdk.loadSellwildFeed(config(sportsRemote({ frequency: 0 }), { geo: { state: 'TX' } }), options(f))
    const r = await loadMixed(config(sportsRemote()), options(f))
    expect(f.urls()).toEqual([FEED, FEED])
    expect(r.session.load.state).toBeNull()
  })
})

// ── Lists that change between loads (sections 2.3, 3.4, 4.1) ─────────────────

describe('lists of slices that change between loads', () => {
  // UID starts at 0 of 3 and of 1, at 1 of 2.
  const lists: Array<[string, string[], string, number]> = [
    ['three', ['a1', 'b2', 'c3'], 'a1', 0],
    ['the same three in another order', ['c3', 'a1', 'b2'], 'c3', 0],
    ['a shorter list', ['b2', 'a1'], 'a1', 0],
    ['one new slice', ['z9'], 'z9', 0],
    ['a shorter list, one slice seen', ['b2', 'a1'], 'b2', 1],
    ['one slice, more seen than it holds', ['z9'], 'z9', 250],
  ]

  it('feed, car and sports slices follow each load\'s list, its order and its length', async () => {
    const storage = testStorage({ _sw_uid: UID })
    const carKey = `_sw_slice_step:${LANE}:tx`
    for (const [name, list, want, step] of lists) {
      for (const key of ['_sw_slice_step:slices:examplepub', carKey, '_sw_slice_step:sports:tx']) storage.items.set(key, String(step))
      const f = scriptedFetcher({
        [FEED]: body(feedFile([1, 2, 3, 4])),
        [MANIFEST]: body({ slices: list.map((id) => `s-${id}`) }),
        [CAR_MANIFEST]: body({ v: 1, lane: LANE, state: 'tx', slices: list.map((id) => `car-${id}`) }),
        [`${BASE}/sports-slices/states/tx.json`]: body({ v: 1, lane: 'sports', state: 'tx', slices: list.map((id) => `sport-${id}`) }),
        [slice(`s-${want}`)]: body(feedFile([10, 11, 12, 13])),
        [carSlice(`car-${want}`)]: body(carFile('c', 1)),
        [`${BASE}/sports-slices/s/sport-${want}.json`]: body(feedFile(['p1'])),
      })
      const remote = { SLICES: true, ...carsRemote(), LOCALIZED_LISTINGS: { baseUrl: `${BASE}/`, urlTemplate: sdk.SPORTS_TEMPLATE, frequency: 50 } }
      const l = (await loadMixed(config(remote, { geo: { state: 'TX' } }), options(f, { storage }))).session.load
      expect(l.tag.swr, name).toBe(`s-${want}`)
      expect(l.sliceReads, name).toEqual({ cars: 'ok', local: 'ok' })
    }
    expect(feedFailures()).toEqual([])
  })
})

// ── What a new load is for ───────────────────────────────────────────────────

describe('feedRemoteKey', () => {
  const remote = { SLICES: true, SLICES_SHARE: 50, SLICE_COUNT: 2, LOCAL_CAR_LANES: [{ lane: LANE, percent: 10 }], LOCALIZED_LISTINGS: { baseUrl: BASE }, linkRules: { dealer: { hosts: ['dealer.example'] } } }

  it('is the same for a new object with the same content, and for a key the feed does not read', () => {
    const copy = JSON.parse(JSON.stringify(remote)) as typeof remote
    expect(sdk.feedRemoteKey(copy)).toBe(sdk.feedRemoteKey(remote))
    expect(sdk.feedRemoteKey({ ...remote, AD_REFRESH_MAX: 9 })).toBe(sdk.feedRemoteKey(remote))
    // The session takes a new tag as it is (FeedSession.update).
    expect(sdk.feedRemoteKey({ ...remote, BH_TAG: 'bh-20' })).toBe(sdk.feedRemoteKey(remote))
    expect(sdk.feedRemoteKey(undefined)).toBe(sdk.feedRemoteKey({}))
  })

  it('changes with each value a load reads', () => {
    for (const key of Object.keys(remote)) expect(sdk.feedRemoteKey({ ...remote, [key]: null }), key).not.toBe(sdk.feedRemoteKey(remote))
  })
})
