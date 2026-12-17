// One GET with its own deadline, as the feed needs it (spec/FEED-PARITY.md
// section 8). Injected, so the loader runs in tests with no network. Never
// throws: every outcome is a FetchResult.

/** What one GET gave: a 2xx body, another status, no answer, or no answer in time. */
export type FetchResult =
  | { kind: 'body', text: string, headers: Record<string, string> }
  | { kind: 'http', status: number }
  | { kind: 'network' }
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

/**
 * The real fetcher over `fetch` (the global one unless given). Past the
 * deadline it answers `timeout` at once and aborts the request where the
 * runtime can.
 */
export function createFetchFetcher (fetchImpl?: FetchLike): FeedFetcher {
  return (url, timeoutMs, noCache) => new Promise<FetchResult>((resolve) => {
    let done = false
    let timer: ReturnType<typeof setTimeout> | undefined
    const finish = (r: FetchResult) => {
      if (done) return
      done = true
      if (timer !== undefined) clearTimeout(timer)
      resolve(r)
    }
    try {
      const f = fetchImpl || (globalThis as { fetch?: FetchLike }).fetch
      if (typeof f !== 'function') {
        finish({ kind: 'network' })
        return
      }
      const Abort = (globalThis as { AbortController?: new () => { signal: unknown, abort: () => void } }).AbortController
      const controller = typeof Abort === 'function' ? new Abort() : null
      timer = setTimeout(() => {
        finish({ kind: 'timeout' })
        try { controller?.abort() } catch { /* the answer is already given */ }
      }, timeoutMs)
      const headers: Record<string, string> = { Accept: 'application/json' }
      if (noCache) {
        headers['Cache-Control'] = 'no-cache'
        headers.Pragma = 'no-cache'
      }
      f(url, { method: 'GET', headers, ...(controller ? { signal: controller.signal } : {}) })
        .then((res) => {
          if (!res.ok) {
            finish({ kind: 'http', status: res.status })
            return
          }
          const got: Record<string, string> = {}
          for (const name of GEO_HEADERS) {
            try {
              const v = res.headers && typeof res.headers.get === 'function' ? res.headers.get(name) : null
              if (v) got[name] = v
            } catch { /* a header that cannot be read is absent */ }
          }
          return res.text().then((text) => finish({ kind: 'body', text, headers: got }))
        })
        .catch(() => finish({ kind: 'network' }))
    } catch {
      finish({ kind: 'network' })
    }
  })
}

/** A fetcher call that cannot throw or reject, whatever the injected one does. */
export async function safeFetch (fetcher: FeedFetcher, url: string, timeoutMs: number, noCache: boolean): Promise<FetchResult> {
  try {
    const r = await fetcher(url, timeoutMs, noCache)
    return r && typeof r === 'object' && typeof r.kind === 'string' ? r : { kind: 'network' }
  } catch {
    return { kind: 'network' }
  }
}

/** JSON text as a value, or `{ ok: false }` when it is not JSON. */
export function parseJson (text: string): { ok: true, value: unknown } | { ok: false } {
  try {
    return { ok: true, value: JSON.parse(text) }
  } catch {
    return { ok: false }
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
 * skipping caches (a body cut off part way can sit in one). Never rejects.
 */
export async function fetchWithRetry (
  fetcher: FeedFetcher,
  url: string,
  timeoutMs: number,
  delay: (ms: number) => Promise<void>,
): Promise<{ result: FetchResult, attempts: number }> {
  const first = await safeFetch(fetcher, url, timeoutMs, false)
  if (!isRetryable(first)) return { result: first, attempts: 1 }
  try {
    await delay(FEED_RETRY_MS)
  } catch { /* a delay that throws still retries */ }
  return { result: await safeFetch(fetcher, url, timeoutMs, true), attempts: 2 }
}

export const defaultDelay = (ms: number): Promise<void> => new Promise((resolve) => { setTimeout(resolve, ms) })
