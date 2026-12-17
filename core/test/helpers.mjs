// Shared fakes for the feed tests: a scripted fetcher, an event list, storage
// that can be told to fail. No network, no timers.

import { createRequire } from 'node:module'

export const sdk = createRequire(import.meta.url)('../dist/index.js')

export const FEED = 'https://cache.sellwild.com/listings-img-data-sm-avif-examplepub'
export const UID = '2f1c6a0e-8f4b-4c3e-9d2a-1b7e5c9a3f10'

export const body = (value, headers = {}) => ({ kind: 'body', text: typeof value === 'string' ? value : JSON.stringify(value), headers })
export const http = (status) => ({ kind: 'http', status })
export const network = () => ({ kind: 'network' })
export const timeout = () => ({ kind: 'timeout' })

/** A feed file of listings with these ids. */
export function feedFile (ids, config = {}, extra = {}) {
  return { result: { rs: ids.map((id) => ({ id: String(id), title: `item ${id}`, photos: [{ url: `https://img.example/${id}.jpg` }], ...(extra[id] || {}) })), config } }
}

/**
 * A fetcher scripted by URL: a value (every call), a list (one per call, the
 * last repeats) or a function. Unknown URLs answer 404. Calls are recorded.
 */
export function scriptedFetcher (routes) {
  const calls = []
  const seen = new Map()
  const fetcher = async (url, timeoutMs, noCache) => {
    calls.push({ url, timeoutMs, noCache })
    const route = routes[url]
    if (route === undefined) return http(404)
    if (typeof route === 'function') return route(url, timeoutMs, noCache)
    if (Array.isArray(route)) {
      const n = seen.get(url) || 0
      seen.set(url, n + 1)
      return route[Math.min(n, route.length - 1)]
    }
    return route
  }
  fetcher.calls = calls
  fetcher.urls = () => calls.map((c) => c.url)
  return fetcher
}

/** Storage over a map; `failRead` / `failWrite` make it throw (or reject with `async`). */
export function testStorage (initial = {}, opts = {}) {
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

export function eventList () {
  const events = []
  const sink = (e) => { events.push(e) }
  sink.events = events
  sink.named = (name) => events.filter((e) => e.event === name)
  sink.failures = (code) => events.filter((e) => e.event === 'clientFailure' && (code === undefined || e.action === code))
  return sink
}

/** A config as configure() gives it, with remote config values. */
export function config (remote = {}, extra = {}) {
  return { partnerCode: 'examplepub', slug: 'examplepub-app', listingsUrl: FEED, eventsEnabled: true, remote, ...extra }
}

/** Options that make a load run with no waits: delays are recorded, time and rng fixed. */
export function options (fetcher, extra = {}) {
  const delays = []
  return {
    fetcher,
    storage: testStorage(),
    sink: eventList(),
    rng: () => 0,
    now: () => 1_734_400_000_000,
    delay: async (ms) => { delays.push(ms) },
    delays,
    ...extra,
  }
}

export const ids = (listings) => listings.map((l) => l.id)
