// One GET with its own deadline, as the feed needs it (spec/FEED-PARITY.md
// section 8). Injected, so the loader runs in tests with no network. Never
// throws: every outcome is a FetchResult.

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

/** One GET with a deadline. `noCache` asks every cache on the way for a fresh copy. Must not throw (the loader guards anyway). */
export type FeedFetcher = (url: string, timeoutMs: number, noCache: boolean) => Promise<FetchResult>

/** The response headers the feed reads, lower case: the CloudFront viewer geo. */
export const GEO_HEADERS = ['cloudfront-viewer-country-region', 'cloudfront-viewer-country']

interface ResponseLike {
  ok: boolean
  status: number
  headers?: { get?: (name: string) => string | null }
  text: () => Promise<string>
}

type FetchLike = (url: string, init?: Record<string, unknown>) => Promise<ResponseLike>

/** One GET as a FetchResult: what the fetch threw (or its body read) is `network`, with the error. Never rejects. */
async function getOnce (f: FetchLike, url: string, init: Record<string, unknown>): Promise<FetchResult> {
  try {
    const res = await f(url, init)
    if (!res.ok) return { kind: 'http', status: res.status }
    const headers: Record<string, string> = {}
    const get = res.headers && typeof res.headers.get === 'function' ? res.headers.get.bind(res.headers) : null
    for (const name of GEO_HEADERS) {
      const v = get ? get(name) : null
      if (v) headers[name] = v
    }
    return { kind: 'body', text: await res.text(), headers }
  } catch (error) {
    return { kind: 'network', error }
  }
}

/**
 * The real fetcher over `fetch` (the global one unless given). Past the
 * deadline it answers `timeout` at once and aborts the request where the
 * runtime can.
 */
export function createFetchFetcher (fetchImpl?: FetchLike): FeedFetcher {
  return (url, timeoutMs, noCache) => new Promise<FetchResult>((resolve) => {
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
      resolve(r)
    }
    const Abort = (globalThis as { AbortController?: new () => { signal: unknown, abort: () => void } }).AbortController
    const controller = typeof Abort === 'function' ? new Abort() : null
    const timer = setTimeout(() => {
      finish({ kind: 'timeout' })
      if (controller) controller.abort()
    }, timeoutMs)
    const headers: Record<string, string> = { Accept: 'application/json' }
    if (noCache) {
      headers['Cache-Control'] = 'no-cache'
      headers.Pragma = 'no-cache'
    }
    void getOnce(f, url, { method: 'GET', headers, ...(controller ? { signal: controller.signal } : {}) }).then(finish)
  })
}

/** A fetcher call that cannot throw or reject, whatever the injected one does: a throw or junk reads as `network`. */
export async function safeFetch (fetcher: FeedFetcher, url: string, timeoutMs: number, noCache: boolean): Promise<FetchResult> {
  try {
    const r = await fetcher(url, timeoutMs, noCache)
    return r && typeof r === 'object' && typeof r.kind === 'string' ? r : { kind: 'network' }
  } catch (error) {
    return { kind: 'network', error }
  }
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

/**
 * A feed GET, tried once more FEED_RETRY_MS after a retryable miss, that time
 * skipping caches (a body cut off part way can sit in one). Never rejects
 * unless `delay` does (the default cannot).
 */
export async function fetchWithRetry (
  fetcher: FeedFetcher,
  url: string,
  timeoutMs: number,
  delay: (ms: number) => Promise<void>,
): Promise<{ result: FetchResult, attempts: number }> {
  const first = await safeFetch(fetcher, url, timeoutMs, false)
  if (!isRetryable(first)) return { result: first, attempts: 1 }
  await delay(FEED_RETRY_MS)
  return { result: await safeFetch(fetcher, url, timeoutMs, true), attempts: 2 }
}

export const defaultDelay = (ms: number): Promise<void> => new Promise((resolve) => { setTimeout(resolve, ms) })
