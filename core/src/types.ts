// Core types shared across all SDK platforms

export interface SellwildPhoto {
  url: string
  thumbUrl: string
  background?: string
}

export interface SellwildUser {
  id: string
  firstName: string
  lastName: string
  username: string
  membershipType: string
  trustLevel: string
  has_photo: string
  photos: SellwildPhoto[]
  isPhoneVerified: boolean
}

export interface SellwildListing {
  id: string
  status: string
  title: string
  text: string
  url: string
  categoryId: string
  categoryGroupId: string
  currency: string
  price: string
  strikePrice: string
  has_photo: boolean
  photo_count: number
  photos: SellwildPhoto[]
  createdDate: string
  videoUrl: string
  shippable: string
  listingType: string
  dataSourceId: string
  user: SellwildUser
  distance?: number
  /** The car dealer feed's own link (data source 31): opened when the listing has no `url`. */
  remote_url?: string
  /** A local car's place, shown on the price line of its card. */
  locationText?: string
}

export interface SellwildListingsResponse {
  listings: SellwildListing[]
  config: Record<string, unknown>
  widgetCacheVersionId?: string
}

// Ad network configuration
export interface AdNetworkConfig {
  disabled?: boolean
}

export interface IxConfig extends AdNetworkConfig {
  siteIdM: string
  siteIdMB: string
  siteIdD: string
  siteIdDB: string
  siteIdD160x600: string
  siteIdD300x600: string
}

export interface OpenxConfig extends AdNetworkConfig {
  delDomain: string
  unitM: string
  unitMB: string
  unitD: string
  unitDB: string
  unitD160x600: string
  unitD300x600: string
}

export interface PubmaticConfig extends AdNetworkConfig {
  pubIdM: string
  pubIdD: string
  adSlotM: string
  adSlotMB: string
  adSlotD: string
  adSlotD300x250: string
  adSlotD728x90: string
  adSlotD160x600: string
  adSlotD300x600: string
}

export interface AppnexusConfig extends AdNetworkConfig {
  placementIdM: number
  placementIdD: number
  placementIdM300x250: number
  placementIdM320x50: number
  placementIdD300x250: number
  placementIdD728x90: number
  placementIdD160x600: number
  placementIdD300x600: number
}

export interface RubiconConfig extends AdNetworkConfig {
  accountId: number
  siteIdM: number
  zoneIdM: number
  siteIdD: number
  zoneIdD: number
}

export interface WaterfallPartnerConfig extends AdNetworkConfig {
  floorM: number
  floorD: number
  placementM300x250: string
  placementM320x50: string
  placementD300x250: string
  placementD728x90: string
  placementD160x600: string
  placementD300x600: string
  probabilityM: number
  probabilityD: number
  frequencyMax: number
  frequencyDuration: number
  geo: string
}

export interface ApStagConfig {
  pubId: string
  floorM: number
  floorD: number
}

export interface GeoBlock {
  continents: string
  countries: string
  states: string
  cities: string
}

// Main SDK configuration (mobile-adapted from ICustomizations)
export interface SellwildConfig {
  // Identity
  partnerCode: string
  slug: string
  name: string

  // API
  /**
   * URL of the listings API. When unset, the SDK falls back to the general
   * listings cache (`DEFAULT_LISTINGS_URL`, `https://cache.sellwild.com/listings-img-data-sm`).
   * Optional in 1.2.0+ — typically populated from remote config.
   */
  listingsUrl?: string

  // Display
  title?: string
  linkText?: string
  buyNowText?: string
  titleColor: string
  titleSize: number
  linkColor: string
  linkSize: number
  fontSize: number
  fontFamily: string
  fontColor: string
  fontUrl: string
  priceColor: string
  priceFontColor: string
  marginBottom: number
  cardWidth: string
  cardHeight: string
  overlayTitle: boolean
  colors: string[]
  css?: string
  watermark: boolean
  watermarkTitle: string

  // Layout
  defaultWidth: number
  breakpoints: { col2: number; col3: number; col4: number; col5: number; col6: number }

  // Ads - display
  bannerZid: number | string
  bottomBannerZid: number | string
  mobileBannerZid: number | string
  mobileZids: (number | string)[]
  displayZids: (number | string)[]
  skyscraperZid: number | string
  hideBannerTop: boolean
  hideBannerBottom: boolean
  gamTag: string
  gamTagDesc: string
  gptProxyUrl: string
  disableGpt: boolean
  adUnits: string
  safeFrame: boolean
  adDisableDisplay: boolean

