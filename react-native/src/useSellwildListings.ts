import { useState, useEffect, useCallback, useRef } from 'react'
import { AppState } from 'react-native'
import type {
  SellwildConfig,
  SellwildListing,
  FeedSession,
  FeedCardLook,
  SellwildFeedOptions,
} from '@sellwild/sdk-core'
import { FeedSurface, loadSellwildFeed } from '@sellwild/sdk-core'

export interface UseSellwildListingsOptions {
  /**
   * Where the reader id (`_sw_uid`) and slice steps are kept, so a reader
   * keeps one id and walks through the slices across app launches. Pass
   * AsyncStorage (or anything with getItem / setItem). Default: memory, for
   * this run only.
   */
  storage?: SellwildFeedOptions['storage']
  /** The reader's state (two letters) when the app knows it. Default: `config.geo.state`, else the feed's CloudFront region. */
  geoState?: SellwildFeedOptions['geoState']
  /** Advanced: the GET the feed uses, or where its events go. */
  fetcher?: SellwildFeedOptions['fetcher']
  sink?: SellwildFeedOptions['sink']
}

/** A FlatList viewable item, as much of it as the hook reads. */
interface ViewToken { item: unknown, isViewable: boolean }

export interface UseSellwildListingsResult {
  listings: SellwildListing[]
  /** The feed file's own config (layout, rv). */
  config: Record<string, unknown>
  loading: boolean
  error: Error | null
  refresh: () => void
  /**
   * Call on every listing tap. Sends the click event (`click`, or the remote
   * config's `linkRules.dealer.clickEvent` for a dealer listing) and returns
   * the URL to open, the same link the web widget opens. Dealer and shop links
   * follow the remote config's `linkRules`; with none they open as given.
   */
  onListingTap: (listing: SellwildListing) => string
  /** The URL a tap on `listing` opens, without counting a click. */
  urlFor: (listing: SellwildListing) => string
  /**
   * Report how much of a card is on screen (0..1). A card at 50% or more for
   * one second counts as viewable once per load.
   */
  reportVisibility: (listing: SellwildListing | string, visibleFraction: number) => void
  /** For FlatList: pass with `viewabilityConfig`; both are stable across renders. */
  onViewableItemsChanged: (info: { viewableItems: ViewToken[], changed: ViewToken[] }) => void
  viewabilityConfig: { itemVisiblePercentThreshold: number }
  /** How a card draws `listing`: a local car shows its place on the price line. */
  cardLook: (listing: SellwildListing) => FeedCardLook
  /** The reader id the feed used, once loaded. */
  uid: string | null
  /** The loaded feed's session (advanced). */
  session: FeedSession | null
}

const TICK_MS = 250
const NO_LOOK: FeedCardLook = { carLook: false, place: null }
const VIEWABILITY_CONFIG = { itemVisiblePercentThreshold: 50 }

function productUrl (listing: SellwildListing): string {
  return `https://sellwild.com/product/${listing.id}`
}

/**
 * The listings feed for an app that draws its own list: the same listings,
 * links and events as the web widget (slices, sports and local cars when
 * remote config turns them on). Report taps with `onListingTap` and what is
 * on screen with `reportVisibility` (or FlatList's `onViewableItemsChanged`).
 */
