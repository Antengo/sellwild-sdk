// The listings feed with web widget parity (spec/FEED-PARITY.md), for a JS
// host that draws its own list: React Native's useSellwildListings, or any
// app on core. loadSellwildFeed gives the cards as soon as they are in, the
// same cards with the reader's local listings among them a moment later, and
// a session that resolves taps and counts views.

import type { SellwildConfig, SellwildListing } from '../types'
import { eventQueue } from '../api'
import { logFailure } from '../failures'
import { coerceFlag } from '../failures/core'
import { FeedSurface, sendFeedEvent, type FeedEventSink } from './events'
import { createFetchFetcher, type FeedDelay, type FeedFetcher } from './fetch'
import { FeedLoader, feedPartnerCode, type FeedLoad } from './loader'
import { FeedSession } from './session'
import { SliceSteps } from './steps'
import { sharedMemoryStorage, type FeedStorage } from './storage'
import { readReaderIdWithin } from './uid'
import { FeedDrop, HOST_WAIT_MS, untilDropped, within, type FeedSignal } from './wait'

export * from './hash'
export * from './slices'
export * from './local'
export * from './link-rules'
export * from './links'
export * from './fetch'
export * from './webp'
export * from './storage'
export * from './wait'
export * from './steps'
export * from './uid'
export * from './events'
export * from './viewability'
export * from './loader'
export * from './session'

export interface SellwildFeedOptions {
  /**
   * Where the reader id and slice steps are kept (AsyncStorage, localStorage,
   * ...). Default: memory for this run. A read that takes over a second is not
   * waited for: that load goes on with no reader id.
   */
  storage?: FeedStorage
  /** Where events go. Default: the SDK's events queue (off when `config.eventsEnabled` is false). */
  sink?: FeedEventSink
  /** The feed on screen these listings are for: pass the same one for every load of it, so its `view` goes once. Default: a new one per load. */
  surface?: FeedSurface
  /**
   * The reader's state (two letters) when the host knows it; else
   * `config.geo.state`, else the region header of the reply that brought the
   * cards. A callback is waited for one second.
   */
  geoState?: string | null | (() => string | null | undefined | Promise<string | null | undefined>)
  /**
   * Whether links to sellwild.com may carry the reader id as `sw_wuid`, so
   * sellwild.com can match the visit. Only the host knows: say true when the
   * person has not refused tracking. A callback is waited for one second.
   * Default: false.
   */
  linkUid?: boolean | (() => boolean | Promise<boolean>)
  /** The GET the feed uses. Default: global fetch with a deadline. */
  fetcher?: FeedFetcher
  /**
   * Drops the load when it goes off: requests are aborted, nothing more is
   * reported, and the load answers `{ ok: false, dropped: true }`. Use it when
   * a newer load takes its place or the list is gone. A load that was shown
   * ends with `session.finish()`, which drops the rest too.
   */
  signal?: FeedSignal
  rng?: () => number
  now?: () => number
  delay?: FeedDelay
}

export type SellwildFeedResult =
  | {
    ok: true
    /** The cards, to draw at once. */
    listings: SellwildListing[]
    /**
     * The list to draw next: the same cards with the reader's local listings
     * (cars, sports) among them, none moved that the session knows was on
     * screen. Comes once, 2 seconds after `listings` at the latest. Null when
     * there is nothing to mix in or the load is over: keep `listings`. Never
     * rejects.
     */
    mixed: Promise<SellwildListing[] | null>
    session: FeedSession
    /** The reader id, or null when storage did not give it in time. */
    uid: string | null
  }
  | {
    ok: false
    error: string
    status?: number
    /** The host dropped the load (`signal`): not a failure, nothing to show for it. */
    dropped?: true
  }

const DROPPED: SellwildFeedResult = { ok: false, error: 'the load was dropped', dropped: true }

