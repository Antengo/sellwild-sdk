// Shared fakes for the feed tests (spec/FEED-PARITY.md): a scripted fetcher,
// an event list, storage that can be told to fail. No network, no timers.
// Failures go through logFailure, which test/setup.ts records: a test drains
// them with feedFailures() and checks them.

import * as sdk from '../../src'
import type { ClientFailureEvent, FeedFetcher, FeedStorage, FetchResult, SdkEvent, SellwildConfig, SellwildFeedOptions, SellwildFeedResult, SellwildListing } from '../../src'
import { takeFailureEvents } from './failures'

export { sdk }

export const FEED = 'https://cache.sellwild.com/listings-img-data-sm-avif-examplepub'
export const UID = '2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10'
export const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

export const body = (value: unknown, headers: Record<string, string> = {}): FetchResult => ({ kind: 'body', text: typeof value === 'string' ? value : JSON.stringify(value), headers })
export const http = (status: number): FetchResult => ({ kind: 'http', status })
export const network = (): FetchResult => ({ kind: 'network' })
export const timeout = (): FetchResult => ({ kind: 'timeout' })

/** A feed file of listings with these ids. */
export function feedFile (ids: Array<string | number>, config: Record<string, unknown> = {}, extra: Record<string, Record<string, unknown>> = {}): { result: { rs: SellwildListing[], config: Record<string, unknown> } } {
  return { result: { rs: ids.map((id) => ({ id: String(id), title: `item ${id}`, photos: [{ url: `https://img.example/${id}.jpg` }], ...(extra[id] || {}) }) as unknown as SellwildListing), config } }
}

type Route = FetchResult | FetchResult[] | ((url: string, timeoutMs: number, noCache: boolean) => FetchResult | Promise<FetchResult>)

/** The same extra fields for each of `ids`, as feedFile's `extra`. */
export function sameExtra (ids: readonly string[], fields: Record<string, unknown>): Record<string, Record<string, unknown>> {
  const out: Record<string, Record<string, unknown>> = {}
  for (const id of ids) out[id] = { ...fields }
  return out
}

export interface ScriptedFetcher extends FeedFetcher {
  calls: Array<{ url: string, timeoutMs: number, noCache: boolean }>
  urls: () => string[]
}

/**
 * A fetcher scripted by URL: a value (every call), a list (one per call, the
 * last repeats) or a function. Unknown URLs answer 404. Calls are recorded.
 */
export function scriptedFetcher (routes: Record<string, Route>): ScriptedFetcher {
  const calls: ScriptedFetcher['calls'] = []
  const seen = new Map<string, number>()
  const fetcher = (url: string, timeoutMs: number, noCache: boolean): Promise<FetchResult> => {
    calls.push({ url, timeoutMs, noCache })
    const route = routes[url]
    if (route === undefined) return Promise.resolve(http(404))
    if (typeof route === 'function') return Promise.resolve(route(url, timeoutMs, noCache))
    if (Array.isArray(route)) {
      const n = seen.get(url) || 0
      seen.set(url, n + 1)
      return Promise.resolve(route[Math.min(n, route.length - 1)])
    }
    return Promise.resolve(route)
  }
  return Object.assign(fetcher, { calls, urls: () => calls.map((c) => c.url) })
}

export interface TestStorage extends FeedStorage {
  items: Map<string, string>
}

/** Storage over a map; `failRead` / `failWrite` make it throw (or reject with `async`). */
export function testStorage (initial: Record<string, string> = {}, opts: { failRead?: boolean, failWrite?: boolean, async?: boolean } = {}): TestStorage {
  const items = new Map(Object.entries(initial))
  return {
    items,
    getItem (key) {
      if (opts.failRead) {
        if (opts.async) return Promise.reject(new TypeError('read failed'))
        throw new TypeError('read failed')
      }
      const v = items.has(key) ? items.get(key) : null
      return opts.async ? Promise.resolve(v) : v
    },
    setItem (key, value) {
      if (opts.failWrite) {
        if (opts.async) return Promise.reject(new RangeError('write failed'))
        throw new RangeError('write failed')
      }
      items.set(key, value)
      return opts.async ? Promise.resolve() : undefined
    },
  }
}

export interface EventList {
  (event: SdkEvent): void
  events: SdkEvent[]
  named: (name: string) => SdkEvent[]
}

/** A feed event sink that keeps what it gets. */
export function eventList (): EventList {
  const events: SdkEvent[] = []
  const sink = (e: SdkEvent) => { events.push(e) }
  return Object.assign(sink, { events, named: (name: string) => events.filter((e) => e.event === name) })
}

/** The failures logFailure recorded since the last drain, `code` ones only when given; drains them all. */
export function feedFailures (code?: string): ClientFailureEvent[] {
  return takeFailureEvents().filter((e) => code === undefined || e.action === code)
}

/** The app config's `linkRules` (spec 5) with example hosts and ids, the shape spec/feed-vectors.json uses. */
export const EXAMPLE_LINK_RULES = {
  dealer: { hosts: ['dealer.example'], dataSource: '31', tagParam: 'tag', clickEvent: 'clickDealer' },
  shop: { hosts: ['shop.example'], dataSource: '35', clickUrl: 'https://clicks.example/click?p=100001&a=2000002&url=', productQuery: '' },
}

/** EXAMPLE_LINK_RULES as parsed, for the pure link helpers. */
export const exampleRules = (productQuery = ''): sdk.LinkRules =>
  sdk.parseLinkRules({ ...EXAMPLE_LINK_RULES, shop: { ...EXAMPLE_LINK_RULES.shop, productQuery } })

/** A config as configure() gives it, with remote config values. */
export function config (remote: Record<string, unknown> = {}, extra: Record<string, unknown> = {}): SellwildConfig {
  return { partnerCode: 'examplepub', slug: 'examplepub-app', listingsUrl: FEED, eventsEnabled: true, remote, ...extra } as unknown as SellwildConfig
}

export interface TestOptions extends SellwildFeedOptions {
  fetcher: FeedFetcher
  storage: TestStorage
  sink: EventList
  now: () => number
  delays: number[]
}

/** Options that make a load run with no waits: delays are recorded, time and rng fixed. */
export function options (fetcher: FeedFetcher | null, extra: Partial<TestOptions> = {}): TestOptions {
  const delays: number[] = []
  return {
    fetcher: fetcher || scriptedFetcher({}),
    storage: testStorage(),
    sink: eventList(),
    rng: () => 0,
    now: () => 1_734_400_000_000,
    delay: (ms) => {
      delays.push(ms)
      return Promise.resolve()
    },
    delays,
    ...extra,
  }
}

/** A load that worked, or the test fails. */
export function loadedOk (r: SellwildFeedResult): Extract<SellwildFeedResult, { ok: true }> {
  if (!r.ok) throw new Error(`the feed did not load: ${r.error}`)
  return r
}

/** A load that failed, or the test fails. */
export function loadFailed (r: SellwildFeedResult): Extract<SellwildFeedResult, { ok: false }> {
  if (r.ok) throw new Error('the feed loaded')
  return r
}

export const ids = (listings: readonly SellwildListing[]): string[] => listings.map((l) => String(l.id))