  /**
   * Global ad-stack override (CDN `AD_STACK`). When set, forces EVERY placement
   * to this stack regardless of per-zone settings — an operational kill-switch.
   * When unset, per-zone (`adStackByZone`) applies, falling back to `prebidOnly`.
   */
  adStack?: AdStack
  /**
   * Per-placement ad-stack settings (CDN `AD_STACK_BY_ZONE`), keyed by zone id.
   * Applies only when the global `adStack` is unset. e.g. `{ "43": "prebidOnly" }`.
   */
  adStackByZone?: Record<string, AdStack>

  // Ads - refresh
  adRefreshMax: number
  adRefreshMaxMobile: number
  adRefreshInterval: number
  maxFailedAuctions: number
  prebidDefer: number
  prebidSrc: string
  floorMultiplier: number

  // Ads - geo
  adGeoBlock?: GeoBlock
  adGeoBlockRefresh?: GeoBlock

  // Ads - compliance
  gppEnabled: boolean
  tcfVersion: number
  gdprApplies?: boolean
  tcString?: string
  consentManagement: string
  schainSid: string
  s2sConfig: string
  iabCats: string[]

  // Ad network bidders
  /** @deprecated 1.2.1 — populate via remote config; access raw values through `config.remote['IX']`. Kept for back-compat; will be removed in 2.0. */
  ix?: IxConfig
  /** @deprecated 1.2.1 — see `config.remote['OPENX']`. Will be removed in 2.0. */
  openx?: OpenxConfig
  /** @deprecated 1.2.1 — see `config.remote['PUBMATIC']`. Will be removed in 2.0. */
  pubmatic?: PubmaticConfig
  /** @deprecated 1.2.1 — see `config.remote['APPNEXUS']`. Will be removed in 2.0. */
  appnexus?: AppnexusConfig
  /** @deprecated 1.2.1 — see `config.remote['RUBICON']`. Will be removed in 2.0. */
  rubicon?: RubiconConfig
  /** @deprecated 1.2.1 — see `config.remote['APSTAG']`. Will be removed in 2.0. */
  apstag?: ApStagConfig

  // Waterfall partners
  /** @deprecated 1.2.1 — see `config.remote['PUB_VENTURES']`. Will be removed in 2.0. */
  pubVentures?: WaterfallPartnerConfig
  /** @deprecated 1.2.1 — see `config.remote['SAAMBAA']`. Will be removed in 2.0. */
  saambaa?: WaterfallPartnerConfig & { placementD970x250: string; hardcap: number; exclusive: boolean }
  /** @deprecated 1.2.1 — see `config.remote['OPSCO']`. Will be removed in 2.0. */
  opsco?: WaterfallPartnerConfig
  /** @deprecated 1.2.1 — see `config.remote['BIDSTREAM']`. Will be removed in 2.0. */
  bidstream?: WaterfallPartnerConfig

  /**
   * Raw remote-config payload as fetched from the CDN.
   * Populated by `configure(partnerCode, slug)` with the entire JSON document.
   *
   * Every entry is kept verbatim (CONSTANT_CASE keys), so CMS-defined
   * settings with no typed field (new bidders, feature flags) stay readable
   * — and flow through to the native bridges — without an SDK release.
   *
   * Static callers using `buildConfig({...})` may set this manually.
   */
  remote?: Record<string, unknown>

  // Third-party integrations
  boltive: boolean
  boltiveClientId: string
  lotame: boolean
  audigent: boolean
  identityHub: boolean
  growthcode: string
  bhTag: string

  // Prebid Server the native Prebid Mobile auction targets (account ID, endpoint,
  // bidders, timeout). Leave undefined to use the SDK's default Sellwild Prebid
  // Server settings.
  prebidServer?: PrebidServerConfig

  // GrowthCode Signal Resolve (native mobile identity) — local overrides for the
  // GrowthCode sync. Each field, when set, wins over the corresponding remote
  // `GROWTHCODE_*` key; otherwise the remote value (or a default) applies.
  // Distinct from the legacy web `growthcode` string above (the partner.js tag).
  growthCode?: GrowthCodeConfig

