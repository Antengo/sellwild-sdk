// Loads one feed the way the web widget does (spec/FEED-PARITY.md sections 2,
// 3, 4 and 8): the listings feed (one retry), then the pub's slices
// (SLICES), the reader's state's sports listings (LOCALIZED_LISTINGS) and
// local cars (LOCAL_CAR_LANES), mixed in. Every optional part fails open to
// the feed as it was. Network, storage, randomness and time are injected.

import type { SellwildConfig, SellwildListing } from '../types'
import { DEFAULT_LISTINGS_URL } from '../config'
import { hasListingsArray } from '../api'
import { logFailure, urlFileName } from '../failures'
import { parseErrorName } from '../json-kind'
import { startTiming } from '../timing'
import { everyNth, normState, resolveLocalizedListings, resolveState, buildCacheUrl, type LocalizedListingsIntegration } from '../localized-listings'
import { LINK_RULES_KEY } from './link-rules'
import { defaultDelay, fetchWithRetry, parseJson, safeFetch, type FeedFetcher, type FetchResult } from './fetch'
import {
  EXTRA_CAR_SLICES,
  SPORTS_LANE,
  SPORTS_ROTATION_FILES,
  STATE_SLICE_FETCH_MS,
  carManifestUrl,
  carSliceUrl,
  carsFileUrl,
  hasSportsSlices,
  insertEveryNth,
  insertShuffled,
  listingIdOf,
  localCarsFileId,
  localCarsIntegration,
  localFileId,
  manifestSlices,
  nextSlices,
  rotationSlice,
  sliceListings,
  sliceReadOf,
  sportsManifestUrl,
  sportsSliceUrl,
  stateStepKey,
  type LocalCarsIntegration,
  type LocalKind,
  type LocalTag,
  type SliceRead,
  type SliceReadCode,
} from './local'
import {
  FEED_FALLBACK,
  SLICE_EXPERIMENT,
  SLICE_FETCH_MS,
  baseTag,
  isPubCode,
  manifestSliceIds,
  manifestUrl,
  sliceCountOf,
  sliceStepKey,
  sliceUrl,
  type FeedArmTag,
} from './slices'
import type { SliceSteps } from './steps'
import { scalarText } from './text'

/** How long the listings feed may take, each try. */
export const PRIMARY_TIMEOUT_MS = 15_000
/** How long a localized or numbered car file may take, each try. */
export const LOCAL_FILE_MS = 3_000

/** The feed's listings and config as read from a feed file. */
export interface FeedFile {
  listings: SellwildListing[]
  config: Record<string, unknown>
  widgetCacheVersionId: string
  headers: Record<string, string>
}

/** A feed file's body as listings, or null when it is not JSON. */
export function parseFeedFile (text: string, headers: Record<string, string> = {}): FeedFile | null {
  const parsed = parseJson(text)
  return parsed.ok ? feedFileOf(parsed.value, headers) : null
}

/** A feed file's parsed JSON as listings: `result.rs`, else `result.listings`, else none. */
function feedFileOf (data: unknown, headers: Record<string, string>): FeedFile {
  const result = data && typeof data === 'object' ? ((data as { result?: unknown }).result || data) as Record<string, unknown> : {}
  const raw = Array.isArray(result.rs) ? result.rs : Array.isArray(result.listings) ? result.listings : []
  const config = result.config && typeof result.config === 'object' ? result.config as Record<string, unknown> : {}
  return {
    listings: (raw as unknown[]).filter((l) => l && typeof l === 'object') as SellwildListing[],
    config,
    widgetCacheVersionId: typeof result.widgetCacheVersionId === 'string' ? result.widgetCacheVersionId : '0',
    headers,
  }
}

/**
 * The listings feed with its one retry. Never rejects. A feed that fails
 * (after its retry) is reported here, once, as fetchListings reports it:
 * listings.fetch.network, .timeout, .http or .parse; a JSON body with no
 * listings array is listings.parse.invalid and reads as no listings. An
 * answer's listings.fetch (with the retry, when there was one) and
 * listings.decode are timed, as the native SDKs time theirs.
 */
