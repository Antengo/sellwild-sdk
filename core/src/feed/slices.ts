// The slice library (remote config SLICES): pure parts, the same as the web
// widget's slices (spec/FEED-PARITY.md section 2). The fetching is in
// ./loader.ts.

import { fnv1a32 } from './hash'

/**
 * The feed's click tag: experiment, arm and ranking version (`swx`, `swr`,
 * `swv`), plus the pub code a slice reader carries (`swc`). Sellwild product
 * links carry it as `sw=<feedTag>`; clicks and `feedView` send it.
 */
export interface FeedArmTag {
  swx: string
  swr: string
  swv: string
  swc: string
}

export const FEED_BASE = 'base'
export const FEED_CONTROL = 'control'
export const FEED_FALLBACK = 'fallback'
export const SLICE_EXPERIMENT = 'slices'

/** How long the manifest, and then each slice file, may take. */
export const SLICE_FETCH_MS = 1500
/** SLICE_COUNT past this reads this many: each slice is a request. */
export const MAX_SLICE_COUNT = 4

const SLICE_ID = /^s-[a-z0-9]{1,12}$/
const PUB_CODE = /^[A-Za-z0-9_-]{1,40}$/
const MAX_FEED_CODE = 64

/** A feed with no test: base, control, the file's rv. */
export function baseTag (rv?: unknown): FeedArmTag {
  return { swx: FEED_BASE, swr: FEED_CONTROL, swv: typeof rv === 'string' ? rv : '', swc: '' }
}

export function isPubCode (code: string): boolean {
  return PUB_CODE.test(code)
}

/** Everything before the feed URL's file name: `https://cache.sellwild.com`. */
export function cacheBase (feedUrl: string): string {
  const path = feedUrl.split(/[?#]/)[0]
  return path.slice(0, path.lastIndexOf('/'))
}

export function manifestUrl (feedUrl: string, pubCode: string): string {
  return `${cacheBase(feedUrl)}/slices/pubs/${pubCode}.json`
}

/** The slice's file in the feed's own image format (`-avif` when the feed URL has it). */
export function sliceUrl (feedUrl: string, id: string): string {
  return `${cacheBase(feedUrl)}/slices/${id}${/-avif/.test(feedUrl) ? '-avif' : ''}`
}

/** The step store key of a pub's slices. */
export function sliceStepKey (pubCode: string): string {
  return `${SLICE_EXPERIMENT}:${pubCode}`
}

/**
 * The distinct slice ids of a manifest's `slices`, in order. An entry is an
 * id or a list whose first item is the id; anything that is not a slice id
 * is left out.
 */
export function manifestSliceIds (manifest: unknown): string[] {
  const list = manifest && typeof manifest === 'object' ? (manifest as { slices?: unknown }).slices : null
  const ids: string[] = []
  if (!Array.isArray(list)) return ids
  for (const entry of list) {
    const id: unknown = Array.isArray(entry) ? (entry as unknown[])[0] : entry
    if (typeof id === 'string' && SLICE_ID.test(id) && ids.indexOf(id) < 0) ids.push(id)
  }
  return ids
}

/** SLICE_COUNT as the number of slices read: a whole number from 1 to 4, 1 for anything else. */
export function sliceCountOf (count: unknown): number {
  const n = Math.floor(Number(count))
  return n >= 1 ? Math.min(n, MAX_SLICE_COUNT) : 1
}

/**
 * Where a reader starts in a list of `count` slices: fnv1a32 of their
 * (trimmed) id mod the count, so readers spread evenly and one reader keeps
 * their place; random without an id.
 */
export function sliceStart (count: number, readerId: string | null | undefined, rng: () => number = Math.random): number {
  if (!(count > 0)) return 0
  const id = (readerId || '').trim()
  return id ? fnv1a32(id) % count : Math.floor(rng() * count) % count
}

/** The `n` slices a load shows: from `start + step` on, wrapping, never one twice (fewer when the list is shorter). */
export function stepSlices (ids: readonly string[], start: number, step: number, n: number): string[] {
  const out: string[] = []
  const count = ids.length
  if (!count) return out
  const at = ((start + Math.max(0, Math.floor(step) || 0)) % count + count) % count
  for (let k = 0; k < n && k < count; k++) out.push(ids[(at + k) % count])
  return out
}

/**
 * A feed URL's code (pf_fc): `listings-img-data-sm-<code>` (also `-avif-`,
 * `-rss-`) gives `<code>`, the main feed `_main`; any other URL its last
 * path part, `.json` dropped.
 */
export function feedCode (url: string): string {
  const m = /listings-img-data-sm(?:-(?:avif|rss))?(?:-([^/?#]+))?(?:[?#]|$)/.exec(url)
  if (m) return m[1] || '_main'
  const path = url.split(/[?#]/)[0].replace(/^(?:[a-z][a-z0-9+.-]*:)?\/\/[^/]*/i, '')
  const last = path.split('/').filter(Boolean).pop() || ''
  return last.replace(/\.json$/i, '').replace(/[^A-Za-z0-9._-]+/g, '-').slice(0, MAX_FEED_CODE)
}

/** The file name at the end of a URL's path, no query or fragment (failure context, never the URL). */
export function urlFileName (url: string): string {
  const path = url.split(/[?#]/)[0]
  return path.slice(path.lastIndexOf('/') + 1)
}
