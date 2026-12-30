// The listings feed with web widget parity (spec/FEED-PARITY.md), for a JS
// host that draws its own list: React Native's useSellwildListings, or any
// app on core. loadSellwildFeed reads the feed and returns a session that
// resolves taps and counts views.

import type { SellwildConfig, SellwildListing } from '../types'
import { eventQueue } from '../api'
import { logFailure } from '../failures'
import { FeedSurface, sendFeedEvent, type FeedEventSink } from './events'
import { createFetchFetcher, type FeedFetcher } from './fetch'
import { FeedLoader } from './loader'
import { FeedSession } from './session'
import { SliceSteps } from './steps'
import { sharedMemoryStorage, type FeedStorage } from './storage'
import { readReaderId } from './uid'

export * from './hash'
export * from './slices'
export * from './local'
export * from './link-rules'
export * from './links'
export * from './fetch'
export * from './storage'
export * from './steps'
export * from './uid'
export * from './events'
export * from './viewability'
export * from './loader'
export * from './session'

export interface SellwildFeedOptions {
  /** Where the reader id and slice steps are kept (AsyncStorage, localStorage, ...). Default: memory for this run. */
  storage?: FeedStorage
  /** Where events go. Default: the SDK's events queue (off when `config.eventsEnabled` is false). */
  sink?: FeedEventSink
  /** The feed on screen these listings are for: pass the same one for every load of it, so its `view` goes once. Default: a new one per load. */
  surface?: FeedSurface
  /** The reader's state (two letters) when the host knows it; else `config.geo.state`, else the feed's CloudFront region header. */
  geoState?: string | null | (() => string | null | undefined | Promise<string | null | undefined>)
  /** The GET the feed uses. Default: global fetch with a deadline. */
  fetcher?: FeedFetcher
  rng?: () => number
  now?: () => number
  delay?: (ms: number) => Promise<void>
}

export type SellwildFeedResult =
  | { ok: true, listings: SellwildListing[], session: FeedSession, uid: string }
  | { ok: false, error: string, status?: number }

/**
 * Loads the listings feed as the web widget does: the same listings, in the
 * same order, for the same reader, with slices, sports and local cars when
 * remote config turns them on. Never rejects: a feed that cannot be read
 * gives `{ ok: false, error }`. Failures go through logFailure
 * (contracts/FAILURES.md), each once, at the layer that sees it.
 */
export async function loadSellwildFeed (config: SellwildConfig, options: SellwildFeedOptions = {}): Promise<SellwildFeedResult> {
  try {
    const defaultSink = !options.sink
    const sink: FeedEventSink | null = options.sink || (config.eventsEnabled === false ? null : (e) => eventQueue.push(e))
    const storage = options.storage || sharedMemoryStorage
    const uid = await readReaderId(storage)
    if (defaultSink) eventQueue.setUid(uid)
    // Asked to load: needs no answer, as on iOS and Android. After setUid, so it carries the reader id.
    sendFeedEvent(sink, (options.surface || new FeedSurface()).viewEvent(config.partnerCode))
    const geoState = await hostGeoState(options.geoState)
    const steps = new SliceSteps(storage)
    const loader = new FeedLoader({
      fetcher: options.fetcher || createFetchFetcher(),
      steps,
      readerId: uid,
      geoState,
      rng: options.rng,
      now: options.now,
      delay: options.delay,
    })
    const result = await loader.load(config)
    if (!result.ok) return result
    const session = new FeedSession({ load: result.load, config, steps, sink, uid, now: options.now })
    return { ok: true, listings: result.load.listings, session, uid }
  } catch (error) {
    logFailure({ code: 'feed.load.exception', component: 'feed', message: 'the feed load threw; no listings shown', error })
    return { ok: false, error: error instanceof Error ? error.message : 'feed load failed' }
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
