// One loaded feed as a host's list uses it (spec/FEED-PARITY.md sections 5,
// 6 and 7): the URL a tap opens and the click it sends, what each card
// counts once drawn and viewable, the list with the local listings mixed in
// (section 8.3), and the load's feedView event.
// Never throws to its caller: the only outside code it runs is the host's
// event sink, and a sink that throws is reported (feed.sink.exception).

import type { SellwildConfig, SellwildListing } from '../types'
import { logFailure } from '../failures'
import { clickEvent, feedViewEvent, sendFeedEvent, FeedExposure, type FeedEventSink } from './events'
import { linkRulesOf, type LinkRules } from './link-rules'
import { PRODUCT_URL, isOffsite, listingUrl, withWidgetUid, type ResolvedLink } from './links'
import { listingIdOf } from './local'
import { feedPartnerCode, type FeedLoad } from './loader'
import type { SliceSteps } from './steps'
import { ViewabilityTracker } from './viewability'
import type { SdkEvent } from '../types'

/** How a card draws a listing: a local car (and a slice card beside the cars) shows its place. */
export interface FeedCardLook {
  carLook: boolean
  place: string | null
}

export interface FeedSessionDeps {
  load: FeedLoad
  config: SellwildConfig
  steps: SliceSteps
  sink: FeedEventSink | null
  /** The reader id for sellwild.com links (`sw_wuid`); null when they may not carry it. */
  linkUid: string | null
  now?: () => number
  /** Drops what the load still waits for; called when it is over. */
  drop?: () => void
}

/** What a listing is known by: its id, or itself when it has none. */
const keyOf = (listing: SellwildListing): string | SellwildListing => listingIdOf(listing) ?? listing

export class FeedSession {
  readonly load: FeedLoad
  readonly exposure: FeedExposure
  readonly viewability = new ViewabilityTracker()
  private slug: string
  private bhTag: string | undefined
  private readonly code: string
  /** The remote config's linkRules (spec 5): none means links open as given and taps send `click`. */
  private readonly rules: LinkRules
  private readonly byId = new Map<string, SellwildListing>()
  private readonly drawn = new Set<string | SellwildListing>()
  /** Cars a house-ad card shows: on no list, so not in pf_ids. */
  private readonly houseIds = new Set<string>()
  private readonly now: () => number
  private feedViewSent = false
  private over = false

  constructor (private readonly deps: FeedSessionDeps) {
    this.load = deps.load
    this.slug = deps.config.slug || ''
    this.bhTag = deps.config.bhTag
    this.code = feedPartnerCode(deps.config)
    this.rules = linkRulesOf(deps.config.remote)
    this.now = deps.now || Date.now
    this.exposure = new FeedExposure(deps.load.tag, deps.load.feedUrl, deps.load.sliceReads)
    this.list(deps.load.listings)
  }

  /** `listings` are on the host's list: found by id from now on, and counted as its cards. */
  private list (listings: readonly SellwildListing[]): void {
    for (const l of listings) {
      const id = listingIdOf(l)
      if (id === null) continue
      this.houseIds.delete(id)
      if (!this.byId.has(id)) this.byId.set(id, l)
    }
  }

  /** The app's `slug` and `bhTag` changed: links and taps use them from now on, with no new load. */
  update (config: Partial<Pick<SellwildConfig, 'slug' | 'bhTag'>>): void {
    this.slug = config.slug || ''
    this.bhTag = config.bhTag
  }

  /**
   * The list to show once the local listings came: `mixed` in its order, with
   * no card the reader has seen moved. Everything from the top down to the
   * last card that has been on screen (reportVisibility, cardDrawn, a tap)
   * stays in its place; the rest of `mixed` follows, no listing twice. Null
   * once the load is over. loadSellwildFeed calls it: its `mixed` is this list.
   */
  mixIn (mixed: readonly SellwildListing[]): SellwildListing[] | null {
    if (this.over) return null
    const shown = this.load.listings
    const placed = new Set<string | SellwildListing>()
    let kept = 0
    shown.forEach((l, i) => {
      const key = keyOf(l)
      // A listing the feed holds twice is known by its first card.
      if (!placed.has(key) && this.drawn.has(key)) kept = i + 1
      placed.add(key)
    })
    const out = shown.slice(0, kept)
    placed.clear()
    for (const l of out) placed.add(keyOf(l))
    for (const l of mixed) {
      if (placed.has(keyOf(l))) continue
      placed.add(keyOf(l))
      out.push(l)
    }
    this.list(out)
    return out
  }

  private send (e: SdkEvent | null): void {
    sendFeedEvent(this.deps.sink, e)
  }

  /** A listing by its card id (the listing id), or the listing itself. */
  private listingOf (card: SellwildListing | string): SellwildListing | null {
    if (card && typeof card === 'object') return card
    return this.byId.get(String(card)) || null
  }

  /** An extra car a host shows in a house-ad card: found by id like the load's own listings. */
  remember (listing: SellwildListing): void {
    const id = listingIdOf(listing)
    if (id === null || this.byId.has(id)) return
    this.byId.set(id, listing)
    this.houseIds.add(id)
  }

