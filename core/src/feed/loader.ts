// Loads one feed the way the web widget does (spec/FEED-PARITY.md sections 2,
// 3, 4 and 8). First the cards: the pub's slices (SLICES), else the listings
// feed. Then, for later, the same cards with the reader's state's sports
// listings (LOCALIZED_LISTINGS) and local cars (LOCAL_CAR_LANES) mixed in.
// Every optional part fails open to the feed as it was. Network, storage,
// randomness and time are injected.
//
// Dropping: a request nobody waits for any more is aborted, and its promise
// never settles (safeFetch), so nothing after it runs or reports.

import type { SellwildConfig, SellwildListing } from '../types'
import { DEFAULT_LISTINGS_URL } from '../config'
import { hasListingsArray } from '../api'
import { logFailure, urlFileName } from '../failures'
import { parseErrorName } from '../json-kind'
import { startTiming } from '../timing'
import { everyNth, normState, resolveLocalizedListings, resolveState, buildCacheUrl, type LocalizedListingsIntegration } from '../localized-listings'
import { LINK_RULES_KEY } from './link-rules'
import { defaultDelay, fetchWithRetry, parseJson, safeFetch, type FeedDelay, type FeedFetcher, type FetchResult } from './fetch'
import {
  EXTRA_CAR_SLICES,
  LOCAL_WAIT_MS,
  SPORTS_LANE,
  SPORTS_ROTATION_FILES,
  STATE_SLICE_FETCH_MS,
  bigSlices,
  carManifestUrl,
  carSliceLightUrl,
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
  photosOnCdn,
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
  SLICES_BACKUP_MS,
  SLICES_WAIT_MS,
  SLICE_FETCH_MS,
  appRoll,
  baseTag,
  envFlag,
  fallbackTag,
  isPubCode,
  joinSlices,
  manifestSliceIds,
  manifestUrl,
  onSlicesSide,
  sliceCountOf,
  sliceStepKey,
  sliceUrl,
  slicesShareOf,
  type FeedArmTag,
  type SliceFile,
  type SliceMissReason,
} from './slices'
import type { SliceSteps } from './steps'
import { FeedDrop, untilDropped, within, type FeedSignal } from './wait'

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

/** A listings feed that could not be read, and why. */
export interface FeedMiss { ok: false, error: string, status?: number }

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
 * The listings feed with its one retry. Never rejects, and never settles once
 * `signal` has gone off. A feed that fails
 * (after its retry) is reported here, once, as fetchListings reports it:
 * listings.fetch.network, .timeout, .http or .parse; a JSON body with no
 * listings array is listings.parse.invalid and reads as no listings. An
 * answer's listings.fetch (with the retry, when there was one) and
 * listings.decode are timed, as the native SDKs time theirs.
 */
