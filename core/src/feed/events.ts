// The feed's events (spec/FEED-PARITY.md section 7): their builders, sending
// one to the host's sink, and one feed load's exposure (the web's
// blockerCheck pf_* feed fields, sent as `feedView`). Every attribute is a
// string; empty ones are left out.

import { SDK_VERSION } from '../config'
import { newUid } from '../event-queue'
import { logFailure } from '../failures'
import type { SdkEvent } from '../types'
import { dataSourceOf, type DealerLinkRule } from './link-rules'
import { MAX_EXTRA_LOCAL_FILES, listingIdOf, type LocalKind } from './local'
import { baseTag, feedCode, type FeedArmTag } from './slices'
import { scalarText } from './text'

/** Where feed events go: the SDK's events queue in an app, a list in tests. A sink that throws is reported (feed.sink.exception). */
export type FeedEventSink = (event: SdkEvent) => void

export const FEED_WIDGET_TYPE = 'app'
/** `surface` of a listings feed, as the native SDKs send it (SellwildFirstAdViewedGuard). */
export const FEED_SURFACE = 'feed'
/** pf_* counts cap here. */
export const MAX_FEED_COUNT = 9999
/** pf_ids holds at most this many listings. */
export const MAX_SEEN_IDS = 40
/** A listing id pf_ids may hold; any other is left out. */
const SEEN_ID = /^[0-9]{1,20}$/

function clean (pairs: Array<[string, unknown]>): Record<string, string> {
  const out: Record<string, string> = {}
  for (const [k, v] of pairs) {
    if (v === undefined || v === null) continue
    const s = scalarText(v)
    if (s !== '') out[k] = s
  }
  return out
}

/**
 * A tap on a listing card: the dealer rule's `clickEvent` for a listing of its
 * data source (the car dealer feed), else `click`. Null without an id.
 */
export function clickEvent (
  listing: { id?: unknown, dataSourceId?: unknown },
  slug: string,
  partnerCode: string,
  tag: Partial<FeedArmTag> | null | undefined,
  dealer: DealerLinkRule | null = null,
): SdkEvent | null {
  const id = listingIdOf(listing)
  if (!id) return null
  return {
    event: dealer && dataSourceOf(listing.dataSourceId) === dealer.dataSource ? dealer.clickEvent : 'click',
    label: id,
    attributes: clean([
      // An ad's click is `click` too: `target` tells them apart.
      ['target', 'listing'],
      ['dataSourceId', listing.dataSourceId],
      ['widgetType', FEED_WIDGET_TYPE],
      ['widgetName', slug],
      ['code', partnerCode],
      ['version', SDK_VERSION],
      ['release', SDK_VERSION],
      ['swx', tag?.swx],
      ['swr', tag?.swr],
      ['swv', tag?.swv],
    ]),
  }
}

/**
 * One feed on screen, however often it loads: its `view` goes once, when the
 * feed is first asked to load, with an id of its own. The same rule and
 * attributes as the native SDKs' `view`, under the feed's own partner code as
 * its other events are: the last configured partner may be another one, or
 * none. A host that loads a feed again (a refresh, a new listings URL) passes
 * the same surface.
 */
export class FeedSurface {
  readonly viewId = newUid()
  private viewSent = false

  /** `view` the first time, null after. */
  viewEvent (partnerCode: string): SdkEvent | null {
    if (this.viewSent) return null
    this.viewSent = true
    return { event: 'view', attributes: clean([['surface', FEED_SURFACE], ['view_id', this.viewId], ['code', partnerCode]]) }
  }
}

/** Hands `event` to the host's sink. A sink that throws loses the event, which is reported; it never takes the feed down. */
export function sendFeedEvent (sink: FeedEventSink | null, event: SdkEvent | null): void {
  if (!event || !sink) return
  try {
    sink(event)
  } catch (error) {
    logFailure({ code: 'feed.sink.exception', component: 'feed', severity: 'warn', message: `the feed's event sink threw on ${event.event}; that event is lost`, error })
  }
}

/** The load's `feedView` with the pf_* fields, or null when there is nothing to send. */
export function feedViewEvent (exposure: FeedExposure, partnerCode: string): SdkEvent | null {
  const pf = exposure.attributes()
  if (!Object.keys(pf).length) return null
  return { event: 'feedView', attributes: { ...clean([['code', partnerCode], ['release', SDK_VERSION]]), ...pf } }
}

interface LocalCounts { file: string, seen: Set<string>, clicks: number, offsite: number }

const LOCAL_PREFIX: Record<LocalKind, string> = { cars: 'pf_c', local: 'pf_l' }
const KINDS: LocalKind[] = ['cars', 'local']

const count = (n: number): string => String(Math.min(Math.max(0, Math.round(n)), MAX_FEED_COUNT))