  /** A card drew `card`: its local file is counted, once per listing. */
  cardDrawn (card: SellwildListing | string): void {
    const listing = this.listingOf(card)
    if (!listing) return
    const key = keyOf(listing)
    if (this.drawn.has(key)) return
    this.drawn.add(key)
    const local = this.load.localTagOf(listing)
    if (local) this.exposure.noteLocalDrawn(local.kind, local.file)
  }

  /** A card of `card` became viewable: the feed is seen, a local card counts, and its slice moves the reader on. */
  cardViewable (card: SellwildListing | string): void {
    const listing = this.listingOf(card)
    if (!listing) return
    this.cardDrawn(listing)
    this.exposure.noteFeedSeen()
    const local = this.load.localTagOf(listing)
    const id = listingIdOf(listing)
    if (id !== null) {
      if (!this.houseIds.has(id)) this.exposure.noteListingSeen(id)
      if (local) this.exposure.noteLocalSeen(local.kind, local.file, id)
    }
    const file = this.load.stepFileOf(listing)
    // noteSeen never rejects: a storage failure is reported inside it.
    if (file) void this.deps.steps.noteSeen(file)
  }

  /**
   * The host's report of how much of a card is on screen (0..1). A card
   * with any share is drawn; one at 50% or more for a continuous second is
   * viewable (once per load). Returns true when this report made it viewable.
   */
  reportVisibility (card: SellwildListing | string, visibleFraction: number, now: number = this.now()): boolean {
    const listing = this.listingOf(card)
    const id = listing ? listingIdOf(listing) : null
    if (!listing || id === null) return false
    if (visibleFraction > 0) this.cardDrawn(listing)
    if (!this.viewability.report(id, visibleFraction, now)) return false
    this.cardViewable(listing)
    return true
  }

  /** Cards that have now been in view for the full second since their last report; call on a timer while `viewability.pending()`. */
  tick (now: number = this.now()): string[] {
    const ids = this.viewability.tick(now)
    for (const id of ids) this.cardViewable(id)
    return ids
  }

  /** The app went to the background (false: see leave) or came back. */
  setForeground (foreground: boolean): void {
    this.viewability.setForeground(foreground)
    if (!foreground) this.leave()
  }

  /** The URL a tap on `card` opens: the web's listing link, with the reader id on sellwild.com links. */
  urlFor (card: SellwildListing | string): string {
    return this.resolve(card).url
  }

  private resolve (card: SellwildListing | string): ResolvedLink {
    const listing = this.listingOf(card)
    const id = listing ? listingIdOf(listing) : typeof card === 'string' ? card : ''
    if (!listing) return { url: withWidgetUid(`${PRODUCT_URL}/${id || ''}`, this.deps.linkUid), failures: [] }
    const r = listingUrl(
      { id: id || '', url: listing.url, dataSourceId: listing.dataSourceId, remote_url: listing.remote_url },
      this.load.tag,
      this.code,
      this.bhTag,
      this.rules,
    )
    return { url: withWidgetUid(r.url, this.deps.linkUid), failures: r.failures }
  }

  /**
   * A tap on `card`: reports a refused link, counts the card as drawn and the
   * click (a local card's for its file, any other for the feed) and sends
   * `click`, or the dealer rule's click event for a dealer listing. Returns
   * the URL to open.
   */
  tap (card: SellwildListing | string): string {
    const r = this.resolve(card)
    for (const f of r.failures) logFailure({ code: f.code, component: 'listings', severity: 'warn', message: f.message })
    const listing = this.listingOf(card)
    if (listing) {
      this.cardDrawn(listing)
      const offsite = isOffsite(r.url)
      const local = this.load.localTagOf(listing)
      if (local) this.exposure.noteLocalClick(local.kind, local.file, offsite)
      else this.exposure.noteFeedClick(offsite)
      this.send(clickEvent(listing, this.slug, this.code, this.load.tag, this.rules.dealer))
    }
    return r.url
  }

  /**
   * The reader left but may come back: sends the load's `feedView` once they
   * have seen or tapped anything. Else it waits, also with only a pf_cr or
   * pf_lr to say, so what they see and tap once back still counts. The load
   * goes on: its local listings may still be mixed in.
   */
  leave (): void {
    if (this.exposure.hasCounts()) this.sendFeedView()
  }

  /**
   * The load is over (a new one replaces it, or its list is gone): sends its
   * `feedView`, once, when there is anything to send, and drops what it still
   * waited for. Local listings that come now are not mixed in.
   */
  finish (): void {
    this.over = true
    if (this.deps.drop) this.deps.drop()
    this.sendFeedView()
  }

  private sendFeedView (): void {
    if (this.feedViewSent) return
    const event = feedViewEvent(this.exposure, this.code)
    if (!event) return
    this.feedViewSent = true
    this.send(event)
  }

  /** How a card draws `card`: a local car (or a slice card beside the cars) shows its place on the price line. */
  look (card: SellwildListing | string): FeedCardLook {
    const listing = this.listingOf(card)
    if (!listing) return { carLook: false, place: null }
    const place = typeof listing.locationText === 'string' && listing.locationText.trim() ? listing.locationText.trim() : null
    const local = this.load.localTagOf(listing)
    const car = !!local && local.kind === 'cars' && place !== null
    const carLook = car || (this.load.hasCarLanes && this.load.sliceOf(listing) !== null)
    return { carLook, place: carLook ? place : null }
  }
}
