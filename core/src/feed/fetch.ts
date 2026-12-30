// One GET with its own deadline, as the feed needs it (spec/FEED-PARITY.md
// section 8). Injected, so the loader runs in tests with no network. Never
// throws: every outcome is a FetchResult.

import { utf8Length } from './hash'
import { FeedDrop, type FeedSignal } from './wait'

/**
 * What one GET gave: a 2xx body, another status, no answer (with what the
 * fetch threw, when it threw), or no answer in time. The caller reports it
 * with its own code: the fetcher cannot tell a listings file from a slice.
 */
export type FetchResult =
  | { kind: 'body', text: string, headers: Record<string, string> }
  | { kind: 'http', status: number }
  | { kind: 'network', error?: unknown }
  | { kind: 'timeout' }

/**
 * One GET with a deadline. `noCache` asks every cache on the way for a fresh
 * copy. `signal` goes off when nobody waits for the answer any more: abort the
 * request then, where you can. Must not throw (the loader guards anyway).
 */
export type FeedFetcher = (url: string, timeoutMs: number, noCache: boolean, signal?: FeedSignal) => Promise<FetchResult>

/** The response headers the feed reads, lower case: the CloudFront viewer geo. */
export const GEO_HEADERS = ['cloudfront-viewer-country-region', 'cloudfront-viewer-country']

interface ResponseLike {
  ok: boolean
  status: number
  headers?: { get?: (name: string) => string | null }
  text: () => Promise<string>
}

type FetchLike = (url: string, init?: Record<string, unknown>) => Promise<ResponseLike>

/**
 * Whether the connection dropped before the whole body came: it is shorter
 * than its Content-Length and not JSON. With a Content-Encoding the length
 * counts compressed bytes, so only an empty body tells.
 */
function isCutOff (text: string, header: (name: string) => string | null | undefined): boolean {
  const declared = Number(header('content-length'))
  // Characters first: a body has at least as many bytes.
  if (!(declared > text.length) || (text !== '' && header('content-encoding'))) return false
  return utf8Length(text) < declared && !parseJson(text).ok
}

/** One GET as a FetchResult: what the fetch threw (or its body read) is `network`, with the error. Never rejects. */
async function getOnce (f: FetchLike, url: string, init: Record<string, unknown>): Promise<FetchResult> {
  try {
    const res = await f(url, init)
    if (!res.ok) return { kind: 'http', status: res.status }
    const headers: Record<string, string> = {}
    const header = (name: string) => (res.headers && typeof res.headers.get === 'function' ? res.headers.get(name) : null)
    for (const name of GEO_HEADERS) {
      const v = header(name)
      if (v) headers[name] = v
    }
    const text = await res.text()
    if (isCutOff(text, header)) return { kind: 'network', error: new Error('the body was cut off') }
    return { kind: 'body', text, headers }
  } catch (error) {
    return { kind: 'network', error }
  }
}

/**
 * The real fetcher over `fetch` (the global one unless given). Past the
 * deadline it answers `timeout` at once and aborts the request where the
 * runtime can, as it does when `signal` goes off.
 */
export function createFetchFetcher (fetchImpl?: FetchLike): FeedFetcher {
  return (url, timeoutMs, noCache, signal) => new Promise<FetchResult>((resolve) => {
    const f = fetchImpl || (globalThis as { fetch?: FetchLike }).fetch
    if (typeof f !== 'function') {
      resolve({ kind: 'network' })
      return
    }
    let done = false
    const finish = (r: FetchResult) => {
      if (done) return
      done = true
      clearTimeout(timer)
      if (signal) signal.removeEventListener('abort', drop)
      resolve(r)
    }
    const Abort = (globalThis as { AbortController?: new () => { signal: unknown, abort: () => void } }).AbortController
    const controller = typeof Abort === 'function' ? new Abort() : null
    const stop = (r: FetchResult) => {
      finish(r)
      if (controller) controller.abort()
    }
    const drop = () => stop({ kind: 'network' })
    const timer = setTimeout(() => stop({ kind: 'timeout' }), timeoutMs)
    if (signal) signal.addEventListener('abort', drop)
    const headers: Record<string, string> = { Accept: 'application/json' }
    if (noCache) {
      headers['Cache-Control'] = 'no-cache'
      headers.Pragma = 'no-cache'
    }
    void getOnce(f, url, { method: 'GET', headers, ...(controller ? { signal: controller.signal } : {}) }).then(finish)
  })
}