export async function fetchPrimaryFeed (
  fetcher: FeedFetcher,
  url: string,
  delay: (ms: number) => Promise<void>,
): Promise<{ ok: true, file: FeedFile } | { ok: false, error: string, status?: number }> {
  const fetchTimer = startTiming('listings.fetch')
  const { result } = await fetchWithRetry(fetcher, url, PRIMARY_TIMEOUT_MS, delay)
  const context = { file: urlFileName(url) }
  if (result.kind === 'body') {
    fetchTimer()
    const decodeTimer = startTiming('listings.decode')
    const parsed = parseJson(result.text)
    if (!parsed.ok) {
      // Only the error's name: its message quotes part of the body.
      logFailure({ code: 'listings.fetch.parse', component: 'listings', message: 'listings body is not JSON', error: parseErrorName(parsed.error), url, context })
      return { ok: false, error: `Listings from ${url} are not JSON` }
    }
    if (!hasListingsArray(parsed.value)) logFailure({ code: 'listings.parse.invalid', component: 'listings', message: 'no result.rs array', url, context })
    const file = feedFileOf(parsed.value, result.headers || {})
    decodeTimer()
    return { ok: true, file }
  }
  if (result.kind === 'http') {
    logFailure({ code: 'listings.fetch.http', component: 'listings', message: `HTTP ${result.status}`, httpStatus: result.status, url, context })
    return { ok: false, error: `HTTP ${result.status} from ${url}`, status: result.status }
  }
  if (result.kind === 'timeout') {
    logFailure({ code: 'listings.fetch.timeout', component: 'listings', message: `no answer in ${PRIMARY_TIMEOUT_MS} ms`, url, context })
    return { ok: false, error: `Timed out loading ${url}` }
  }
  logFailure({ code: 'listings.fetch.network', component: 'listings', error: result.error, url, context })
  return { ok: false, error: `No answer from ${url}` }
}

/** One feed load's result: the listings in order, and what a session needs to count and tag them. */
export interface FeedLoad {
  listings: SellwildListing[]
  /** The feed file's own config (layout, rv). */
  config: Record<string, unknown>
  widgetCacheVersionId: string
  feedUrl: string
  /** The click tag of the feed shown: base, a slice, or the slices fallback. */
  tag: FeedArmTag
  /** pf_cr / pf_lr: why the load's slice of a kind was or was not shown. */
  sliceReads: Partial<Record<LocalKind, SliceReadCode>>
  /** Whether a car lane is on (slice cards then take the car card's look). */
  hasCarLanes: boolean
  /** The reader's state the load used for local listings, if any. */
  state: string | null
  /** The extra car files for house-ad cards, fetched on first call; null with no lane on. */
  moreCars: (() => Promise<SellwildListing[]>) | null
  /** The local file a listing came from, or null. */
  localTagOf (listing: SellwildListing): LocalTag | null
  /** The feed slice a listing came from, or null. */
  sliceOf (listing: SellwildListing): string | null
  /** The slice or local file whose step a viewable card of `listing` moves on, or null. */
  stepFileOf (listing: SellwildListing): string | null
}

/** Which local file each mixed-in listing came from: by object, then by id for a copy of a listing the load returned. */
class LocalTags {
  private readonly byObject = new Map<object, LocalTag>()
  private readonly byId = new Map<string, LocalTag>()

  tag (listings: readonly SellwildListing[] | null | undefined, kind: LocalKind, file: string | null): void {
    if (!listings || !file) return
    for (const l of listings) this.byObject.set(l, { kind, file })
  }

  /** After the mix: ids of the listings shown, so a copy of one still finds its file. */
  index (shown: readonly SellwildListing[]): void {
    for (const l of shown) {
      const tag = this.byObject.get(l)
      const id = listingIdOf(l)
      if (tag && id !== null && !this.byId.has(id)) this.byId.set(id, tag)
    }
  }

