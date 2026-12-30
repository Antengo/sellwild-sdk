// The real fetcher over a fake `fetch` (spec section 8): every outcome is a
// result, never a throw; a deadline answers `timeout` and aborts.

import { describe, expect, it, vi } from 'vitest'
import { sdk } from './support/feed'
import type { FetchResult } from '../src'

interface FakeResponse {
  ok: boolean
  status: number
  headers?: { get?: (name: string) => string | null }
  text: () => Promise<string>
}

type Init = { method: string, headers: Record<string, string>, signal?: AbortSignal }

const response = (status: number, text: string, headers: Record<string, string> = {}): FakeResponse => ({
  ok: status >= 200 && status < 300,
  status,
  headers: { get: (name) => headers[name.toLowerCase()] ?? null },
  text: () => Promise.resolve(text),
})

const fetchOf = (impl: (url: string, init: Init) => Promise<FakeResponse>) => (url: string, init?: Record<string, unknown>) => impl(url, init as unknown as Init)

describe('createFetchFetcher', () => {
  it('fetcher: a 2xx body with the geo headers', async () => {
    const seen: Array<{ url: string, init: Init }> = []
    const f = sdk.createFetchFetcher(fetchOf((url, init) => {
      seen.push({ url, init })
      return Promise.resolve(response(200, '{"a":1}', { 'cloudfront-viewer-country-region': 'TX', 'cloudfront-viewer-country': 'US', other: 'x' }))
    }))
    const r = await f('https://cache.example/f', 1000, false)
    expect(r).toEqual({ kind: 'body', text: '{"a":1}', headers: { 'cloudfront-viewer-country-region': 'TX', 'cloudfront-viewer-country': 'US' } })
    expect(seen[0].init.method).toBe('GET')
    expect(seen[0].init.headers['Cache-Control']).toBeUndefined()
    expect(seen[0].init.signal).toBeTruthy()
  })

  it('fetcher: noCache asks caches for a fresh copy', async () => {
    let init: Init | undefined
    const f = sdk.createFetchFetcher(fetchOf((_, i) => {
      init = i
      return Promise.resolve(response(200, '{}'))
    }))
    await f('https://cache.example/f', 1000, true)
    expect(init?.headers['Cache-Control']).toBe('no-cache')
    expect(init?.headers.Pragma).toBe('no-cache')
  })

  it('fetcher: a 404 and a 503 are http results', async () => {
    for (const status of [404, 503]) {
      const f = sdk.createFetchFetcher(fetchOf(() => Promise.resolve(response(status, 'nope'))))
      expect(await f('https://cache.example/f', 1000, false)).toEqual({ kind: 'http', status })
    }
  })

  it('fetcher: a rejected fetch, a throwing fetch and a failed body read are network, with the error', async () => {
    const rejectedWith = new TypeError('Network request failed')
    const rejected = sdk.createFetchFetcher(fetchOf(() => Promise.reject(rejectedWith)))
    expect(await rejected('u', 1000, false)).toEqual({ kind: 'network', error: rejectedWith })
    const thrownWith = new Error('sync')
    const thrown = sdk.createFetchFetcher(() => {
      throw thrownWith
    })
    expect(await thrown('u', 1000, false)).toEqual({ kind: 'network', error: thrownWith })
    const cutWith = new TypeError('body cut off')
    const cut = sdk.createFetchFetcher(fetchOf(() => Promise.resolve({ ...response(200, ''), text: () => Promise.reject(cutWith) })))
    expect(await cut('u', 1000, false)).toEqual({ kind: 'network', error: cutWith })
  })

  it('fetcher: a response with no readable headers has no geo headers', async () => {
    const noHeaders = sdk.createFetchFetcher(fetchOf(() => Promise.resolve({ ok: true, status: 200, text: () => Promise.resolve('{}') })))
    expect(await noHeaders('u', 1000, false)).toEqual({ kind: 'body', text: '{}', headers: {} })
    const noGet = sdk.createFetchFetcher(fetchOf(() => Promise.resolve({ ok: true, status: 200, headers: {}, text: () => Promise.resolve('{}') })))
    expect(await noGet('u', 1000, false)).toEqual({ kind: 'body', text: '{}', headers: {} })
  })

  it('fetcher: no answer in time is a timeout, and the request is aborted', async () => {
    let signal: AbortSignal | undefined
    const f = sdk.createFetchFetcher(fetchOf((_, init) => {
      signal = init.signal
      return new Promise<FakeResponse>(() => {})
    }))
    const started = Date.now()
    expect(await f('u', 20, false)).toEqual({ kind: 'timeout' })
    expect(Date.now() - started).toBeLessThan(1000)
    expect(signal?.aborted).toBe(true)
  })

  it('fetcher: a body slower than the deadline is a timeout too', async () => {
    const f = sdk.createFetchFetcher(fetchOf(() => Promise.resolve({ ...response(200, ''), text: () => new Promise<string>((resolve) => setTimeout(() => resolve('{}'), 200)) })))
    expect(await f('u', 20, false)).toEqual({ kind: 'timeout' })
  })

  it('fetcher: a body that comes after the deadline does not change the timeout', async () => {
    let late: (() => void) | undefined
    const done = new Promise<void>((resolve) => { late = resolve })
    const f = sdk.createFetchFetcher(fetchOf(() => Promise.resolve({ ...response(200, ''), text: () => new Promise<string>((resolve) => setTimeout(() => { resolve('{}'); setTimeout(() => late?.(), 0) }, 40)) })))
    expect(await f('u', 10, false)).toEqual({ kind: 'timeout' })
    await done
  })

  it('fetcher: a body shorter than its Content-Length that is not JSON is a dropped connection: network, not a bad file', async () => {
    const bodies: Array<[string, Record<string, string>, 'network' | 'body']> = [
      ['', { 'content-length': '38614' }, 'network'],
      ['{"a":', { 'content-length': '20' }, 'network'],
      ['{"a":1}', { 'content-length': '7' }, 'body'],
      // Whole, whatever the header says.
      ['{"a":1}', { 'content-length': '20' }, 'body'],
      // As long as it said, so the file itself is bad: also when counted in bytes.
      ['{"a":', { 'content-length': '5' }, 'body'],
      ['"é€', { 'content-length': '6' }, 'body'],
      ['"é€', { 'content-length': '7' }, 'network'],
      ['<html>', {}, 'body'],
      ['<html>', { 'content-length': 'many' }, 'body'],
      // With a Content-Encoding the length counts compressed bytes: only an empty body tells.
      ['{"a":', { 'content-length': '20', 'content-encoding': 'gzip' }, 'body'],
      ['', { 'content-length': '20', 'content-encoding': 'gzip' }, 'network'],
    ]
    for (const [text, headers, kind] of bodies) {
      const f = sdk.createFetchFetcher(fetchOf(() => Promise.resolve(response(200, text, headers))))
      expect((await f('u', 100, false)).kind, JSON.stringify([text, headers])).toBe(kind)
    }
  })

  it('fetcher: a signal that goes off aborts the request and clears the deadline', async () => {
    vi.useFakeTimers()
    let init: Init | undefined
    const f = sdk.createFetchFetcher(fetchOf((_, i) => {
      init = i
      return new Promise<FakeResponse>(() => {})
    }))
    const drop = new sdk.FeedDrop()
    const answer = f('u', 1000, false, drop)
    drop.abort()
    expect(init?.signal?.aborted).toBe(true)
    expect(vi.getTimerCount()).toBe(0)
    expect(await answer).toEqual({ kind: 'network' })
  })

  it('fetcher: a runtime with no AbortController still times out, and sends no signal', async () => {
    vi.stubGlobal('AbortController', undefined)
    let init: Init | undefined
    const f = sdk.createFetchFetcher(fetchOf((_, i) => {
      init = i
      return new Promise<FakeResponse>(() => {})
    }))
    expect(await f('u', 20, false)).toEqual({ kind: 'timeout' })
    expect(init && 'signal' in init).toBe(false)
  })

  it('fetcher: no fetch in the runtime is network', async () => {
    vi.stubGlobal('fetch', undefined)
    expect(await sdk.createFetchFetcher()('u', 100, false)).toEqual({ kind: 'network' })
  })

  it('fetcher: the global fetch is used when none is given', async () => {
    const global = vi.fn((_url: string, _init: unknown) => Promise.resolve(response(200, '[1]')))
    vi.stubGlobal('fetch', global)
    expect(await sdk.createFetchFetcher()('https://cache.example/g', 100, false)).toEqual({ kind: 'body', text: '[1]', headers: {} })
    expect(global).toHaveBeenCalledOnce()
    expect(global.mock.calls[0][0]).toBe('https://cache.example/g')
  })
})