/** A fetcher's answer whatever it does: a throw, a rejection or junk reads as `network`. */
async function answerOf (fetcher: FeedFetcher, url: string, timeoutMs: number, noCache: boolean, signal: FeedSignal): Promise<FetchResult> {
  try {
    const r = await fetcher(url, timeoutMs, noCache, signal)
    return r && typeof r === 'object' && typeof r.kind === 'string' ? r : { kind: 'network' }
  } catch (error) {
    return { kind: 'network', error }
  }
}

/**
 * A fetcher call that cannot throw, reject or outlast its deadline, whatever
 * the injected one does.
 *
 * Once `signal` has gone off the promise never settles: a dropped request has
 * no outcome, so nothing that waits for it runs, retries or reports.
 */
export function safeFetch (fetcher: FeedFetcher, url: string, timeoutMs: number, noCache: boolean, signal?: FeedSignal): Promise<FetchResult> {
  return new Promise<FetchResult>((resolve) => {
    if (signal && signal.aborted) return
    const request = new FeedDrop(signal)
    const timer = setTimeout(() => {
      request.abort()
      resolve({ kind: 'timeout' })
    }, timeoutMs)
    request.addEventListener('abort', () => clearTimeout(timer))
    void answerOf(fetcher, url, timeoutMs, noCache, request).then((r) => {
      if (request.aborted) return
      clearTimeout(timer)
      request.release()
      resolve(r)
    })
  })
}

/** JSON text as a value, or `{ ok: false, error }` when it is not JSON (the caller reports it). */
export function parseJson (text: string): { ok: true, value: unknown } | { ok: false, error: unknown } {
  try {
    return { ok: true, value: JSON.parse(text) }
  } catch (error) {
    return { ok: false, error }
  }
}

/** How long a feed fetch waits before its one retry. */
export const FEED_RETRY_MS = 1000

/**
 * Whether a feed fetch is worth one more try (the web's isRetryableFeedMiss):
 * no answer (or none in time), a 5xx, or a body that is not JSON. A 4xx is a
 * settled answer and is not retried.
 */
export function isRetryable (r: FetchResult): boolean {
  if (r.kind === 'network' || r.kind === 'timeout') return true
  if (r.kind === 'http') return r.status >= 500
  return !parseJson(r.text).ok
}

/** A wait before a retry. Once `signal` has gone off it may stay unsettled. */
export type FeedDelay = (ms: number, signal?: FeedSignal) => Promise<void>

/**
 * A feed GET, tried once more FEED_RETRY_MS after a retryable miss, that time
 * skipping caches (a body cut off part way can sit in one). Never rejects
 * unless `delay` does (the default cannot); never settles once `signal` has
 * gone off (safeFetch).
 */
export async function fetchWithRetry (
  fetcher: FeedFetcher,
  url: string,
  timeoutMs: number,
  delay: FeedDelay,
  signal?: FeedSignal,
): Promise<{ result: FetchResult, attempts: number }> {
  const first = await safeFetch(fetcher, url, timeoutMs, false, signal)
  if (!isRetryable(first)) return { result: first, attempts: 1 }
  await delay(FEED_RETRY_MS, signal)
  return { result: await safeFetch(fetcher, url, timeoutMs, true, signal), attempts: 2 }
}

/** setTimeout as a promise; `signal` clears the timer. */
export const defaultDelay: FeedDelay = (ms, signal) => new Promise((resolve) => {
  const timer = setTimeout(resolve, ms)
  if (signal) signal.addEventListener('abort', () => clearTimeout(timer))
})