  of (listing: SellwildListing): LocalTag | null {
    const own = this.byObject.get(listing)
    if (own) return own
    const id = listingIdOf(listing)
    return id === null ? null : this.byId.get(id) || null
  }
}

/** A local file's listings and the file id its cards count for. */
interface LocalFile { list: SellwildListing[] | null, arm: string | null }
const NO_FILE: LocalFile = { list: null, arm: null }

/** A state's slices: a car lane's or the sports files'. */
interface SliceSource {
  key: string
  kind: LocalKind
  lane: string
  state: string
  manifestUrl: string | null
  sliceUrl: (id: string) => string | null
}

export interface FeedLoaderDeps {
  fetcher: FeedFetcher
  steps: SliceSteps
  readerId: string | null
  /** The reader's state (two letters) from the host's geo, if it knows one. */
  geoState?: string | null
  rng?: () => number
  now?: () => number
  delay?: (ms: number) => Promise<void>
}

/** The partner code the feed uses: remote CODE, trimmed and lower-cased. */
export function feedPartnerCode (config: Pick<SellwildConfig, 'partnerCode'>): string {
  return String(config.partnerCode || '').trim().toLowerCase()
}

function remoteValue (config: Pick<SellwildConfig, 'remote'>, key: string): unknown {
  const v = config.remote ? config.remote[key] : undefined
  return v === null ? undefined : v
}

/** The remote config keys a feed load reads: its slices, sports, cars, and what its links are made with. */
const FEED_REMOTE_KEYS = ['SLICES', 'SLICE_COUNT', 'LOCALIZED_LISTINGS', 'LOCAL_CAR_LANES', LINK_RULES_KEY, 'BH_TAG']

/**
 * What a feed load reads of a remote config payload, as text to compare: the
 * same for a new object with the same content, another when a config that
 * arrives later needs a new load.
 */
export function feedRemoteKey (remote: SellwildConfig['remote']): string {
  return JSON.stringify(FEED_REMOTE_KEYS.map((key) => remoteValue({ remote }, key)))
}

/** An on/off remote switch: booleans, numbers, or text such as `on` / `off`. */
export function remoteFlag (raw: unknown): boolean {
  if (raw === undefined || raw === null || raw === '') return false
  if (typeof raw === 'boolean') return raw
  if (typeof raw === 'number') return raw !== 0
  return ['1', 'true', 'yes', 'on'].indexOf(scalarText(raw).trim().toLowerCase()) >= 0
}

export class FeedLoader {
  private readonly rng: () => number
  private readonly now: () => number
  private readonly delay: (ms: number) => Promise<void>
  private readonly sliceReads: Partial<Record<LocalKind, SliceReadCode>> = {}

  constructor (private readonly deps: FeedLoaderDeps) {
    this.rng = deps.rng || Math.random
    this.now = deps.now || Date.now
    this.delay = deps.delay || defaultDelay
  }