/**
 * Loads the listings feed as the web widget does: the same listings, in the
 * same order, for the same reader, with slices, sports and local cars when
 * remote config turns them on.
 *
 * Draw `listings`, then `await mixed` and draw that list when it is not null.
 * Tell the session what is on screen (`session.reportVisibility`) meanwhile:
 * it keeps those cards in their place. When the list goes away or a new load
 * replaces this one, call `session.finish()`.
 *
 * Never rejects: a feed that cannot be read gives `{ ok: false, error }`.
 * Failures go through logFailure (contracts/FAILURES.md), each once, at the
 * layer that sees it.
 */
export async function loadSellwildFeed (config: SellwildConfig, options: SellwildFeedOptions = {}): Promise<SellwildFeedResult> {
  try {
    const drop = new FeedDrop(options.signal)
    return await untilDropped<SellwildFeedResult>(loadFeed(config, options, drop), drop, DROPPED)
  } catch (error) {
    logFailure({ code: 'feed.load.exception', component: 'feed', message: 'the feed load threw; no listings shown', error })
    return { ok: false, error: error instanceof Error ? error.message : 'feed load failed' }
  }
}

async function loadFeed (config: SellwildConfig, options: SellwildFeedOptions, drop: FeedDrop): Promise<SellwildFeedResult> {
  const sink: FeedEventSink | null = options.sink || (coerceFlag(config.eventsEnabled, true) ? (e) => eventQueue.push(e) : null)
  const useId = (id: string): void => {
    if (!options.sink) eventQueue.setUid(id)
  }
  // Asked together: nothing of the app's holds the first request back over HOST_WAIT_MS.
  const storage = options.storage || sharedMemoryStorage
  const geo = within(hostGeoState(options.geoState), HOST_WAIT_MS, () => null)
  const mayLink = within(hostLinkUid(options.linkUid), HOST_WAIT_MS, () => false)
  const uid = await readReaderIdWithin(storage, HOST_WAIT_MS, useId)
  if (uid) useId(uid)
  // Asked to load: needs no answer, as on iOS and Android. After the id, so it carries it.
  sendFeedEvent(sink, (options.surface || new FeedSurface()).viewEvent(feedPartnerCode(config)))
  const geoState = await geo
  const linkUid = await mayLink ? uid : null
  if (drop.aborted) return DROPPED

  const steps = new SliceSteps(storage)
  const loader = new FeedLoader({
    fetcher: options.fetcher || createFetchFetcher(),
    steps,
    readerId: uid,
    geoState,
    rng: options.rng,
    now: options.now,
    delay: options.delay,
    signal: drop,
  })
  const result = await loader.load(config)
  if (!result.ok) return result
  const session = new FeedSession({ load: result.load, config, steps, sink, linkUid, now: options.now, drop: () => drop.abort() })
  return { ok: true, listings: result.load.listings, mixed: mixedList(result.load, session), session, uid }
}

/** The mixed list as the session lets it be shown; null when there is none, or mixing it threw (reported). */
async function mixedList (load: FeedLoad, session: FeedSession): Promise<SellwildListing[] | null> {
  try {
    const mixed = await load.mixed
    return mixed && session.mixIn(mixed)
  } catch (error) {
    logFailure({ code: 'feed.load.exception', component: 'feed', severity: 'warn', message: 'mixing the local listings in threw; the feed stays as it was', error, context: { step: 'mix' } })
    return null
  }
}

/** Whether the host lets links carry the reader id; no when it does not say or its callback throws (reported). */
async function hostLinkUid (given: SellwildFeedOptions['linkUid']): Promise<boolean> {
  try {
    return (typeof given === 'function' ? await given() : given) === true
  } catch (error) {
    logFailure({ code: 'feed.load.exception', component: 'feed', severity: 'warn', message: "the host's linkUid callback threw; links go without the reader id", error, context: { step: 'linkUid' } })
    return false
  }
}

/** The host's geo state, two letters or more as given; null when it gives none or its callback throws (reported). */
async function hostGeoState (given: SellwildFeedOptions['geoState']): Promise<string | null> {
  try {
    const g = typeof given === 'function' ? await given() : given
    return typeof g === 'string' && g.trim() ? g : null
  } catch (error) {
    logFailure({ code: 'feed.load.exception', component: 'geo', severity: 'warn', message: "the host's geoState callback threw; the config or feed state is used", error, context: { step: 'geo' } })
    return null
  }
}
