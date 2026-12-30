// Local cars (remote config LOCAL_CAR_LANES), sports slices and the state
// slice reads: pure parts, the same as the web widget's
// (spec/FEED-PARITY.md sections 3 and 4). The fetching is in ./loader.ts.

import { fnv1a32 } from './hash'
import { parseJson, type FetchResult } from './fetch'
import { buildCacheUrl, type LocalizedListingsIntegration } from '../localized-listings'
import type { SellwildListing } from '../types'
import { scalarText } from './text'

/** Which local file a listing came from: the reader's state's cars, or a sports (localized) file. */
export type LocalKind = 'cars' | 'local'

/** A local listing's file: its kind and file id (a slice id, or a numbered file's id). */
export interface LocalTag {
  kind: LocalKind
  file: string
}

/** The manifest version this SDK reads. */
export const STATE_MANIFEST_VERSION = 1
/** How long a state manifest, and then its slice file, may take. */
export const STATE_SLICE_FETCH_MS = 1000
export const LOCAL_CARS_BASE_URL = 'https://cache.sellwild.com/'
/** Numbered car files per lane and state. */
export const LOCAL_CARS_SLICES = 80
/** A lane's percent set to true: every 10th slot. */
export const LOCAL_CARS_DEFAULT_PERCENT = 10
/** The extra car slices a load picks for house-ad cards. */
export const EXTRA_CAR_SLICES = 2
/** A slice of more cars than this is read from its light file (carSliceLightUrl). */
export const WHOLE_FILE_CARS = 3
/** The one wait for all local files, from when the cards came. */
export const LOCAL_WAIT_MS = 2000
/** Numbered sports files per state. */
export const SPORTS_ROTATION_FILES = 100
export const SPORTS_LANE = 'sports'
/** The sports state files' template: an integration with it reads the sports slices. */
export const SPORTS_TEMPLATE = 'sports-img-data-sm-{state}.json'
/** At most this many local files of a kind past the first are counted (pf_cx / pf_lx). */
export const MAX_EXTRA_LOCAL_FILES = 4

const HOUR_MS = 3_600_000
/** The bucket's own address, as the light files name their photos. */
const PHOTO_BUCKET = 'https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/'
export const LOCAL_CAR_LANE = /^[a-z0-9][a-z0-9-]{0,24}$/
const SLICE_ID = /^[a-z0-9][a-z0-9-]{0,63}$/
const LOCAL_FILE_ID = /^[a-z0-9][a-z0-9-]{0,63}$/
const STATE = /^[a-z]{2}$/i

// ── Car lanes ────────────────────────────────────────────────────────────────

/** One lane of LOCAL_CAR_LANES: a good id and a percent above 0. */
export interface LocalCarLane {
  lane: string
  percent: number
}

/** The local cars of one feed load: its one lane, at the lanes' total percent. */
export interface LocalCarsIntegration extends LocalizedListingsIntegration {
  lane: string
  slices: number
}

function numeric (v: unknown): number | undefined {
  if (typeof v === 'number' && Number.isFinite(v)) return v
  if (typeof v === 'string') {
    const n = Number(v)
    if (Number.isFinite(n)) return n
  }
  return undefined
}

/** A lane's percent: a number or numeric text above 0 (at most 100), or true for 10. Anything else is 0 (off). */
export function localCarsPercent (value: unknown): number {
  const percent = value === true || value === 'true' ? LOCAL_CARS_DEFAULT_PERCENT : numeric(value)
  return percent !== undefined && percent > 0 ? Math.min(100, percent) : 0
}

/**
 * The lanes of LOCAL_CAR_LANES that are on, in order: a list of
 * `{lane, percent}` or its JSON text. A bad lane id or a percent of 0 is
 * dropped; a lane listed twice is one lane with the sum (at most 100).
 */
export function localCarLanes (value: unknown): LocalCarLane[] {
  let list: unknown = value
  if (typeof value === 'string') {
    const parsed = parseJson(value)
    list = parsed.ok ? parsed.value : undefined
  }
  if (!Array.isArray(list)) return []
  const lanes: LocalCarLane[] = []
  for (const row of list) {
    if (!row || typeof row !== 'object') continue
    const { lane, percent: raw } = row as { lane?: unknown, percent?: unknown }
    const percent = localCarsPercent(raw)
    if (typeof lane !== 'string' || !LOCAL_CAR_LANE.test(lane) || !(percent > 0)) continue
    const same = lanes.find((l) => l.lane === lane)
    if (same) same.percent = Math.min(100, same.percent + percent)
    else lanes.push({ lane, percent })
  }
  return lanes
}

