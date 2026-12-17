// The listings feed with web widget parity (spec/FEED-PARITY.md), for a JS
// host that draws its own list: React Native's useSellwildListings, or any
// app on core. loadSellwildFeed reads the feed and returns a session that
// resolves taps and counts views.

import type { SellwildConfig, SellwildListing } from '../types'
import { eventQueue } from '../api'
import { FailureReporter, type FeedClient, type FeedEventSink } from './failures'
import { createFetchFetcher, type FeedFetcher } from './fetch'
import { FeedLoader } from './loader'
import { FeedSession } from './session'
import { SliceSteps } from './steps'
import { sharedMemoryStorage, type FeedStorage } from './storage'
import { readReaderId } from './uid'

export * from './hash'
export * from './slices'
export * from './local'
export * from './links'
export * from './fetch'
export * from './failures'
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
  /** The reader's state (two letters) when the host knows it; else `config.geo.state`, else the feed's CloudFront region header. */
  geoState?: string | null | (() => string | null | undefined | Promise<string | null | undefined>)
  /** The GET the feed uses. Default: global fetch with a deadline. */
  fetcher?: FeedFetcher
  /** `client` on failure events. Default `rn`. */
  client?: FeedClient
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
 * gives `{ ok: false, error }`.
 */
export async function loadSellwildFeed (config: SellwildConfig, options: SellwildFeedOptions = {}): Promise<SellwildFeedResult> {
  try {
    const defaultSink = !options.sink
    const sink: FeedEventSink | null = options.sink || (config.eventsEnabled === false ? null : (e) => eventQueue.push(e))
    const code = String(config.partnerCode || '').trim().toLowerCase()
    const reporter = new FailureReporter(sink, code, options.client || 'rn')
    const storage = options.storage || sharedMemoryStorage
    const uid = await readReaderId(storage, reporter)
    if (defaultSink) eventQueue.setUid(uid)
    let geoState: string | null = null
    try {
      const g = typeof options.geoState === 'function' ? await options.geoState() : options.geoState
      geoState = typeof g === 'string' && g.trim() ? g : null
    } catch {
      geoState = null
    }
    const steps = new SliceSteps(storage, reporter)
    const loader = new FeedLoader({
      fetcher: options.fetcher || createFetchFetcher(),
      steps,
      reporter,
      readerId: uid,
      geoState,
      rng: options.rng,
      now: options.now,
      delay: options.delay,
    })
    const result = await loader.load(config)
    if (!result.ok) return result
    const session = new FeedSession({ load: result.load, config, steps, reporter, sink, uid, now: options.now })
    return { ok: true, listings: result.load.listings, session, uid }
  } catch (error) {
    return { ok: false, error: error instanceof Error ? error.message : 'feed load failed' }
  }
}