  // Localized (geo-based) secondary listings — local override for the remote
  // `LOCALIZED_LISTINGS` integration object. Each set field wins over remote.
  localizedListings?: LocalizedListingsConfig

  // Mobile app identity — populates the OpenRTB `app` object on native Prebid auctions.
  // Without these, bids go out as web (site) traffic instead of in-app traffic, which
  // suppresses fill from DSPs that buy app inventory differently and breaks app-ads.txt enforcement.
  appBundleId?: string    // iOS bundle ID or Android package name (e.g., "com.mycompany.myapp")
  appStoreUrl?: string    // App Store or Google Play URL for the host app

  // OpenRTB app.publisher.id — must equal the sellers.json seller id (== schain
  // sid) for supply-chain coherence. Sourced from the CDN top-level PUBLISHER_ID
  // (fallback SELLER_ID). Native platforms inject it into the oRTB auction; kept
  // here for typed parity with the native mappers.
  appPublisherId?: string

  // Geo — partner-supplied location. On native (iOS/Android) it is emitted as
  // OpenRTB device.geo and seeds SellwildGeoStore; `state` is intended to key
  // per-state listing caches. Bridged to native via the config prop.
  geo?: SellwildGeo

  // Mobile ad controls — toggled remotely via CMS app config
  enableInterstitial?: boolean       // Allow interstitial ads
  enableFullscreenVideo?: boolean    // Allow fullscreen video takeovers
  interstitialsPerSession?: number   // Max interstitials per user session (default: 1)
  videoTakeoversPerSession?: number  // Max fullscreen video takeovers per session (default: 0)

  // Analytics event kill switch (CMS EVENTS_ENABLED). Defaults ON so analytics
  // are never silently dropped; set false in remote config to stop all SDK
  // event POSTs to events.sellwild.com without an app release.
  eventsEnabled: boolean

  // clientFailure kill switch (CMS FAILURES_ENABLED) and session sample rate
  // (CMS FAILURES_SAMPLE_RATE, 0..1). Unset is on and 1. A local override wins.
  // See contracts/FAILURES.md section 10.
  failuresEnabled?: boolean
  failuresSampleRate?: number

  // Debug
  debug: boolean
  // Server-side auction debug — adds ext.prebid.debug=1 + returnallbidstatus to
  // the Prebid Server auction so the response carries the full debug block
  // (per-bidder status, resolvedrequest, cache calls). Heavier responses; leave
  // off in production. Independent of `debug` (SDK log verbosity).
  pbsDebug?: boolean
  membershipType: string
  minBidCacheTTL: number
  eventHistoryTTL: number
}

/**
 * Partner-supplied geo, emitted as OpenRTB device.geo on native Prebid
 * auctions. All fields optional. On native it also seeds SellwildGeoStore for
 * non-ad consumers. `state` maps to OpenRTB `region`.
 */
export interface SellwildGeo {
  country?: string  // ISO-3166-1 alpha-3, e.g. "USA"
  state?: string    // -> ortb device.geo.region; also keys per-state caches
  city?: string
  zip?: string
  metro?: string    // DMA
  lat?: number
  lon?: number
  type?: number     // ortb geo.type: 1 = GPS, 2 = IP, 3 = user
}

/** One id value within a `SellwildEid` source (OpenRTB user.ext.eids[].uids[]). */
export interface SellwildEidUid {
  id: string
  atype: number                    // 1 = cookie/web, 2 = in-app device id, 3 = person-based
  ext?: Record<string, unknown>    // provider-specific, e.g. { rtiPartner: "TDID" }
}

/**
 * One identity source for OpenRTB `user.ext.eids` (e.g. uidapi.com, id5-sync.com,
 * liveramp.com). Supplied at runtime via `setExternalUserIds`.
 */
export interface SellwildEid {
  source: string
  uids: SellwildEidUid[]
}

/**
 * Local, code-supplied GrowthCode Signal Resolve settings. Each field, when
 * set, takes precedence over the corresponding remote `GROWTHCODE_*` key
 * (same local→remote→default precedence as S2S config). The GrowthCode sync
 * itself runs on native (iOS/Android); a future web build shares `growthcode.ts`.
 */