/**
 * This load's local cars, or null with no lane on: one lane, picked by its
 * share of the lanes' total (`rng` is not called with one lane), at the
 * total percent (at most 100).
 */
export function localCarsIntegration (setting: unknown, rng: () => number = Math.random): LocalCarsIntegration | null {
  const lanes = localCarLanes(setting)
  if (!lanes.length) return null
  const total = lanes.reduce((sum, l) => sum + l.percent, 0)
  let lane = lanes[lanes.length - 1].lane
  if (lanes.length > 1) {
    let draw = rng() * total
    for (const l of lanes) {
      if (draw < l.percent) {
        lane = l.lane
        break
      }
      draw -= l.percent
    }
  }
  return {
    lane,
    baseUrl: LOCAL_CARS_BASE_URL,
    urlTemplate: `vehicles/${lane}/vehicles-img-data-sm-{state}.json`,
    frequency: Math.min(100, total),
    slices: LOCAL_CARS_SLICES,
  }
}

export function carManifestUrl (lane: string, state: string): string | null {
  return LOCAL_CAR_LANE.test(lane) && STATE.test(state) ? `${LOCAL_CARS_BASE_URL}vehicles/${lane}/states/${state.toLowerCase()}.json` : null
}

export function carSliceUrl (lane: string, id: string): string | null {
  return LOCAL_CAR_LANE.test(lane) && SLICE_ID.test(id) ? `${LOCAL_CARS_BASE_URL}vehicles/${lane}/s/${id}.json` : null
}

/** The same cars with photo addresses, not the photos inside: about a hundredth of the size. */
export function carSliceLightUrl (lane: string, id: string): string | null {
  const url = carSliceUrl(lane, id)
  return url && url.replace(/\.json$/, '-webp.json')
}

/** Whether a manifest's slices hold more cars than a phone should download with their photos. */
export function bigSlices (manifest: unknown): boolean {
  const n = manifest && typeof manifest === 'object' ? (manifest as { perSlice?: unknown }).perSlice : null
  return typeof n === 'number' && n > WHOLE_FILE_CARS
}

/** A light file's photo address, read through the CDN and not from the bucket itself. */
export function photoOnCdn (url: string): string {
  return url.indexOf(PHOTO_BUCKET) === 0 ? LOCAL_CARS_BASE_URL + url.slice(PHOTO_BUCKET.length) : url
}

/** The listings with their photos' addresses through photoOnCdn; a photo with no address is kept as it is. */
export function photosOnCdn (listings: readonly SellwildListing[]): SellwildListing[] {
  return listings.map((l) => (Array.isArray(l.photos)
    ? { ...l, photos: l.photos.map((p) => (p && typeof p.url === 'string' ? { ...p, url: photoOnCdn(p.url) } : p)) }
    : l))
}

/** The step store key of a lane's (or the sports') slices in a state. */
export function stateStepKey (lane: string, state: string): string {
  return `${lane}:${state.toLowerCase()}`
}

// ── Sports ───────────────────────────────────────────────────────────────────

export function hasSportsSlices (integration: LocalizedListingsIntegration): boolean {
  return integration.urlTemplate === SPORTS_TEMPLATE
}

const under = (baseUrl: string, key: string): string => (baseUrl.endsWith('/') ? baseUrl : baseUrl + '/') + key

export function sportsManifestUrl (integration: LocalizedListingsIntegration, state: string): string | null {
  return hasSportsSlices(integration) && STATE.test(state) ? under(integration.baseUrl, `sports-slices/states/${state.toLowerCase()}.json`) : null
}

export function sportsSliceUrl (integration: LocalizedListingsIntegration, id: string): string | null {
  return hasSportsSlices(integration) && SLICE_ID.test(id) ? under(integration.baseUrl, `sports-slices/s/${id}.json`) : null
}

// ── State manifests ──────────────────────────────────────────────────────────

/**
 * The distinct slice ids of a state manifest, in order, or null for one this
 * SDK cannot read: not an object, another version, lane or state, or no
 * slice id.
 */