describe('safeFetch', () => {
  it('an app\'s fetcher that never answers is a timeout at its deadline, and is told', async () => {
    vi.useFakeTimers()
    let signal: sdk.FeedSignal | undefined
    let result: FetchResult | undefined
    void sdk.safeFetch((_url, _ms, _noCache, s) => {
      signal = s
      return new Promise(() => {})
    }, 'u', 500, false).then((r) => { result = r })
    await vi.advanceTimersByTimeAsync(499)
    expect(result).toBeUndefined()
    expect(signal?.aborted).toBe(false)
    await vi.advanceTimersByTimeAsync(1)
    expect(result).toEqual({ kind: 'timeout' })
    expect(signal?.aborted).toBe(true)
  })

  it('a dropped request has no outcome: not made, or aborted and never settled', async () => {
    vi.useFakeTimers()
    const settled = vi.fn()
    const drop = new sdk.FeedDrop()
    let answer!: (r: FetchResult) => void
    const fetcher = vi.fn(() => new Promise<FetchResult>((resolve) => { answer = resolve }))
    void sdk.safeFetch(fetcher, 'u', 500, false, drop).then(settled)
    drop.abort()
    answer({ kind: 'http', status: 500 })
    void sdk.safeFetch(fetcher, 'u', 500, false, drop).then(settled)
    void sdk.fetchWithRetry(fetcher, 'u', 500, sdk.defaultDelay, drop).then(settled)
    await vi.advanceTimersByTimeAsync(10_000)
    expect(settled).not.toHaveBeenCalled()
    expect(fetcher).toHaveBeenCalledTimes(1)
    expect(vi.getTimerCount()).toBe(0)
  })
})