export interface GrowthCodeConfig {
  /** Master on/off. When set, wins over remote `GROWTHCODE_ENABLED`. */
  enabled?: boolean
  /** GrowthCode PartnerID — the `pid` query param. Required for the sync to run. */
  partnerId?: string
  /** Sync endpoint. Defaults to the GrowthCode hosted endpoint. */
  endpoint?: string
  /** Publisher domain sent as `u`/`h` (a native app has no page URL). */
  syncUrl?: string
  /** Send the device advertising id (IDFA/GAID) when available. Default true.
   *  When false, the SDK skips the call entirely for devices with no usable id. */
  sendMaid?: boolean
  /** Minimum hours between syncs. Default 48. */
  ttlHours?: number
}

/**
 * Localized (geo-based) secondary-listings integration. When enabled, the SDK
 * loads a SECOND listings cache keyed by the user's state and disperses those
 * listings into the primary feed at `frequency` (every Nth slot). Designed to
 * generalize beyond geo later (more template tokens / factors). First use case:
 * a sports shop feed. Local config wins over the remote `LOCALIZED_LISTINGS` object.
 */
export interface LocalizedListingsConfig {
  /** Master on/off. Absent-but-present-object counts as on; `false` disables. */
  enabled?: boolean
  /** Optional label for the source, e.g. "exampleshop". */
  source?: string
  /** Cache base URL, e.g. "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/". */
  baseUrl?: string
  /** Filename template with a `{state}` token, e.g. "sports-img-data-sm-webp-{state}.json". */
  urlTemplate?: string
  /** Dispersion percent: 25 → every 4th feed slot is a localized listing. */
  frequency?: number
  /** Force a state (2-letter), overriding geo resolution — e.g. a known-Alabama site. */
  forceState?: string
  /**
   * Numbered files per state (`{state}-1` .. `{state}-N`) the reader rotates
   * through hourly; unset or 1 reads the un-numbered file, more than 10000 is
   * 10000. Read by loadSellwildFeed and useSellwildListings only: the native
   * SellwildFeed takes it from the remote `LOCALIZED_LISTINGS`, not from here.
   */
  slices?: number
}

export type PartialSellwildConfig = Partial<SellwildConfig> & {
  partnerCode: string
}

// ─── Prebid Server (S2S) configuration ───────────────────────────────────────
//
// The mobile SDKs run a native Prebid Mobile auction against Prebid Server;
// Prebid Server fans out to all configured bidders server-to-server and GAM
// renders the winner. Set `prebidServer` on SellwildConfig to point the
// auction at a specific Prebid Server account/endpoint; leave it undefined to
// use the Sellwild-hosted default.

export interface PrebidServerConfig {
  /** Your Prebid Server account ID */
  accountId: string
  /**
   * Full URL to your Prebid Server auction endpoint.
   * e.g. 'https://prebid-server.example.com/openrtb2/auction'
   */
  endpoint: string
  /**
   * Bidder codes to route through Prebid Server.
   * Must match the s2s adapter names in your Prebid Server config.
   * e.g. ['bidder1', 'bidder2']
   */
  bidders: string[]
  /** S2S auction timeout in ms. Default: 1500 */
  timeout?: number
  /**
   * Prebid Server /cookie_sync endpoint (optional).
   * If omitted, derived from `endpoint` by replacing the path.
   */
  syncEndpoint?: string
}

// SDK event types
export interface SdkEvent {
  event: string
  action?: string
  label?: string
  amount?: number
  attributes?: Record<string, string | number | boolean>
}

/**
 * Which ad SDK stack a placement runs. Toggled remotely so revenue/measurement
 * can segment GAM (Google Ad Manager / Google Ads) and Prebid independently
 * without an SDK release.
 *
 *  - `both`       — Prebid auction fetches demand, then GAM renders (the
 *                   winning Prebid creative or GAM's own line items serve).
 *  - `gamOnly`    — plain GAM request, no Prebid auction.
 *  - `prebidOnly` — Prebid's own rendering path; NO GAM ad request is made, so
 *                   no GAM request/serving fees are incurred. The default
 *                   when no stack is configured or the config is unavailable.
 */
export type AdStack = 'both' | 'gamOnly' | 'prebidOnly'

// Ad placement size
export type AdSize = '300x250' | '320x50' | '728x90' | '160x600' | '300x600' | '1x1'

export type AdPlacementType = 'banner_top' | 'banner_bottom' | 'inline' | 'interstitial'

export interface AdPlacement {
  type: AdPlacementType
  size: AdSize
  zoneId?: number | string
  gamTag?: string
}
