// One loaded feed as a host's list uses it (spec/FEED-PARITY.md sections 5,
// 6 and 7): the URL a tap opens and the click it sends, what each card
// counts once drawn and viewable, and the load's view and feedView events.
// Never throws to its caller: the only outside code it runs is the host's
// event sink, and a sink that throws is reported (feed.sink.exception).

import type { SellwildConfig, SellwildListing } from '../types'
import { logFailure } from '../failures'
import { clickEvent, feedViewEvent, viewEvent, FeedExposure, type FeedEventSink } from './events'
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
  uid: string | null
  now?: () => number
}

export class FeedSession {
  readonly load: FeedLoad
  readonly exposure: FeedExposure
  readonly viewability = new ViewabilityTracker()
  private readonly config: SellwildConfig
  private readonly code: string
  /** The remote config's linkRules (spec 5): none means links open as given and taps send `click`. */
  private readonly rules: LinkRules
  private readonly byId = new Map<string, SellwildListing>()
  private readonly drawn = new Set<string>()
  private readonly now: () => number
  private viewSent = false
  private feedViewSent = false

  constructor (private readonly deps: FeedSessionDeps) {
    this.load = deps.load
    this.config = deps.config
    this.code = feedPartnerCode(deps.config)
    this.rules = linkRulesOf(deps.config.remote)
    this.now = deps.now || Date.now
    this.exposure = new FeedExposure(deps.load.tag, deps.load.feedUrl)
    const reads = deps.load.sliceReads
    for (const kind of Object.keys(reads) as Array<keyof typeof reads>) {
      const why = reads[kind]
      if (why) this.exposure.noteSliceRead(kind, why)
    }
    for (const l of deps.load.listings) {
      const id = listingIdOf(l)
      if (id !== null && !this.byId.has(id)) this.byId.set(id, l)
    }
  }

  private send (e: SdkEvent | null): void {
    if (!e || !this.deps.sink) return
    try {
      this.deps.sink(e)
    } catch (error) {
      // Analytics never take the feed down.
      logFailure({ code: 'feed.sink.exception', component: 'feed', severity: 'warn', message: `the feed's event sink threw on ${e.event}; that event is lost`, error })
    }
  }

  /** A listing by its card id (the listing id), or the listing itself. */
  private listingOf (card: SellwildListing | string): SellwildListing | null {
    if (card && typeof card === 'object') return card
    return this.byId.get(String(card)) || null
  }

  /** The load's listings plus any extra car a host shows in a house-ad card. */
  remember (listing: SellwildListing): void {
    const id = listingIdOf(listing)
    if (id !== null && !this.byId.has(id)) this.byId.set(id, listing)
  }

  /** A card drew `card`: its local file is counted, and the load's first card sends `view`. */
  cardDrawn (card: SellwildListing | string): void {
    const listing = this.listingOf(card)
    if (!listing) return
    const id = listingIdOf(listing)
    if (id !== null) {
      if (this.drawn.has(id)) return
      this.drawn.add(id)
    }
    const local = this.load.localTagOf(listing)
    if (local) this.exposure.noteLocalDrawn(local.kind, local.file)
    if (!this.viewSent) {
      this.viewSent = true
      this.send(viewEvent(this.code))
    }
  }

  /** A card of `card` became viewable: the feed is seen, a local card counts, and its slice moves the reader on. */
  cardViewable (card: SellwildListing | string): void {
    const listing = this.listingOf(card)
    if (!listing) return
    this.cardDrawn(listing)
    this.exposure.noteFeedSeen()
    const local = this.load.localTagOf(listing)
    const id = listingIdOf(listing)
    if (local && id !== null) this.exposure.noteLocalSeen(local.kind, local.file, id)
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

  /** The app went to the background (true sends the load's feedView) or came back. */
  setForeground (foreground: boolean): void {
    this.viewability.setForeground(foreground)
    if (!foreground) this.finish()
  }

  /** The URL a tap on `card` opens: the web's listing link, with the reader id on sellwild.com links. */
  urlFor (card: SellwildListing | string): string {
    return this.resolve(card).url
  }

  private resolve (card: SellwildListing | string): ResolvedLink {
    const listing = this.listingOf(card)
    const id = listing ? listingIdOf(listing) : typeof card === 'string' ? card : ''
    if (!listing) return { url: withWidgetUid(`${PRODUCT_URL}/${id || ''}`, this.deps.uid), failures: [] }
    const r = listingUrl(
      { id: id || '', url: listing.url, dataSourceId: listing.dataSourceId, remote_url: listing.remote_url },
      this.load.tag,
      this.code,
      this.config.bhTag,
      this.rules,
    )
    return { url: withWidgetUid(r.url, this.deps.uid), failures: r.failures }
  }

  /**
   * A tap on `card`: reports a refused link, counts the click (a local
   * card's for its file, any other for the feed) and sends `click`, or the
   * dealer rule's click event for a dealer listing. Returns the URL to open.
   */
  tap (card: SellwildListing | string): string {
    const r = this.resolve(card)
    for (const f of r.failures) logFailure({ code: f.code, component: 'listings', severity: 'warn', message: f.message })
    const listing = this.listingOf(card)
    if (listing) {
      const offsite = isOffsite(r.url)
      const local = this.load.localTagOf(listing)
      if (local) this.exposure.noteLocalClick(local.kind, local.file, offsite)
      else this.exposure.noteFeedClick(offsite)
      this.send(clickEvent(listing, this.config.slug || '', this.code, this.load.tag, this.rules.dealer))
    }
    return r.url
  }

  /** Sends the load's `feedView` once (the app went to the background, or the feed left the screen). */
  finish (): void {
    if (this.feedViewSent) return
    this.feedViewSent = true
    this.send(feedViewEvent(this.exposure, this.code))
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