describe('fetchWithRetry', () => {
  it('retry: a 4xx is settled, a 5xx, no answer, a timeout or bad JSON is retried once', async () => {
    const cases: Array<[FetchResult, number]> = [
      [{ kind: 'http', status: 404 }, 1],
      [{ kind: 'http', status: 410 }, 1],
      [{ kind: 'http', status: 500 }, 2],
      [{ kind: 'network' }, 2],
      [{ kind: 'timeout' }, 2],
      [{ kind: 'body', text: '{cut', headers: {} }, 2],
      [{ kind: 'body', text: '{}', headers: {} }, 1],
    ]
    for (const [first, attempts] of cases) {
      const delays: number[] = []
      const calls: boolean[] = []
      const fetcher = (_url: string, _ms: number, noCache: boolean) => {
        calls.push(noCache)
        return Promise.resolve(first)
      }
      const r = await sdk.fetchWithRetry(fetcher, 'u', 100, (ms) => {
        delays.push(ms)
        return Promise.resolve()
      })
      expect(r.attempts, JSON.stringify(first)).toBe(attempts)
      expect(calls).toEqual(attempts === 2 ? [false, true] : [false])
      expect(delays).toEqual(attempts === 2 ? [1000] : [])
    }
  })

  it('retry: a fetcher returning junk reads as network; one that throws, as network with the error', async () => {
    const junk = await sdk.fetchWithRetry(() => Promise.resolve({ nope: true } as unknown as FetchResult), 'u', 100, () => Promise.resolve())
    expect(junk.attempts).toBe(2)
    expect(junk.result).toEqual({ kind: 'network' })
    const boom = new Error('boom')
    const thrown = await sdk.fetchWithRetry(() => {
      throw boom
    }, 'u', 100, () => Promise.resolve())
    expect(thrown.result).toEqual({ kind: 'network', error: boom })
  })

  it('retry: a delay that throws rejects (the default delay cannot throw)', async () => {
    await expect(sdk.fetchWithRetry(() => Promise.resolve({ kind: 'network' }), 'u', 100, () => Promise.reject(new Error('x')))).rejects.toThrow('x')
  })

  it('defaultDelay waits', async () => {
    const t = Date.now()
    await sdk.defaultDelay(15)
    expect(Date.now() - t).toBeGreaterThanOrEqual(10)
  })

  it('parseJson gives the value, or the parse error', () => {
    expect(sdk.parseJson('[1]')).toEqual({ ok: true, value: [1] })
    const bad = sdk.parseJson('{')
    expect(bad.ok).toBe(false)
    expect(!bad.ok && bad.error).toBeInstanceOf(SyntaxError)
  })
})

describe('memoryStorage', () => {
  it('memoryStorage keeps values; the shared one lives for the run', () => {
    const m = sdk.memoryStorage()
    expect(m.getItem('k')).toBeNull()
    void m.setItem('k', 'v')
    expect(m.getItem('k')).toBe('v')
    void sdk.sharedMemoryStorage.setItem('x', '1')
    expect(sdk.sharedMemoryStorage.getItem('x')).toBe('1')
  })
})
