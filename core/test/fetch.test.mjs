// The real fetcher over a fake `fetch` (spec section 8): every outcome is a
// result, never a throw; a deadline answers `timeout` and aborts.

import { test } from 'node:test'
import assert from 'node:assert/strict'
import { sdk } from './helpers.mjs'

const response = (status, text, headers = {}) => ({
  ok: status >= 200 && status < 300,
  status,
  headers: { get: (name) => headers[name.toLowerCase()] ?? null },
  text: async () => text,
})

test('fetcher: a 2xx body with the geo headers', async () => {
  const seen = []
  const f = sdk.createFetchFetcher(async (url, init) => {
    seen.push({ url, init })
    return response(200, '{"a":1}', { 'cloudfront-viewer-country-region': 'TX', 'cloudfront-viewer-country': 'US', other: 'x' })
  })
  const r = await f('https://cache.example/f', 1000, false)
  assert.deepEqual(r, { kind: 'body', text: '{"a":1}', headers: { 'cloudfront-viewer-country-region': 'TX', 'cloudfront-viewer-country': 'US' } })
  assert.equal(seen[0].init.method, 'GET')
  assert.equal(seen[0].init.headers['Cache-Control'], undefined)
  assert.ok(seen[0].init.signal)
})

test('fetcher: noCache asks caches for a fresh copy', async () => {
  let init
  const f = sdk.createFetchFetcher(async (_, i) => { init = i; return response(200, '{}') })
  await f('https://cache.example/f', 1000, true)
  assert.equal(init.headers['Cache-Control'], 'no-cache')
  assert.equal(init.headers.Pragma, 'no-cache')
})

test('fetcher: a 404 and a 503 are http results', async () => {
  for (const status of [404, 503]) {
    const f = sdk.createFetchFetcher(async () => response(status, 'nope'))
    assert.deepEqual(await f('https://cache.example/f', 1000, false), { kind: 'http', status })
  }
})

test('fetcher: a rejected fetch, a throwing fetch and a failed body read are network', async () => {
  const rejected = sdk.createFetchFetcher(async () => { throw new TypeError('Network request failed') })
  assert.deepEqual(await rejected('u', 1000, false), { kind: 'network' })
  const thrown = sdk.createFetchFetcher(() => { throw new Error('sync') })
  assert.deepEqual(await thrown('u', 1000, false), { kind: 'network' })
  const cut = sdk.createFetchFetcher(async () => ({ ...response(200, ''), text: async () => { throw new TypeError('body cut off') } }))
  assert.deepEqual(await cut('u', 1000, false), { kind: 'network' })
})

test('fetcher: no answer in time is a timeout, and the request is aborted', async () => {
  let signal
  const f = sdk.createFetchFetcher((_, init) => {
    signal = init.signal
    return new Promise(() => {})
  })
  const started = Date.now()
  assert.deepEqual(await f('u', 20, false), { kind: 'timeout' })
  assert.ok(Date.now() - started < 1000)
  assert.equal(signal.aborted, true)
})

test('fetcher: a body slower than the deadline is a timeout too', async () => {
  const f = sdk.createFetchFetcher(async () => ({ ...response(200, ''), text: () => new Promise((resolve) => setTimeout(() => resolve('{}'), 200)) }))
  assert.deepEqual(await f('u', 20, false), { kind: 'timeout' })
})

test('fetcher: no fetch in the runtime is network', async () => {
  const orig = globalThis.fetch
  globalThis.fetch = undefined
  try {
    assert.deepEqual(await sdk.createFetchFetcher()('u', 100, false), { kind: 'network' })
  } finally {
    globalThis.fetch = orig
  }
})

test('retry: a 4xx is settled, a 5xx, no answer, a timeout or bad JSON is retried once', async () => {
  const cases = [
    [{ kind: 'http', status: 404 }, 1],
    [{ kind: 'http', status: 410 }, 1],
    [{ kind: 'http', status: 500 }, 2],
    [{ kind: 'network' }, 2],
    [{ kind: 'timeout' }, 2],
    [{ kind: 'body', text: '{cut', headers: {} }, 2],
    [{ kind: 'body', text: '{}', headers: {} }, 1],
  ]
  for (const [first, attempts] of cases) {
    const delays = []
    const calls = []
    const fetcher = async (url, ms, noCache) => { calls.push(noCache); return first }
    const r = await sdk.fetchWithRetry(fetcher, 'u', 100, async (ms) => { delays.push(ms) })
    assert.equal(r.attempts, attempts, JSON.stringify(first))
    assert.deepEqual(calls, attempts === 2 ? [false, true] : [false])
    assert.deepEqual(delays, attempts === 2 ? [1000] : [])
  }
})

test('retry: a delay that throws still retries; a fetcher returning junk reads as network', async () => {
  const r = await sdk.fetchWithRetry(async () => ({ nope: true }), 'u', 100, async () => { throw new Error('x') })
  assert.equal(r.attempts, 2)
  assert.deepEqual(r.result, { kind: 'network' })
})

test('defaultDelay waits', async () => {
  const t = Date.now()
  await sdk.defaultDelay(15)
  assert.ok(Date.now() - t >= 10)
})

test('memoryStorage keeps values; the shared one lives for the run', async () => {
  const m = sdk.memoryStorage()
  assert.equal(m.getItem('k'), null)
  m.setItem('k', 'v')
  assert.equal(m.getItem('k'), 'v')
  sdk.sharedMemoryStorage.setItem('x', '1')
  assert.equal(sdk.sharedMemoryStorage.getItem('x'), '1')
})