  async load (config: SellwildConfig): Promise<{ ok: true, load: FeedLoad } | { ok: false, error: string, status?: number }> {
    const url = config.listingsUrl || DEFAULT_LISTINGS_URL
    const primary = await fetchPrimaryFeed(this.deps.fetcher, url, this.delay)
    if (!primary.ok) return primary
    const file = primary.file
    const code = feedPartnerCode(config)
    const tags = new LocalTags()

    const slicesOn = remoteFlag(remoteValue(config, 'SLICES'))
    const sliceCount = sliceCountOf(remoteValue(config, 'SLICE_COUNT'))
    const plainTag = baseTag(file.config.rv)

    // Neither throws: a config that cannot be used is reported and reads as off.
    const localized: LocalizedListingsIntegration | null = resolveLocalizedListings(config)
    const localEveryN = localized ? everyNth(localized.frequency) : 0
    const cars: LocalCarsIntegration | null = localCarsIntegration(remoteValue(config, 'LOCAL_CAR_LANES'), this.rng)
    const geo = this.deps.geoState || (config.geo && config.geo.state) || file.headers['cloudfront-viewer-country-region'] || null

    const slicesP = slicesOn ? this.withSlices(url, file.listings, code, sliceCount) : null
    const ipState = localized && localEveryN > 0 ? resolveState(localized, geo) : null
    const sportsP = localized && ipState ? this.stateSide(localized, ipState) : null
    const carsState = cars ? normState(geo) || null : null
    const carSide = cars && carsState ? this.carSide(cars, carsState) : null
    const carsP = carSide ? carSide.first() : null

    const sliced = slicesP ? await slicesP : { listings: file.listings, tag: plainTag, sliceOf: new Map<string, string>() }
    let listings = sliced.listings
    if (sportsP) {
      const ip = await sportsP
      tags.tag(ip.list, 'local', ip.arm)
      if (ip.list) listings = insertShuffled(listings, ip.list, localEveryN, this.rng)
    }
    if (carsP && cars) {
      const c = await carsP
      tags.tag(c.list, 'cars', c.arm)
      if (c.list) listings = insertEveryNth(listings, c.list, everyNth(cars.frequency))
    }
    tags.index(listings)

    let moreCars: (() => Promise<SellwildListing[]>) | null = null
    if (carSide) {
      let loading: Promise<SellwildListing[]> | null = null
      moreCars = () => {
        if (!loading) {
          loading = carSide.more().then((files) => {
            const out: SellwildListing[] = []
            for (const f of files) {
              tags.tag(f.list, 'cars', f.arm)
              if (f.list) out.push(...f.list)
            }
            return out
          })
        }
        return loading
      }
    }

    const sliceOf = sliced.sliceOf
    const load: FeedLoad = {
      listings,
      config: file.config,
      widgetCacheVersionId: file.widgetCacheVersionId,
      feedUrl: url,
      tag: sliced.tag,
      sliceReads: { ...this.sliceReads },
      hasCarLanes: cars !== null,
      state: carsState || ipState || null,
      moreCars,
      localTagOf: (l) => tags.of(l),
      sliceOf: (l) => {
        const id = listingIdOf(l)
        return id === null ? null : sliceOf.get(id) || null
      },
      stepFileOf: (l) => {
        const local = tags.of(l)
        if (local) return local.file
        const id = listingIdOf(l)
        return id === null ? null : sliceOf.get(id) || null
      },
    }
    return { ok: true, load }
  }

  // ── Feed slices (section 2) ────────────────────────────────────────────────

