// The slice library (remote config SLICES): pure parts, the same as the web
// widget's slices (spec/FEED-PARITY.md section 2). The fetching is in
// ./loader.ts.

import type { SellwildListing } from '../types'
import { fnv1a32 } from './hash'
import { listingIdOf } from './local'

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

/** How long the manifest, and then each slice file, may take. The two waits below decide long before. */
export const SLICE_FETCH_MS = 15_000
/** With no slice here this long after the load started, the listings feed is asked for too. */
export const SLICES_BACKUP_MS = 1500
/** How long after the load started the slices may still take the place of a listings feed that is in. */
export const SLICES_WAIT_MS = 3000
/** SLICE_COUNT past this reads this many: each slice is a request. */
export const MAX_SLICE_COUNT = 4

/** Appended to the reader id before hashing, so a reader's side says nothing about where their slices start. */
const SHARE_SALT = ':slices-share'
const OFF_WORDS = ['false', '0', 'no', 'off']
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

/** Why a reader on the slices side was shown the listings feed. */
export type SliceMissReason = 'no-code' | 'manifest' | 'no-slices' | 'fetch' | 'empty' | 'timeout'

/** The tag of the listings feed shown in place of slices: `swv` is why. */
export function fallbackTag (pubCode: string, reason: SliceMissReason): FeedArmTag {
  return { swx: SLICE_EXPERIMENT, swr: FEED_FALLBACK, swv: reason, swc: isPubCode(pubCode) ? pubCode : '' }
}

/**
 * A remote on/off value (a Switch, spec words 4): text is on unless it is
 * empty or `false`, `0`, `no` or `off` (any case, trimmed); anything else is
 * its truthiness.
 */
export function envFlag (value: unknown): boolean {
  if (typeof value === 'string') return value !== '' && OFF_WORDS.indexOf(value.trim().toLowerCase()) < 0
  return Boolean(value)
}

/** SLICES_SHARE as a percent of readers: a whole number from 0 to 100, as a number or 1 to 3 digits of text; 100 for anything else. */
export function slicesShareOf (share: unknown): number {
  const n = typeof share === 'string' && /^\s*\d{1,3}\s*$/.test(share) ? Number(share) : share
  return typeof n === 'number' && Number.isInteger(n) && n >= 0 && n <= 100 ? n : 100
}

/** Whether a reader reads slices: their id decides, so they stay on one side; with no id, `random` (0 to 1) does. */
export function onSlicesSide (share: unknown, readerId: string | null | undefined, random: number): boolean {
  const percent = slicesShareOf(share)
  if (percent === 100 || percent === 0) return percent === 100
  return readerId ? fnv1a32(readerId + SHARE_SALT) % 100 < percent : random * 100 < percent
}

let roll: number | null = null

/** One random number (0 to 1) per app run, so a reader with no id stays on one side of SLICES_SHARE. */
export function appRoll (rng: () => number = Math.random): number {
  if (roll === null) roll = rng()
  return roll
}

/** Forget the app run's random number. For tests. */
export function resetAppRollForTests (): void {
  roll = null
}

/** One slice's listings, as its file gave them. */
export interface SliceFile {
  id: string
  listings: SellwildListing[]
  /** The file's own rv, or null. */
  rv: string | null
}

/**
 * The slices as one list: one listing from each in turn, in pick order, for
 * a slice is one kind of thing and would fill a phone's screen with it. An
 * id already placed is dropped, and counts for the slice that placed it.
 * `files[0]` is the slice the view is counted for.
 */
export function joinSlices (files: readonly SliceFile[], manifest: unknown, pubCode: string): { listings: SellwildListing[], sliceOf: Map<string, string>, tag: FeedArmTag } {
  const listings: SellwildListing[] = []
  const sliceOf = new Map<string, string>()
  const longest = Math.max(...files.map((f) => f.listings.length))
  for (let i = 0; i < longest; i++) {
    for (const file of files) {
      if (i >= file.listings.length) continue
      const id = listingIdOf(file.listings[i])
      if (id !== null) {
        if (sliceOf.has(id)) continue
        sliceOf.set(id, file.id)
      }
      listings.push(file.listings[i])
    }
  }
  const listed = (manifest as { rv?: unknown } | null | undefined)?.rv
  const rv = typeof listed === 'string' ? listed : files[0].rv ?? ''
  return { listings, sliceOf, tag: { swx: SLICE_EXPERIMENT, swr: files[0].id, swv: rv, swc: pubCode } }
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