export function manifestSlices (json: unknown, lane: string, state: string): string[] | null {
  if (!json || typeof json !== 'object' || Array.isArray(json)) return null
  const m = json as { v?: unknown, lane?: unknown, state?: unknown, slices?: unknown }
  if (m.v !== STATE_MANIFEST_VERSION || m.lane !== lane || typeof m.state !== 'string' || m.state.toLowerCase() !== state.toLowerCase()) return null
  if (!Array.isArray(m.slices)) return null
  const ids: string[] = []
  for (const id of m.slices as unknown[]) {
    if (typeof id === 'string' && SLICE_ID.test(id) && ids.indexOf(id) < 0) ids.push(id)
  }
  return ids.length ? ids : null
}

/** A slice (or feed) file's listings: its `result.rs`, or null when it has none. */
export function sliceListings (json: unknown): SellwildListing[] | null {
  const result = json && typeof json === 'object' ? (json as { result?: unknown }).result : null
  const rs = result && typeof result === 'object' ? (result as { rs?: unknown }).rs : null
  if (!Array.isArray(rs)) return null
  const list = rs.filter((l) => l && typeof l === 'object') as SellwildListing[]
  return list.length ? list : null
}

/**
 * The numbered file (1..slices) a reader reads this hour, or null for the
 * un-numbered file (slices unset or 1). With an id: fnv1a32 of
 * `slices:<id>` plus the hour; without: random.
 */
export function rotationSlice (slices: number | null | undefined, readerId: string | null | undefined, nowMs: number, rng: () => number = Math.random): number | null {
  if (!slices || slices <= 1) return null
  const id = (readerId || '').trim()
  const start = id ? fnv1a32(`slices:${id}`) : Math.floor(rng() * slices)
  return ((start + Math.floor(nowMs / HOUR_MS)) % slices) + 1
}

/** The `count` numbered files after `slice` (1..slices), wrapping, never `slice` itself. */
export function nextSlices (slice: number | null | undefined, slices: number, count: number): number[] {
  const out: number[] = []
  if (!slice || !(slices > 1) || slice < 1 || slice > slices) return out
  for (let k = 1; k <= count && k < slices; k++) out.push(((slice - 1 + k) % slices) + 1)
  return out
}

/** A state file's id: `tx`, or `tx-7` for its numbered file. Null for one that is not a file id. */
export function localFileId (state: string, slice?: number | null): string | null {
  const id = (slice ? `${state}-${slice}` : state).toLowerCase()
  return LOCAL_FILE_ID.test(id) ? id : null
}

/** A car file's id: the lane, then the state file's id (`examplecars-tx-7`). */
export function localCarsFileId (lane: string, state: string, slice?: number | null): string | null {
  const id = localFileId(state, slice)
  if (!id || !LOCAL_CAR_LANE.test(lane)) return null
  const out = `${lane}-${id}`
  return LOCAL_FILE_ID.test(out) ? out : null
}

/** The cars' numbered (or un-numbered) file URL. */
export function carsFileUrl (cars: LocalCarsIntegration, state: string, slice: number | null | undefined): string {
  return buildCacheUrl(cars, state, slice)
}

// ── Slice reads (pf_cr / pf_lr) ──────────────────────────────────────────────

/** Why a load's slice of a kind was or was not shown. A fixed set, so the events Lambda can count each one. */
export const SLICE_READS = ['ok', 'mto', 'm404', 'm5xx', 'm4xx', 'mnet', 'mbad', 'mnone', 'sto', 's404', 's5xx', 's4xx', 'snet', 'sbad', 'sempty', 'x'] as const
export type SliceReadCode = typeof SLICE_READS[number]

/** A manifest's or slice file's reply: its JSON, or why it is not used. `broken` marks a file of ours that answered wrong. */
export type SliceRead =
  | { ok: true, value: unknown }
  | { ok: false, why: SliceReadCode, broken?: 'http' | 'parse', status?: number }

/** A fetch result as a SliceRead for `stage` m (manifest) or s (slice file). */
export function sliceReadOf (fetched: FetchResult, stage: 'm' | 's'): SliceRead {
  if (fetched.kind === 'timeout') return { ok: false, why: `${stage}to` as SliceReadCode }
  if (fetched.kind === 'network') return { ok: false, why: `${stage}net` as SliceReadCode }
  if (fetched.kind === 'http') {
    const status = fetched.status
    if (status === 403 || status === 404) return { ok: false, why: `${stage}404` as SliceReadCode }
    return { ok: false, why: (status >= 500 ? `${stage}5xx` : `${stage}4xx`) as SliceReadCode, broken: 'http', status }
  }
  const parsed = parseJson(fetched.text)
  return parsed.ok ? { ok: true, value: parsed.value } : { ok: false, why: `${stage}bad` as SliceReadCode, broken: 'parse' }
}