  /**
   * The reader's next `count` slices of the pub's manifest, joined in pick
   * order with repeated ids dropped, or `control` tagged fallback when the
   * manifest or first slice cannot be shown. Never rejects.
   */
  async withSlices (
    feedUrl: string,
    control: SellwildListing[],
    pubCode: string,
    count: number,
  ): Promise<{ listings: SellwildListing[], tag: FeedArmTag, sliceOf: Map<string, string> }> {
    const validCode = isPubCode(pubCode)
    const fallback = (url: string, reason: string, ms: number | null) => {
      logFailure({
        code: 'feed.slice.missing',
        component: 'feed',
        severity: 'warn',
        message: `slice not used (${reason}); reader shown the feed file, tagged fallback`,
        context: ms === null ? { reason, file: urlFileName(url) } : { reason, file: urlFileName(url), ms },
      })
      return { listings: control, tag: { swx: SLICE_EXPERIMENT, swr: FEED_FALLBACK, swv: '', swc: validCode ? pubCode : '' }, sliceOf: new Map<string, string>() }
    }
    if (!validCode) return fallback(feedUrl, 'no-code', null)
    const mUrl = manifestUrl(feedUrl, pubCode)
    let start = this.now()
    const m = await safeFetch(this.deps.fetcher, mUrl, SLICE_FETCH_MS, false)
    if (m.kind === 'timeout') return fallback(mUrl, 'timeout', this.now() - start)
    if (m.kind !== 'body') return fallback(mUrl, 'manifest', this.now() - start)
    const parsed = parseJson(m.text)
    if (!parsed.ok) return fallback(mUrl, 'manifest', this.now() - start)
    const manifest = parsed.value
    const ids = await this.deps.steps.pickSlices(sliceStepKey(pubCode), manifestSliceIds(manifest), this.deps.readerId, count, this.rng)
    if (!ids.length) return fallback(mUrl, 'no-slices', null)

    // The extras start with the first; one that misses is left out, unreported.
    // safeFetch never rejects.
    const extras = ids.slice(1).map((id) => safeFetch(this.deps.fetcher, sliceUrl(feedUrl, id), SLICE_FETCH_MS, false)
      .then((f) => (f.kind === 'body' ? sliceFile(f.text) : null)))
    const id = ids[0]
    const sUrl = sliceUrl(feedUrl, id)
    start = this.now()
    const f = await safeFetch(this.deps.fetcher, sUrl, SLICE_FETCH_MS, false)
    if (f.kind === 'timeout') return fallback(sUrl, 'timeout', this.now() - start)
    if (f.kind !== 'body') return fallback(sUrl, 'fetch', this.now() - start)
    if (!parseJson(f.text).ok) return fallback(sUrl, 'fetch', this.now() - start)
    const first = sliceFile(f.text)
    if (!first) return fallback(sUrl, 'empty', null)

    const more = await Promise.all(extras)
    const rs: SellwildListing[] = []
    const seen = new Set<string>()
    const sliceOf = new Map<string, string>()
    const add = (list: SellwildListing[] | null | undefined, slice: string) => {
      for (const listing of list || []) {
        const key = listingIdOf(listing)
        if (key !== null) {
          if (seen.has(key)) continue
          seen.add(key)
          sliceOf.set(key, slice)
        }
        rs.push(listing)
      }
    }
    add(first.listings, id)
    more.forEach((file, k) => add(file && file.listings, ids[k + 1]))
    // An object: it gave slice ids.
    const manifestRv = (manifest as { rv?: unknown }).rv
    const rv = typeof manifestRv === 'string' ? manifestRv : first.rv !== null ? first.rv : ''
    return { listings: rs, tag: { swx: SLICE_EXPERIMENT, swr: id, swv: rv, swc: pubCode }, sliceOf }
  }

  // ── State slices: sports (section 4) and cars (section 3) ──────────────────

  private note (kind: LocalKind, why: SliceReadCode): void {
    this.sliceReads[kind] = why
  }

  /** A manifest's or slice file's JSON, or why it is not used; a file of ours that answered wrong is reported. */
  private async readSliceJson (url: string, stage: 'm' | 's', src: SliceSource): Promise<SliceRead> {
    const r = sliceReadOf(await safeFetch(this.deps.fetcher, url, STATE_SLICE_FETCH_MS, false), stage)
    if (!r.ok && r.broken) {
      const what = stage === 'm' ? 'manifest' : 'file'
      logFailure({
        code: r.broken === 'http' ? 'localized.slice.http' : 'localized.slice.parse',
        component: 'localized',
        severity: 'warn',
        message: `${src.lane} slice ${what} broken; numbered file shown`,
        context: { kind: src.kind, stage: what },
        httpStatus: r.status,
      })
    }
    return r
  }

  /** The state's picked slice ids, or why there are none (`mnone` for no slice or no manifest URL); `ok` with ids. */
  private async slicePicks (src: SliceSource, n: number): Promise<{ ids: string[], why: SliceReadCode }> {
    if (!src.manifestUrl) return { ids: [], why: 'mnone' }
    const r = await this.readSliceJson(src.manifestUrl, 'm', src)
    if (!r.ok) return { ids: [], why: r.why }
    const ids = manifestSlices(r.value, src.lane, src.state)
    if (!ids) return { ids: [], why: 'mnone' }
    return { ids: await this.deps.steps.pickSlices(src.key, ids, this.deps.readerId, n, this.rng), why: 'ok' }
  }