export function useSellwildListings (sdkConfig: SellwildConfig, options: UseSellwildListingsOptions = {}): UseSellwildListingsResult {
  const [listings, setListings] = useState<SellwildListing[]>([])
  const [config, setConfig] = useState<Record<string, unknown>>({})
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<Error | null>(null)
  const [uid, setUid] = useState<string | null>(null)
  const [session, setSession] = useState<FeedSession | null>(null)
  const [refreshKey, setRefreshKey] = useState(0)

  // One per mounted hook: a refresh or a new listings URL sends no second `view`.
  const [surface] = useState(() => new FeedSurface())
  const sessionRef = useRef<FeedSession | null>(null)
  const timerRef = useRef<ReturnType<typeof setInterval> | null>(null)
  const configRef = useRef(sdkConfig)
  configRef.current = sdkConfig
  const optionsRef = useRef(options)
  optionsRef.current = options

  const refresh = useCallback(() => setRefreshKey((k) => k + 1), [])

  const stopTicking = useCallback(() => {
    if (timerRef.current !== null) {
      clearInterval(timerRef.current)
      timerRef.current = null
    }
  }, [])

  // A card waiting out its second turns viewable even if no new report comes.
  const keepTicking = useCallback(() => {
    const s = sessionRef.current
    if (!s || !s.viewability.pending()) {
      stopTicking()
      return
    }
    if (timerRef.current !== null) return
    // Ticks this load's session: the effect's cleanup stops the timer before
    // it drops or replaces the session.
    timerRef.current = setInterval(() => {
      s.tick()
      if (!s.viewability.pending()) stopTicking()
    }, TICK_MS)
  }, [stopTicking])

  useEffect(() => {
    let cancelled = false
    setLoading(true)
    setError(null)
    const { storage, geoState, fetcher, sink } = optionsRef.current

    void loadSellwildFeed(configRef.current, { storage, geoState, fetcher, sink, surface })
      .then((result) => {
        if (cancelled) {
          if (result.ok) result.session.finish()
          return
        }
        if (!result.ok) {
          setError(new Error(result.error))
          return
        }
        sessionRef.current = result.session
        setSession(result.session)
        setUid(result.uid)
        setListings(result.listings)
        setConfig(result.session.load.config)
      })
      // eslint-disable-next-line sellwild/catch-reports-failure -- FAILURES.md 9.2: log once; core's loadSellwildFeed already logged it
      .catch((err: unknown) => {
        // Not logged here: loadSellwildFeed never rejects, and core logs the
        // feed's failures (listings.fetch.*, feed.*, localized.*, storage.*)
        // once, at the lowest layer (contracts/FAILURES.md 9). This only
        // hands an error to the host.
        if (!cancelled) setError(err instanceof Error ? err : new Error(String(err)))
      })
      .then(() => {
        if (!cancelled) setLoading(false)
      })

    return () => {
      cancelled = true
      stopTicking()
      // The feed leaves the screen (or reloads): this load's feedView goes now.
      sessionRef.current?.finish()
      sessionRef.current = null
    }
  }, [sdkConfig.listingsUrl, sdkConfig.partnerCode, refreshKey, stopTicking, surface])

  // The app going to the background stops every viewable timer and sends the load's feedView.
  useEffect(() => {
    const sub = AppState.addEventListener('change', (state) => {
      const s = sessionRef.current
      if (!s) return
      if (state === 'active') {
        s.setForeground(true)
      } else if (state === 'background') {
        stopTicking()
        s.setForeground(false)
      }
    })
    return () => sub.remove()
  }, [stopTicking])

  const onListingTap = useCallback((listing: SellwildListing): string => {
    const s = sessionRef.current
    return s ? s.tap(listing) : productUrl(listing)
  }, [])

  const urlFor = useCallback((listing: SellwildListing): string => {
    const s = sessionRef.current
    return s ? s.urlFor(listing) : productUrl(listing)
  }, [])

  const reportVisibility = useCallback((listing: SellwildListing | string, visibleFraction: number) => {
    const s = sessionRef.current
    if (!s) return
    s.reportVisibility(listing, visibleFraction)
    keepTicking()
  }, [keepTicking])

  const onViewableItemsChanged = useCallback((info: { viewableItems: ViewToken[], changed: ViewToken[] }) => {
    const s = sessionRef.current
    if (!s) return
    for (const token of info.changed || []) {
      const item = token.item as SellwildListing | undefined
      if (item && typeof item === 'object' && item.id != null) s.reportVisibility(item, token.isViewable ? 1 : 0)
    }
    keepTicking()
  }, [keepTicking])

  const cardLook = useCallback((listing: SellwildListing): FeedCardLook => {
    const s = sessionRef.current
    return s ? s.look(listing) : NO_LOOK
  }, [])

  return {
    listings,
    config,
    loading,
    error,
    refresh,
    onListingTap,
    urlFor,
    reportVisibility,
    onViewableItemsChanged,
    viewabilityConfig: VIEWABILITY_CONFIG,
    cardLook,
    uid,
    session,
  }
}