// ── Mixing ───────────────────────────────────────────────────────────────────

/** A listing's id for de-duping: text or a number as text; null for one with none. */
export function listingIdOf (listing: unknown): string | null {
  const id = listing && typeof listing === 'object' ? (listing as { id?: unknown }).id : undefined
  return typeof id === 'string' || typeof id === 'number' ? String(id) : null
}

/**
 * Put each of `secondary` (in its order, each once, none already in
 * `primary`) at every `everyN`th place, keeping every listing of `primary`
 * in order: the list grows. Never replaces a feed listing.
 */
export function insertEveryNth<L> (primary: readonly L[], secondary: readonly L[], everyN: number, idOf: (l: L) => string | null = listingIdOf): L[] {
  if (everyN <= 0 || secondary.length === 0 || primary.length === 0) return primary.slice()
  const ids = new Set<string>()
  for (const l of primary) {
    const id = idOf(l)
    if (id !== null) ids.add(id)
  }
  const pool = secondary.filter((l) => {
    const id = idOf(l)
    if (id === null || ids.has(id)) return false
    ids.add(id)
    return true
  })
  const out: L[] = []
  let p = 0
  let s = 0
  while (p < primary.length) {
    if ((out.length + 1) % everyN === 0 && s < pool.length) out.push(pool[s++])
    else out.push(primary[p++])
  }
  return out
}

/** Fisher-Yates with an injectable RNG. */
export function shuffle<T> (list: readonly T[], rng: () => number = Math.random): T[] {
  const a = list.slice()
  for (let i = a.length - 1; i > 0; i--) {
    const j = Math.min(i, Math.max(0, Math.floor(rng() * (i + 1))))
    const t = a[i]
    a[i] = a[j]
    a[j] = t
  }
  return a
}

/** The reader's state's listings: shuffled, then each once at every Nth place (insertEveryNth). */
export function insertShuffled<L> (primary: readonly L[], secondary: readonly L[], everyN: number, rng: () => number = Math.random, idOf?: (l: L) => string | null): L[] {
  return insertEveryNth(primary, shuffle(secondary, rng), everyN, idOf)
}

// ── House-ad cards from the extra car files ──────────────────────────────────

/** A title for comparing cars: lower case, letters and digits only. */
export function titleKey (title: unknown): string {
  return scalarText(title || '').toLowerCase().replace(/[^a-z0-9]/g, '')
}

/** A car's kind: the first two words of its title after a leading year, lower case. */
export function carKind (title: unknown): string {
  const words = scalarText(title || '').toLowerCase().replace(/[^a-z0-9\s-]/g, ' ').split(/\s+/).filter(Boolean)
  const start = words.length && /^(19|20)\d{2}$/.test(words[0]) ? 1 : 0
  return words.slice(start, start + 2).join(' ')
}

/** What a house-ad slot sees of the feed: the listings on it and the cards beside the slot. */
export interface PageCars {
  ids: ReadonlySet<string>
  titles: ReadonlySet<string>
  kinds: ReadonlySet<string>
  neighborKinds: ReadonlySet<string>
}

/**
 * The extra car for a house-ad card, or null for the feed's own pick: never
 * a car whose id or title is on the feed; of the rest, in file order, the
 * first whose kind no card shows, else the first whose kind differs from the
 * cards beside the slot. Only cars with a photo.
 */
export function pickExtraCar (cars: readonly SellwildListing[], page: PageCars): SellwildListing | null {
  let besideOk: SellwildListing | null = null
  for (const car of cars) {
    const photo = Array.isArray(car.photos) && car.photos[0] ? car.photos[0].url : ''
    const id = listingIdOf(car)
    if (!photo || (id !== null && page.ids.has(id)) || page.titles.has(titleKey(car.title))) continue
    const kind = carKind(car.title)
    if (!page.kinds.has(kind)) return car
    if (!besideOk && !page.neighborKinds.has(kind)) besideOk = car
  }
  return besideOk
}