  /**
   * Slice `id`'s file, counted as the id, else `fallback`; and why the slice
   * was or was not shown (`manifestMiss` with no id). The load's own slice
   * notes it (pf_cr / pf_lr).
   */
  private async sliceFileOr (src: SliceSource, id: string | undefined, manifestMiss: SliceReadCode, fallback: () => Promise<LocalFile>): Promise<{ file: LocalFile, why: SliceReadCode }> {
    const url = id ? src.sliceUrl(id) : null
    if (!url) return { file: await fallback(), why: manifestMiss }
    const r = await this.readSliceJson(url, 's', src)
    const list = r.ok ? sliceListings(r.value) : null
    // A slice URL is only built from an id.
    if (list) return { file: { list, arm: id as string }, why: 'ok' }
    return { file: await fallback(), why: r.ok ? 'sempty' : r.why }
  }

  /** The load's own slice file (sliceFileOr), its why noted. */
  private async mainSlice (src: SliceSource, id: string | undefined, manifestMiss: SliceReadCode, fallback: () => Promise<LocalFile>): Promise<LocalFile> {
    const { file, why } = await this.sliceFileOr(src, id, manifestMiss, fallback)
    this.note(src.kind, why)
    return file
  }

  /**
   * A localized or car file's listings, or null when it did not load. Never
   * rejects. A file that answered wrong is reported (localized.fetch.*,
   * localized.parse.invalid); a 403 or 404 (no file for the state) and a
   * timeout are not.
   */
  private async listingsAt (url: string): Promise<SellwildListing[] | null> {
    const { result } = await fetchWithRetry(this.deps.fetcher, url, LOCAL_FILE_MS, this.delay)
    return localFileListings(url, result)
  }

  private async sliceThrew (src: SliceSource, error: unknown, fallback: () => Promise<LocalFile>): Promise<LocalFile> {
    logFailure({
      code: 'localized.slice.exception',
      component: 'localized',
      severity: 'warn',
      message: `${src.lane} slice threw; numbered or state file shown`,
      error,
      context: { kind: src.kind },
    })
    this.note(src.kind, 'x')
    return fallback()
  }

  /**
   * The reader's state's localized listings: for the sports files, the slice
   * at the reader's place, else the numbered file at their place (1..100),
   * else the state file; for any other integration the state file. Never rejects.
   */
  async stateSide (localized: LocalizedListingsIntegration, state: string): Promise<LocalFile> {
    const slice = rotationSlice(localized.slices, this.deps.readerId, this.now(), this.rng)
    const file = async (): Promise<LocalFile> => ({
      list: await this.listingsAt(buildCacheUrl(localized, state, slice)),
      arm: localFileId(state, slice),
    })
    if (!hasSportsSlices(localized)) return await file()
    const src: SliceSource = {
      key: stateStepKey(SPORTS_LANE, state),
      kind: 'local',
      lane: SPORTS_LANE,
      state,
      manifestUrl: sportsManifestUrl(localized, state),
      sliceUrl: (id) => sportsSliceUrl(localized, id),
    }
    const numbered = async (): Promise<LocalFile> => {
      const n = await this.deps.steps.pickNumberedFile(src.key, SPORTS_ROTATION_FILES, this.deps.readerId, (k) => localFileId(state, k), this.rng)
      const list = await this.listingsAt(buildCacheUrl(localized, state, n))
      return list && list.length ? { list, arm: localFileId(state, n) } : file()
    }
    try {
      const { ids, why } = await this.slicePicks(src, 1)
      return await this.mainSlice(src, ids[0], why, numbered)
    } catch (error) {
      return await this.sliceThrew(src, error, file)
    }
  }

