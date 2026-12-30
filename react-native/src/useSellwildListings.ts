import { useState, useEffect, useCallback, useMemo, useRef } from 'react'
import { AppState } from 'react-native'
import type {
  SellwildConfig,
  SellwildListing,
  FeedSession,
  FeedCardLook,
  SellwildFeedOptions,
} from '@sellwild/sdk-core'
import { FeedSurface, eventQueue, feedRemoteKey, listingIdOf, loadSellwildFeed } from '@sellwild/sdk-core'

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

/**
 * A card on screen, as last reported. `carried`: from before the last load
 * ended, and not confirmed since. The host may have hidden its list for the
 * load, and a FlatList that unmounts says nothing.
 */
interface VisibleCard { card: SellwildListing | string, fraction: number, carried: boolean }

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
   * one second counts as viewable once per load. Report 0 when it leaves the
   * screen, also when your app hides the whole list.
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
  // The cards on screen by listing id. A list reports only changes, so these
  // are reported again when the app comes back and when a load replaces another.
  const visibleRef = useRef(new Map<string, VisibleCard>())
  const inBackgroundRef = useRef(AppState.currentState === 'background')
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
    // Ticks this load's session: the timer stops before the session is
    // dropped or replaced.
    timerRef.current = setInterval(() => {
      s.tick()
      if (!s.viewability.pending()) stopTicking()
    }, TICK_MS)
  }, [stopTicking])

  const reportCard = useCallback((s: FeedSession, card: SellwildListing | string, fraction: number) => {
    const id = typeof card === 'string' ? card : listingIdOf(card)
    if (id !== null) {
      if (fraction > 0) visibleRef.current.set(id, { card, fraction, carried: false })
      else visibleRef.current.delete(id)
    }
    s.reportVisibility(card, fraction)
  }, [])

  const reportVisibleAgain = useCallback((s: FeedSession) => {
    visibleRef.current.forEach(({ card, fraction }) => s.reportVisibility(card, fraction))
    keepTicking()
  }, [keepTicking])

  // A load succeeded: the last one sends its feedView and the new session
  // takes over, with the cards of its own that are already on screen.
  const showSession = useCallback((s: FeedSession) => {
    stopTicking()
    sessionRef.current?.finish()
    sessionRef.current = s
    const ids = new Set(s.load.listings.map(listingIdOf))
    // By id, so the new session counts its own listing, not the old load's copy.
    visibleRef.current.forEach((seen, id) => {
      if (ids.has(id)) seen.card = id
      else visibleRef.current.delete(id)
    })
    if (inBackgroundRef.current) {
      s.viewability.setForeground(false)
      eventQueue.flush()
    } else {
      reportVisibleAgain(s)
    }
  }, [stopTicking, reportVisibleAgain])

  // By content: a new object with the same settings loads nothing.
  const remoteKey = useMemo(() => feedRemoteKey(sdkConfig.remote), [sdkConfig.remote])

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
        visibleRef.current.forEach((seen) => { seen.carried = true })
        if (!result.ok) {
          setError(new Error(result.error))
          return
        }
        showSession(result.session)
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

    // The last load's cards stay on screen until a new load succeeds, so its
    // session stays too.
    return () => {
      cancelled = true
    }
  }, [sdkConfig.listingsUrl, sdkConfig.partnerCode, remoteKey, refreshKey, showSession, surface])

  // The feed leaves the screen: its feedView, and any click still waiting, go now.
  useEffect(() => () => {
    stopTicking()
    sessionRef.current?.finish()
    sessionRef.current = null
    eventQueue.flush()
  }, [stopTicking])

  // The app going to the background stops every viewable timer and sends the
  // load's feedView at once, with any click still waiting: a tap usually opens
  // the browser, and the reader may not come back.
  useEffect(() => {
    const sub = AppState.addEventListener('change', (state) => {
      const s = sessionRef.current
      if (state === 'active') {
        inBackgroundRef.current = false
        if (!s) return
        s.setForeground(true)
        reportVisibleAgain(s)
      } else if (state === 'background') {
        inBackgroundRef.current = true
        stopTicking()
        s?.setForeground(false)
        eventQueue.flush()
      }
    })
    return () => sub.remove()
  }, [stopTicking, reportVisibleAgain])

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
    reportCard(s, listing, visibleFraction)
    keepTicking()
  }, [keepTicking, reportCard])

  const onViewableItemsChanged = useCallback((info: { viewableItems: ViewToken[], changed: ViewToken[] }) => {
    const s = sessionRef.current
    if (!s) return
    const changed = info.changed || []
    const shown = new Set([...info.viewableItems, ...changed].filter((t) => t.isViewable).map((t) => listingIdOf(t.item)))
    for (const { item, isViewable } of changed) {
      const id = listingIdOf(item)
      // With numColumns a whole row changes: a card that moved to another row
      // is in `changed` twice, and the row it left comes last.
      if (id !== null && (isViewable || !shown.has(id))) reportCard(s, item as SellwildListing, isViewable ? 1 : 0)
    }
    // A list mounted again after a load never says the old one's cards left.
    visibleRef.current.forEach((seen, id) => {
      if (shown.has(id)) seen.carried = false
      else if (seen.carried) reportCard(s, id, 0)
    })
    keepTicking()
  }, [keepTicking, reportCard])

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
