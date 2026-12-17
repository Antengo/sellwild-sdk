// The feed's events (spec/FEED-PARITY.md section 7): pure builders, and one
// feed load's exposure (the web's blockerCheck pf_* feed fields, sent as
// `feedView`). Every attribute is a string; empty ones are left out.

import { SDK_VERSION } from '../config'
import type { SdkEvent } from '../types'
import { dataSourceOf, type DealerLinkRule } from './link-rules'
import { MAX_EXTRA_LOCAL_FILES, listingIdOf, type LocalKind } from './local'
import { baseTag, feedCode, type FeedArmTag } from './slices'
import { scalarText } from './text'

/** Where feed events go: the SDK's events queue in an app, a list in tests. A sink that throws is reported (feed.sink.exception). */
export type FeedEventSink = (event: SdkEvent) => void

export const FEED_WIDGET_TYPE = 'app'
export const FEED_SURFACE = 'app'
/** pf_* counts cap here. */
export const MAX_FEED_COUNT = 9999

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

/** The load's `view`, sent when its first card is drawn. */
export function viewEvent (partnerCode: string): SdkEvent {
  return { event: 'view', attributes: clean([['surface', FEED_SURFACE], ['code', partnerCode], ['release', SDK_VERSION]]) }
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
 * - pf_cr / pf_lr: why the load's slice of a kind was or was not shown,
 *   whether or not a card was drawn.
 */
export class FeedExposure {
  private feedSeen = false
  private feedClicks = 0
  private feedClicksOffsite = 0
  private readonly locals: Partial<Record<LocalKind, LocalCounts[]>> = {}
  private readonly sliceReads: Partial<Record<LocalKind, string>> = {}

  constructor (private readonly tag: FeedArmTag | null, private readonly feedUrl: string) {}

  noteFeedSeen (): void {
    this.feedSeen = true
  }

  noteFeedClick (offsite: boolean): void {
    this.feedClicks++
    if (offsite) this.feedClicksOffsite++
  }

  /** A card drew a listing of a local file: the first file of a kind is pf_cf / pf_lf, the next 4 pf_cx / pf_lx. */
  noteLocalDrawn (kind: LocalKind, file: string): void {
    const files = this.locals[kind] || (this.locals[kind] = [])
    if (files.length > MAX_EXTRA_LOCAL_FILES || files.some((f) => f.file === file)) return
    files.push({ file, seen: new Set(), clicks: 0, offsite: 0 })
  }

  noteLocalSeen (kind: LocalKind, file: string, listingId: string): void {
    const c = this.countsOf(kind, file)
    if (c) c.seen.add(listingId)
  }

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

  private countsOf (kind: LocalKind, file: string): LocalCounts | undefined {
    const files = this.locals[kind]
    return files && files.find((f) => f.file === file)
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