  /**
   * The cars of a lane and state: the slice at the reader's place (and for
   * house-ad cards the next 2), else this hour's numbered file (and the 2
   * after it). Never rejects.
   */
  carSide (cars: LocalCarsIntegration, state: string): { first: () => Promise<LocalFile>, more: () => Promise<LocalFile[]> } {
    const slice = rotationSlice(cars.slices, this.deps.readerId, this.now(), this.rng)
    const src: SliceSource = {
      key: stateStepKey(cars.lane, state),
      kind: 'cars',
      lane: cars.lane,
      state,
      manifestUrl: carManifestUrl(cars.lane, state),
      sliceUrl: (id) => carSliceUrl(cars.lane, id),
    }
    const numbered = (n: number | null | undefined) => async (): Promise<LocalFile> =>
      n ? { list: await this.listingsAt(carsFileUrl(cars, state, n)), arm: localCarsFileId(cars.lane, state, n) } : NO_FILE
    // One manifest read a load, shared by the main file and the extras.
    let picks: Promise<{ ids: string[], why: SliceReadCode }> | null = null
    const picked = () => picks || (picks = this.slicePicks(src, 1 + EXTRA_CAR_SLICES))
    const first = async (): Promise<LocalFile> => {
      try {
        const { ids, why } = await picked()
        return await this.mainSlice(src, ids[0], why, numbered(slice))
      } catch (error) {
        return this.sliceThrew(src, error, numbered(slice))
      }
    }
    // Never rejects: picks, slice files and numbered files each fail open.
    const more = async (): Promise<LocalFile[]> => {
      const { ids } = await picked()
      const next = nextSlices(slice, cars.slices, EXTRA_CAR_SLICES)
      if (ids.length) return Promise.all(ids.slice(1).map(async (id, i) => (await this.sliceFileOr(src, id, 'ok', numbered(next[i]))).file))
      return Promise.all(next.map((n) => numbered(n)()))
    }
    return { first, more }
  }
}

/** A slice file's listings and rv, or null when it has none. */
function sliceFile (text: string): { listings: SellwildListing[], rv: string | null } | null {
  const parsed = parseJson(text)
  if (!parsed.ok) return null
  const listings = sliceListings(parsed.value)
  if (!listings) return null
  const result = (parsed.value as { result?: { config?: { rv?: unknown } } }).result
  const rv = result && result.config && typeof result.config.rv === 'string' ? result.config.rv : null
  return { listings, rv }
}


/**
 * A localized or car file's fetch result as listings, or null. A file of
 * ours that answered wrong is reported, as the native SDKs report it.
 */
function localFileListings (url: string, result: FetchResult): SellwildListing[] | null {
  const context = { file: urlFileName(url) }
  if (result.kind === 'timeout') return null
  if (result.kind === 'network') {
    logFailure({ code: 'localized.fetch.network', component: 'localized', severity: 'warn', message: 'local listings file did not answer; feed shown without it', error: result.error, url, context })
    return null
  }
  if (result.kind === 'http') {
    // 403 / 404: no file for this state, a normal skip.
    if (result.status !== 403 && result.status !== 404) {
      logFailure({ code: 'localized.fetch.http', component: 'localized', severity: 'warn', message: 'local listings file answered with an HTTP error; feed shown without it', httpStatus: result.status, url, context })
    }
    return null
  }
  const parsed = parseJson(result.text)
  if (!parsed.ok) {
    logFailure({ code: 'localized.fetch.parse', component: 'localized', severity: 'warn', message: 'local listings file is not JSON; feed shown without it', error: parseErrorName(parsed.error), url, context })
    return null
  }
  if (!hasListingsArray(parsed.value)) logFailure({ code: 'localized.parse.invalid', component: 'localized', severity: 'warn', message: 'localized JSON has no result.rs list', url, context })
  return feedFileOf(parsed.value, {}).listings
}