/**
 * One feed load's exposure, sent as `feedView`:
 * - pf_fx / pf_fr / pf_fv / pf_fc once a card of the feed was viewable,
 *   with pf_fk (clicks on non-local cards) and pf_fo (of them, the ones that
 *   left sellwild.com).
 * - Per local kind (cars pf_c*, sports pf_l*), once a card of that kind was
 *   drawn: f the first file drawn, s its listings seen (viewable, each once),
 *   k its clicks, o its off-site clicks; x the next files seen or clicked as
 *   `file:seen:clicks:offsite`, comma-separated, at most 4.
 * - pf_ids: the listings whose cards were viewable, in the order seen, not a
 *   house card's.
 * - pf_cr / pf_lr: why the load's slice of a kind was or was not shown,
 *   whether or not a card was drawn.
 */
export class FeedExposure {
  private feedSeen = false
  private feedClicks = 0
  private feedClicksOffsite = 0
  private readonly locals: Partial<Record<LocalKind, LocalCounts[]>> = {}
  private readonly seenIds = new Set<string>()

  /** `sliceReads` is the load's own record, read when the event is made: a local file may answer after the cards are up. */
  constructor (
    private readonly tag: FeedArmTag | null,
    private readonly feedUrl: string,
    private readonly sliceReads: Partial<Record<LocalKind, string>> = {},
  ) {}

  noteFeedSeen (): void {
    this.feedSeen = true
  }

  /** A listing's own card was viewable: its id goes in pf_ids. */
  noteListingSeen (id: string): void {
    if (SEEN_ID.test(id) && this.seenIds.size < MAX_SEEN_IDS) this.seenIds.add(id)
  }

  noteFeedClick (offsite: boolean): void {
    this.feedClicks++
    if (offsite) this.feedClicksOffsite++
  }

  /** A card drew a listing of a local file: the first file of a kind is pf_cf / pf_lf, the next 4 pf_cx / pf_lx. */
  noteLocalDrawn (kind: LocalKind, file: string): void {
    const files = this.filesOf(kind)
    if (files.length > MAX_EXTRA_LOCAL_FILES || files.some((f) => f.file === file)) return
    files.push({ file, seen: new Set(), clicks: 0, offsite: 0 })
  }

  /** A local card was viewable, so it was drawn too. */
  noteLocalSeen (kind: LocalKind, file: string, listingId: string): void {
    const c = this.countsOf(kind, file)
    if (c) c.seen.add(listingId)
  }

  /** A local card was tapped, so it was drawn too. */
  noteLocalClick (kind: LocalKind, file: string, offsite: boolean): void {
    const c = this.countsOf(kind, file)
    if (!c) return
    c.clicks++
    if (offsite) c.offsite++
  }

  /** Why the load's slice of a kind was or was not shown; the last read wins. */
  noteSliceRead (kind: LocalKind, why: string): void {
    this.sliceReads[kind] = why
  }

  private filesOf (kind: LocalKind): LocalCounts[] {
    return this.locals[kind] || (this.locals[kind] = [])
  }

  /** A file's counts, noted as drawn first; none past the 5 files of a kind. */
  private countsOf (kind: LocalKind, file: string): LocalCounts | undefined {
    this.noteLocalDrawn(kind, file)
    return this.filesOf(kind).find((f) => f.file === file)
  }

  /** Whether the reader has seen a card or tapped a local one; pf_cr and pf_lr alone are not a reader's doing. */
  hasCounts (): boolean {
    return this.feedSeen || KINDS.some((kind) => (this.locals[kind] || []).some((f) => f.clicks > 0))
  }

  attributes (): Record<string, string> {
    const out: Record<string, string> = {}
    if (this.feedSeen) {
      const t = this.tag || baseTag('')
      out.pf_fx = t.swx
      out.pf_fr = t.swr
      if (t.swv) out.pf_fv = t.swv
      const code = t.swc || feedCode(this.feedUrl)
      if (code) out.pf_fc = code
      out.pf_fk = count(this.feedClicks)
      out.pf_fo = count(this.feedClicksOffsite)
    }
    if (this.seenIds.size) out.pf_ids = Array.from(this.seenIds).join(',')
    for (const kind of KINDS) {
      const p = LOCAL_PREFIX[kind]
      const why = this.sliceReads[kind]
      if (why) out[`${p}r`] = why
      const files = this.locals[kind]
      if (!files || !files.length) continue
      const [first, ...extra] = files
      out[`${p}f`] = first.file
      out[`${p}s`] = count(first.seen.size)
      out[`${p}k`] = count(first.clicks)
      out[`${p}o`] = count(first.offsite)
      const shown = extra.filter((f) => f.seen.size > 0 || f.clicks > 0)
      if (shown.length) out[`${p}x`] = shown.map((f) => [f.file, count(f.seen.size), count(f.clicks), count(f.offsite)].join(':')).join(',')
    }
    return out
  }
}