export async function fetchPrimaryFeed (
  fetcher: FeedFetcher,
  url: string,
  delay: FeedDelay,
  signal?: FeedSignal,
): Promise<{ ok: true, file: FeedFile } | FeedMiss> {
  const fetchTimer = startTiming('listings.fetch')
  const { result } = await fetchWithRetry(fetcher, url, PRIMARY_TIMEOUT_MS, delay, signal)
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
  /** The cards to draw at once: the slices or the listings feed, with no local listing. */
  listings: SellwildListing[]
  /**
   * The same cards with the local listings among them, once, LOCAL_WAIT_MS
   * after `listings` at the latest; null when there are none to mix in, or the
   * load was dropped. The look-ups below know them from then on.
   */
  mixed: Promise<SellwildListing[] | null>
  /** The own config (layout, rv) of the file the cards came from. */
  config: Record<string, unknown>
  widgetCacheVersionId: string
  feedUrl: string
  /** The click tag of the feed shown: base, a slice, or the slices fallback. */
  tag: FeedArmTag
  /** pf_cr / pf_lr: why the load's slice of a kind was or was not shown. Filled as the local files answer. */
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

/** A kind of local listings to mix in: its file, and at which places. */
interface LocalSide { kind: LocalKind, file: Promise<LocalFile>, insert: (feed: SellwildListing[], local: SellwildListing[]) => SellwildListing[] }

/** A load's cards, the reply that brought them, and the tag they are counted under. */
interface Cards {
  ok: true
  /** Its headers say where the reader is. */
  file: FeedFile
  listings: SellwildListing[]
  tag: FeedArmTag
  sliceOf: ReadonlyMap<string, string>
}

const feedCards = (file: FeedFile, tag: FeedArmTag): Cards => ({ ok: true, file, listings: file.listings, tag, sliceOf: new Map() })

/** Why the slices were not shown: the file it was, how long the reader waited, and what it answered. */
interface SliceMiss { ok: false, reason: SliceMissReason, url: string, ms?: number, status?: number, error?: unknown }

/** A manifest's or slice's JSON, or what the request gave instead. */
type SliceReply = { ok: true, value: unknown, headers: Record<string, string> } | { ok: false, status?: number, error?: unknown }

/** The slice ids a state's manifest gives the reader, or why there are none; `light` when their light files are read. */
interface Picks { ids: string[], why: SliceReadCode, light: boolean }
const noPicks = (why: SliceReadCode): Picks => ({ ids: [], why, light: false })

/** A state's slices: a car lane's or the sports files'. */
interface SliceSource {
  key: string
  kind: LocalKind
  lane: string
  state: string
  manifestUrl: string | null
  sliceUrl: (id: string, light: boolean) => string | null
}

export interface FeedLoaderDeps {
  fetcher: FeedFetcher
  steps: SliceSteps
  readerId: string | null
  /** The reader's state (two letters) from the host's geo, if it knows one. */
  geoState?: string | null
  rng?: () => number
  now?: () => number
  delay?: FeedDelay
  /** Goes off when the load is dropped: its requests are aborted and its timers cleared. */
  signal?: FeedSignal
}

/** The partner code the feed uses: remote CODE, trimmed and lower-cased. */
export function feedPartnerCode (config: Pick<SellwildConfig, 'partnerCode'>): string {
  return String(config.partnerCode || '').trim().toLowerCase()
}

function remoteValue (config: Pick<SellwildConfig, 'remote'>, key: string): unknown {
  const v = config.remote ? config.remote[key] : undefined
  return v === null ? undefined : v
}

/** The remote config keys a feed load reads: its slices, sports, cars and link rules. BH_TAG is not one: FeedSession.update takes a new tag with no load. */
const FEED_REMOTE_KEYS = ['SLICES', 'SLICES_SHARE', 'SLICE_COUNT', 'LOCALIZED_LISTINGS', 'LOCAL_CAR_LANES', LINK_RULES_KEY]

/**
 * What a feed load reads of a remote config payload, as text to compare: the
 * same for a new object with the same content, another when a config that
 * arrives later needs a new load.
 */
export function feedRemoteKey (remote: SellwildConfig['remote']): string {
  return JSON.stringify(FEED_REMOTE_KEYS.map((key) => remoteValue({ remote }, key)))
}

export class FeedLoader {
  private readonly rng: () => number
  private readonly now: () => number
  private readonly delay: FeedDelay
  private readonly signal: FeedSignal
  private readonly sliceReads: Partial<Record<LocalKind, SliceReadCode>> = {}

  constructor (private readonly deps: FeedLoaderDeps) {
    this.rng = deps.rng || Math.random
    this.now = deps.now || Date.now
    this.delay = deps.delay || defaultDelay
    this.signal = deps.signal || new FeedDrop()
  }

  /** The feed's cards, with the local listings to follow (`load.mixed`). Never settles once the load is dropped. */
  async load (config: SellwildConfig): Promise<{ ok: true, load: FeedLoad } | FeedMiss> {
    const url = config.listingsUrl || DEFAULT_LISTINGS_URL
    const cards = this.readsSlices(config)
      ? await this.slicesOrFeed(url, feedPartnerCode(config), sliceCountOf(remoteValue(config, 'SLICE_COUNT')))
      : await this.feedOnly(url)
    if (!cards.ok) return cards

    // Neither throws: a config that cannot be used is reported and reads as off.
    const localized: LocalizedListingsIntegration | null = resolveLocalizedListings(config)
    const localEveryN = localized ? everyNth(localized.frequency) : 0
    const cars: LocalCarsIntegration | null = localCarsIntegration(remoteValue(config, 'LOCAL_CAR_LANES'), this.rng)
    const geo = this.deps.geoState || (config.geo && config.geo.state) || cards.file.headers['cloudfront-viewer-country-region'] || null
    const ipState = localized && localEveryN > 0 ? resolveState(localized, geo) : null
    const carsState = cars ? normState(geo) || null : null

    // Dropped when the mix no longer waits for them.
    const waiting = new FeedDrop(this.signal)
    const carSide = cars && carsState ? this.carSide(cars, carsState, waiting) : null
    const sides: LocalSide[] = []
    if (localized && ipState) sides.push({ kind: 'local', file: this.stateSide(localized, ipState, waiting), insert: (feed, local) => insertShuffled(feed, local, localEveryN, this.rng) })
    if (cars && carSide) sides.push({ kind: 'cars', file: carSide.first(), insert: (feed, local) => insertEveryNth(feed, local, everyNth(cars.frequency)) })

    const tags = new LocalTags()
    const { sliceOf } = cards
    const load: FeedLoad = {
      listings: cards.listings,
      mixed: untilDropped(this.mix(cards.listings, sides, tags, waiting), this.signal, null),
      config: cards.file.config,
      widgetCacheVersionId: cards.file.widgetCacheVersionId,
      feedUrl: url,
      tag: cards.tag,
      sliceReads: this.sliceReads,
      hasCarLanes: cars !== null,
      state: carsState || ipState || null,
      moreCars: carSide && this.moreCars(carSide.more, tags),
      localTagOf: (l) => tags.of(l),
      sliceOf: (l) => {
        const id = listingIdOf(l)
        return id === null ? null : sliceOf.get(id) || null
      },
      stepFileOf: (l) => {
        const local = tags.of(l)
        return local ? local.file : load.sliceOf(l)
      },
    }
    return { ok: true, load }
  }

  private async feedOnly (url: string): Promise<Cards | FeedMiss> {
    const primary = await fetchPrimaryFeed(this.deps.fetcher, url, this.delay, this.signal)
    return primary.ok ? feedCards(primary.file, baseTag(primary.file.config.rv)) : primary
  }

  /**
   * `feed` with every side's listings that are here in LOCAL_WAIT_MS, or null
   * when none is. One wait for all of them, and one mix: a file that comes
   * later is dropped.
   */
  private async mix (feed: SellwildListing[], sides: readonly LocalSide[], tags: LocalTags, waiting: FeedDrop): Promise<SellwildListing[] | null> {
    const here = new Map<LocalSide, LocalFile>()
    const all = Promise.all(sides.map(async (side) => { here.set(side, await side.file) }))
    if (sides.length) await within<unknown>(all, LOCAL_WAIT_MS, () => null, waiting)
    waiting.abort()
    let mixed = feed
    for (const side of sides) {
      const file = here.get(side)
      if (!file || !file.list) continue
      tags.tag(file.list, side.kind, file.arm)
      mixed = side.insert(mixed, file.list)
    }
    if (mixed.length === feed.length) return null
    tags.index(mixed)
    return mixed
  }

  /** The extra cars for house-ad cards, asked for on the first call; none once the load is dropped. */
  private moreCars (files: () => Promise<LocalFile[]>, tags: LocalTags): () => Promise<SellwildListing[]> {
    let loading: Promise<SellwildListing[]> | null = null
    const read = async (): Promise<SellwildListing[]> => {
      const out: SellwildListing[] = []
      for (const f of await files()) {
        tags.tag(f.list, 'cars', f.arm)
        if (f.list) out.push(...f.list)
      }
      return out
    }
    return () => loading || (loading = untilDropped(read(), this.signal, []))
  }

  // ── Feed slices (section 2) ────────────────────────────────────────────────

  /** Whether SLICES is on and the reader is on its side of SLICES_SHARE. */
  private readsSlices (config: SellwildConfig): boolean {
    if (!envFlag(remoteValue(config, 'SLICES'))) return false
    const { readerId } = this.deps
    const share = slicesShareOf(remoteValue(config, 'SLICES_SHARE'))
    return onSlicesSide(share, readerId, readerId || share === 100 ? 0 : appRoll(this.rng))
  }

  /**
   * The reader's slices, or the listings feed when they miss or take too long.
   * The feed is asked for on a miss, or SLICES_BACKUP_MS in with no slice
   * here; it is shown on a miss, or SLICES_WAIT_MS in. A feed that failed is
   * no reason to stop waiting for the slices. The one not shown is dropped.
   */
  private slicesOrFeed (url: string, code: string, count: number): Promise<Cards | FeedMiss> {
    const slices = new FeedDrop(this.signal)
    const feed = new FeedDrop(this.signal)
    return new Promise((resolve) => {
      let asked = false
      let late = false
      let sliceIn = false
      let miss: SliceMissReason | null = null
      let reply: { ok: true, file: FeedFile } | FeedMiss | null = null
      const end = (cards: Cards | FeedMiss) => {
        slices.abort()
        feed.abort()
        resolve(cards)
      }
      const settle = () => {
        if (!reply) return
        const reason = miss || (late && reply.ok ? 'timeout' : null)
        if (reason) end(reply.ok ? feedCards(reply.file, fallbackTag(code, reason)) : reply)
      }
      const askFeed = () => {
        if (asked) return
        asked = true
        void fetchPrimaryFeed(this.deps.fetcher, url, this.delay, feed).then((r) => {
          reply = r
          settle()
        })
      }
      let leaveExtrasOut!: (none: null) => void
      const extrasOver = new Promise<null>((over) => { leaveExtrasOut = over })
      const backup = setTimeout(() => { if (!sliceIn) askFeed() }, SLICES_BACKUP_MS)
      const deadline = setTimeout(() => {
        late = true
        leaveExtrasOut(null)
        // With the first slice here, it is the extras that are late.
        if (!sliceIn) settle()
      }, SLICES_WAIT_MS)
      slices.addEventListener('abort', () => {
        clearTimeout(backup)
        clearTimeout(deadline)
      })
      const onMiss = (read: SliceMiss) => {
        // The feed was shown while this miss was on its way.
        if (slices.aborted) return
        this.reportMiss(read)
        miss = read.reason
        slices.abort()
        askFeed()
        settle()
      }
      // It rejects only when the app's own clock or random numbers throw.
      void this.readSlices(url, code, count, slices, extrasOver, () => { sliceIn = true })
        .then((read) => (read.ok ? end(read) : onMiss(read)), (error: unknown) => onMiss({ ok: false, reason: 'empty', url, error }))
    })
  }

  /** `feed.slice.missing`, once a load. A slice that is only slow is not reported: its views are counted (swv `timeout`). */
  private reportMiss ({ reason, url, ms, status, error }: SliceMiss): void {
    const context = { reason, file: urlFileName(url) }
    logFailure({
      code: 'feed.slice.missing',
      component: 'feed',
      severity: 'warn',
      message: `slice not used (${reason}); reader shown the feed file, tagged fallback`,
      httpStatus: status,
      error,
      context: ms === undefined ? context : { ...context, ms },
    })
  }

  /** A manifest's or slice's JSON. No answer or a cut-off body is asked for once more at once, past any cache; an HTTP error or bad JSON is settled. */
  private async sliceJson (url: string, signal: FeedSignal): Promise<SliceReply> {
    let r = await safeFetch(this.deps.fetcher, url, SLICE_FETCH_MS, false, signal)
    if (r.kind === 'network') r = await safeFetch(this.deps.fetcher, url, SLICE_FETCH_MS, true, signal)
    if (r.kind === 'http') return { ok: false, status: r.status }
    if (r.kind !== 'body') return { ok: false, error: r.kind === 'network' ? r.error : undefined }
    const parsed = parseJson(r.text)
    return parsed.ok ? { ok: true, value: parsed.value, headers: r.headers || {} } : { ok: false, error: parseErrorName(parsed.error) }
  }

  /**
   * The reader's next `count` slices, joined, or why the first cannot be
   * shown. `onFirst` is called once it can; an extra one that failed, or is
   * not here by `extrasOver`, is left out.
   */
  private async readSlices (feedUrl: string, code: string, count: number, signal: FeedSignal, extrasOver: Promise<null>, onFirst: () => void): Promise<Cards | SliceMiss> {
    if (!isPubCode(code)) return { ok: false, reason: 'no-code', url: feedUrl }
    const started = this.now()
    const mUrl = manifestUrl(feedUrl, code)
    const manifest = await this.sliceJson(mUrl, signal)
    if (!manifest.ok) return { ...manifest, reason: 'manifest', url: mUrl, ms: this.now() - started }
    const ids = await this.deps.steps.pickSlices(sliceStepKey(code), manifestSliceIds(manifest.value), this.deps.readerId, count, this.rng)
    if (!ids.length) return { ok: false, reason: 'no-slices', url: mUrl }

    const [first, ...extras] = ids.map((id) => this.sliceJson(sliceUrl(feedUrl, id), signal))
    const url = sliceUrl(feedUrl, ids[0])
    const reply = await first
    if (!reply.ok) return { ...reply, reason: 'fetch', url, ms: this.now() - started }
    const file = feedFileOf(reply.value, manifest.headers)
    const listings = sliceListings(reply.value)
    if (!listings) return { ok: false, reason: 'empty', url }
    onFirst()

    const files: SliceFile[] = [{ id: ids[0], listings, rv: typeof file.config.rv === 'string' ? file.config.rv : null }]
    const more = await Promise.all(extras.map((extra) => Promise.race([extra, extrasOver])))
    more.forEach((extra, i) => {
      const list = extra && extra.ok ? sliceListings(extra.value) : null
      if (list) files.push({ id: ids[i + 1], listings: list, rv: null })
    })
    return { ok: true, file, ...joinSlices(files, manifest.value, code) }
  }

  // ── State slices: sports (section 4) and cars (section 3) ──────────────────

  private note (kind: LocalKind, why: SliceReadCode): void {
    this.sliceReads[kind] = why
  }

  /** A manifest's or slice file's JSON, or why it is not used; a file of ours that answered wrong is reported. */
  private async readSliceJson (url: string, stage: 'm' | 's', src: SliceSource, signal: FeedSignal): Promise<SliceRead> {
    const r = sliceReadOf(await safeFetch(this.deps.fetcher, url, STATE_SLICE_FETCH_MS, false, signal), stage)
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

  /**
   * The state's picked slice ids, or why there are none (`mnone` for no slice
   * or no manifest URL); `ok` with ids. Not dropped with the mix: the extra
   * cars of a house-ad card, asked for later, are picked here too.
   */
  private async slicePicks (src: SliceSource, n: number): Promise<Picks> {
    if (!src.manifestUrl) return noPicks('mnone')
    const r = await this.readSliceJson(src.manifestUrl, 'm', src, this.signal)
    if (!r.ok) return noPicks(r.why)
    const ids = manifestSlices(r.value, src.lane, src.state)
    if (!ids) return noPicks('mnone')
    return { ids: await this.deps.steps.pickSlices(src.key, ids, this.deps.readerId, n, this.rng), why: 'ok', light: bigSlices(r.value) }
  }

  /** The `n`th picked slice's listings, or none and why: the manifest's reason when it gave no such slice. */
  private async sliceList (src: SliceSource, picks: Picks, n: number, signal: FeedSignal): Promise<{ list: SellwildListing[] | null, why: SliceReadCode }> {
    const url = n < picks.ids.length ? src.sliceUrl(picks.ids[n], picks.light) : null
    if (!url) return { list: null, why: picks.why }
    const r = await this.readSliceJson(url, 's', src, signal)
    if (!r.ok) return { list: null, why: r.why }
    const list = sliceListings(r.value)
    return { list: list && picks.light ? photosOnCdn(list) : list, why: list ? 'ok' : 'sempty' }
  }

  /** The load's own slice, counted as its id, else `fallback`. Why is noted before the fallback is asked for: the mix may not wait for that. */
  private async mainSlice (src: SliceSource, picks: Picks, signal: FeedSignal, fallback: () => Promise<LocalFile>): Promise<LocalFile> {
    const { list, why } = await this.sliceList(src, picks, 0, signal)
    this.note(src.kind, why)
    return list ? { list, arm: picks.ids[0] } : fallback()
  }

  /**
   * A localized or car file's listings, or null when it did not load. Never
   * rejects. A file that answered wrong is reported (localized.fetch.*,
   * localized.parse.invalid); a 403 or 404 (no file for the state) and a
   * timeout are not.
   */
  private async listingsAt (url: string, signal: FeedSignal): Promise<SellwildListing[] | null> {
    const { result } = await fetchWithRetry(this.deps.fetcher, url, LOCAL_FILE_MS, this.delay, signal)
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
   * else the state file; for any other integration the state file. Never
   * rejects, and never settles once `signal` has gone off.
   */
  async stateSide (localized: LocalizedListingsIntegration, state: string, signal: FeedSignal = this.signal): Promise<LocalFile> {
    const slice = rotationSlice(localized.slices, this.deps.readerId, this.now(), this.rng)
    const file = async (): Promise<LocalFile> => ({
      list: await this.listingsAt(buildCacheUrl(localized, state, slice), signal),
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
      const list = await this.listingsAt(buildCacheUrl(localized, state, n), signal)
      return list && list.length ? { list, arm: localFileId(state, n) } : file()
    }
    try {
      return await this.mainSlice(src, await this.slicePicks(src, 1), signal, numbered)
    } catch (error) {
      return await this.sliceThrew(src, error, file)
    }
  }

  /**
   * The cars of a lane and state: the slice at the reader's place (and for
   * house-ad cards the next 2), else this hour's numbered file (and the 2
   * after it). Never rejects. `signal` drops `first` only.
   */
  carSide (cars: LocalCarsIntegration, state: string, signal: FeedSignal = this.signal): { first: () => Promise<LocalFile>, more: () => Promise<LocalFile[]> } {
    const slice = rotationSlice(cars.slices, this.deps.readerId, this.now(), this.rng)
    const src: SliceSource = {
      key: stateStepKey(cars.lane, state),
      kind: 'cars',
      lane: cars.lane,
      state,
      manifestUrl: carManifestUrl(cars.lane, state),
      sliceUrl: (id, light) => (light ? carSliceLightUrl : carSliceUrl)(cars.lane, id),
    }
    const numbered = async (n: number | null | undefined, until: FeedSignal): Promise<LocalFile> =>
      n ? { list: await this.listingsAt(carsFileUrl(cars, state, n), until), arm: localCarsFileId(cars.lane, state, n) } : NO_FILE
    // One manifest read a load, shared by the main file and the extras.
    let picks: Promise<Picks> | null = null
    const picked = () => picks || (picks = this.slicePicks(src, 1 + EXTRA_CAR_SLICES))
    const first = async (): Promise<LocalFile> => {
      const fallback = () => numbered(slice, signal)
      try {
        return await this.mainSlice(src, await picked(), signal, fallback)
      } catch (error) {
        return this.sliceThrew(src, error, fallback)
      }
    }
    const more = async (): Promise<LocalFile[]> => {
      const next = nextSlices(slice, cars.slices, EXTRA_CAR_SLICES)
      const extra = async (p: Picks, k: number): Promise<LocalFile> => {
        const { list } = await this.sliceList(src, p, k + 1, this.signal)
        return list ? { list, arm: p.ids[k + 1] } : numbered(next[k], this.signal)
      }
      // eslint-disable-next-line sellwild/catch-reports-failure -- FAILURES.md 9: `first` awaits the same picks and reports the throw
      const p = await picked().catch(() => noPicks('x'))
      return Promise.all((p.ids.length ? p.ids.slice(1) : next).map((_, k) => extra(p, k)))
    }
    return { first, more }
  }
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
