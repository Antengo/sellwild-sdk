import { SellwildConfig, AdStack } from './types'
import { WIDGET_BASE_URL, SDK_VERSION } from './config'

/**
 * Remote config — fetches app config JSON from the CDN.
 *
 * The sellwild-widget CMS publishes configs as JSON at:
 *   https://widget.sellwild.com/app/{slug}.json
 *
 * The JSON uses CONSTANT_CASE keys (IX, AD_REFRESH_MAX, HIDE_BANNER_TOP, etc.)
 * which we map to the camelCase SellwildConfig fields the SDK expects.
 */

// ── Key mapping ─────────────────────────────────────────────────────────────

/** Maps CONSTANT_CASE CDN keys → camelCase SellwildConfig keys */
const KEY_MAP: Record<string, keyof SellwildConfig> = {
  CODE: 'partnerCode',
  NAME: 'name',
  SLUG: 'slug',
  LISTINGS: 'listingsUrl',

  // Display
  TITLE: 'title',
  LINK_TEXT: 'linkText',
  BUY_NOW_TEXT: 'buyNowText',
  TITLE_COLOR: 'titleColor',
  LINK_COLOR: 'linkColor',
  FONT_FAMILY: 'fontFamily',
  FONT_URL: 'fontUrl',
  FONT_COLOR: 'fontColor',
  PRICE_COLOR: 'priceColor',
  PRICE_FONT_COLOR: 'priceFontColor',
  MARGIN_BOTTOM: 'marginBottom',
  CARD_WIDTH: 'cardWidth',
  OVERLAY_TITLE: 'overlayTitle',
  COLORS: 'colors',
  CSS: 'css',
  WATERMARK: 'watermark',
  WATERMARK_TITLE: 'watermarkTitle',

  // Ad zones
  BANNER_ZID: 'bannerZid',
  BOTTOM_BANNER_ZID: 'bottomBannerZid',
  MOBILE_BANNER_ZID: 'mobileBannerZid',
  MOBILE_ZID: 'mobileZids',
  DISPLAY_ZID: 'displayZids',
  HIDE_BANNER_TOP: 'hideBannerTop',
  HIDE_BANNER_BOTTOM: 'hideBannerBottom',
  GAM: 'gamTag',
  DISABLE_GPT: 'disableGpt',
  AD_UNITS: 'adUnits',
  SAFE_FRAME: 'safeFrame',
  AD_DISABLE_DISPLAY: 'adDisableDisplay',

  // Ad-stack segmentation (GAM vs Prebid)
  AD_STACK: 'adStack',
  AD_STACK_BY_ZONE: 'adStackByZone',

  // Ad refresh
  AD_REFRESH_MAX: 'adRefreshMax',
  AD_REFRESH_MAX_MOBILE: 'adRefreshMaxMobile',
  AD_REFRESH_INTERVAL: 'adRefreshInterval',
  MAX_FAILED_AUCTIONS: 'maxFailedAuctions',
  PREBID_DEFER: 'prebidDefer',
  PREBID_SRC: 'prebidSrc',

  // Geo
  AD_GEO_BLOCK: 'adGeoBlock',
  AD_GEO_BLOCK_REFRESH: 'adGeoBlockRefresh',

  // Compliance
  GPP_ENABLED: 'gppEnabled',
  TCF_VERSION: 'tcfVersion',
  CONSENT_MANAGEMENT: 'consentManagement',
  SCHAIN_SID: 'schainSid',
  S2S_CONFIG: 's2sConfig',
  IAB_CATS: 'iabCats',

  // OpenRTB app.publisher.id (== sellers.json seller id / schain sid). Ships as
  // a top-level CDN key; native resolvers read it directly for oRTB injection.
  // Mapped here for typed parity with the native mappers.
  PUBLISHER_ID: 'appPublisherId',

  // Ad network objects — mapped as-is (lowercase key)
  IX: 'ix',
  OPENX: 'openx',
  PUBMATIC: 'pubmatic',
  APPNEXUS: 'appnexus',
  RUBICON: 'rubicon',
  APSTAG: 'apstag',

  // Waterfall partners
  PUB_VENTURES: 'pubVentures',
  SAAMBAA: 'saambaa',
  OPSCO: 'opsco',
  BIDSTREAM: 'bidstream',

  // Third-party
  BOLTIVE: 'boltive',
  BOLTIVE_CLIENT_ID: 'boltiveClientId',
  LOTAME: 'lotame',
  AUDIGENT: 'audigent',
  IDENTITY_HUB: 'identityHub',
  GROWTHCODE: 'growthcode',
  BH_TAG: 'bhTag',

  // Mobile app identity
  APP_BUNDLE_ID: 'appBundleId',
  APP_STORE_URL: 'appStoreUrl',

  // Mobile ad controls
  ENABLE_INTERSTITIAL: 'enableInterstitial',
  ENABLE_FULLSCREEN_VIDEO: 'enableFullscreenVideo',
  INTERSTITIALS_PER_SESSION: 'interstitialsPerSession',
  VIDEO_TAKEOVERS_PER_SESSION: 'videoTakeoversPerSession',

  // Analytics kill switch
  EVENTS_ENABLED: 'eventsEnabled',
}

// ── Transform ───��───────────────────────────────────────────────────────────

/**
 * Maps a CDN JSON object (CONSTANT_CASE keys) to a partial SellwildConfig (camelCase).
 *
 * Behavior:
 *  - Known CONSTANT_CASE keys are mapped to their typed camelCase counterparts.
 *  - The raw payload is stashed on `remote` so unknown / forward-compatible
 *    keys (e.g. new bidders the CMS adds after the SDK ships) stay readable
 *    without an SDK release.
 */
export function mapRemoteConfig(raw: Record<string, unknown>): Partial<SellwildConfig> {
  const mapped: Record<string, unknown> = { remote: raw }

  for (const [cdnKey, value] of Object.entries(raw)) {
    const configKey = KEY_MAP[cdnKey]
    if (configKey !== undefined && value !== undefined && value !== null && value !== '') {
      mapped[configKey] = coerceConfigValue(configKey, value)
    }
  }

  return mapped as Partial<SellwildConfig>
}

/**
 * Coerce CDN values into the shape SellwildConfig expects.
 *
 * The CMS sometimes ships scalar values where the SDK type is an array (e.g.
 * `IAB_CATS: "IAB15"` instead of `["IAB15"]`). Normalize at the boundary so
 * downstream code can rely on the typed contract.
 */
function coerceConfigValue(configKey: string, value: unknown): unknown {
  if (configKey === 'eventsEnabled') {
    // Kill switch: enabled unless the CMS ships an explicitly falsy value.
    // The CMS may store booleans as real JSON booleans OR strings, so coerce
    // both. Anything else (unexpected shape) leaves events ON.
    if (typeof value === 'boolean') return value
    if (typeof value === 'number') return value !== 0
    if (typeof value === 'string') {
      return !['false', '0', 'no', 'off'].includes(value.trim().toLowerCase())
    }
    return true
  }
  if (configKey === 'iabCats') {
    if (Array.isArray(value)) return value
    if (typeof value === 'string') {
      return value.split(',').map((s) => s.trim()).filter(Boolean)
    }
    return []
  }
  if (configKey === 'adStack') {
    return parseAdStack(value)
  }
  if (configKey === 'adStackByZone') {
    if (value && typeof value === 'object' && !Array.isArray(value)) {
      const out: Record<string, AdStack> = {}
      for (const [zone, mode] of Object.entries(value as Record<string, unknown>)) {
        const parsed = parseAdStack(mode)
        if (parsed) out[String(zone)] = parsed
      }
      return out
    }
    return undefined
  }
  return value
}

/**
 * Normalize a CDN ad-stack string into the typed {@link AdStack} union.
 * Tolerant of casing and common aliases. Returns `undefined` for unknown
 * values so callers can fall back to their default.
 */
export function parseAdStack(value: unknown): AdStack | undefined {
  if (typeof value !== 'string') return undefined
  switch (value.trim().toLowerCase().replace(/[\s_-]/g, '')) {
    case 'both':
    case 'all':
    case 'default':
      return 'both'
    case 'gam':
    case 'gamonly':
    case 'google':
    case 'gads':
    case 'googleads':
      return 'gamOnly'
    case 'prebid':
    case 'prebidonly':
    case 'prebidsdk':
      return 'prebidOnly'
    default:
      return undefined
  }
}

/**
 * Resolve the effective ad stack for a placement.
 *
 * Precedence (matches all native platforms):
 *   1. Global `adStack` (CDN `AD_STACK`) — hard-wins for every placement.
 *   2. Per-zone `adStackByZone[zoneId]` (CDN `AD_STACK_BY_ZONE`).
 *   3. `prebidOnly` — the fallback when the stack is unknown (config not
 *      fetched, or no stack key). It never makes a GAM request.
 */
export function resolveAdStack(
  config: Pick<SellwildConfig, 'adStack' | 'adStackByZone'>,
  zoneId?: number | string | null,
): AdStack {
  if (config.adStack) return config.adStack
  if (zoneId !== undefined && zoneId !== null) {
    const perZone = config.adStackByZone?.[String(zoneId)]
    if (perZone) return perZone
  }
  return 'prebidOnly'
}

// ── Fetch ────────────��──────────────────────────────────────────────────────

export interface RemoteConfigOptions {
  /** Override the base URL (default: https://widget.sellwild.com) */
  baseUrl?: string
  /** Abort signal */
  signal?: AbortSignal
  /** Timeout in ms (default: 5000) */
  timeout?: number
  /**
   * React Native only, default `false`. When `true` and settings are saved on
   * the device from an earlier download, return those at once and download the
   * current ones in the background, for the next call.
   */
  useCachedConfigFirst?: boolean
}

/**
 * Finds the raw config JSON some other way than `fetch`. The React Native
 * package sets one that calls the native SDK, so React Native apps follow the
 * iOS and Android rules exactly, the copy saved on the device included.
 */
export interface RemoteConfigLoader {
  /** The raw config JSON, or null when there is none. */
  load(
    partnerCode: string,
    slug: string,
    options: { timeout: number; useCachedConfigFirst: boolean },
  ): Promise<string | null>
  /** Make the next `load` download again. */
  clear(): void
}

let remoteConfigLoader: RemoteConfigLoader | null = null

/** Set by the React Native package. Pass null to go back to `fetch`. */
export function setRemoteConfigLoader(loader: RemoteConfigLoader | null): void {
  remoteConfigLoader = loader
}

/** How long a downloaded config is reused. Matches the CDN's `max-age`. */
const REUSE_MS = 300_000

/** How many 403 answers in a row mean the config was removed. */
const DENIED_ANSWERS_BEFORE_GONE = 3

interface CachedConfig {
  config: Partial<SellwildConfig>
  at: number
}

/** The last good download per URL. Older than `REUSE_MS`, it is only a fallback. */
const lastGood = new Map<string, CachedConfig>()
/** Downloads in progress, per URL and timeout. */
const running = new Map<string, Promise<Partial<SellwildConfig>>>()
/** 403 answers in a row, per URL. */
const denied = new Map<string, number>()

/**
 * Returns the app config JSON from the CDN as a partial SellwildConfig.
 *
 * URL pattern: {baseUrl}/app/{partnerCode}/{slug}.json
 *
 * Example: fetchRemoteConfig('acme', 'acme-acme')
 *   → https://widget.sellwild.com/app/acme/acme-acme.json
 *
 * The rules are the ones in the native SDKs (`SellwildConfigLoader`):
 *  1. A config downloaded in the last 5 minutes is returned from memory.
 *  2. After that the next call downloads again and waits for it.
 *  3. Calls made while a download is running share it.
 *  4. When a download fails, the last good config is used, and the next call
 *     tries again. A 404, a 410 or three 403s in a row mean the config was
 *     removed, so it is not used.
 *
 * With nothing to fall back on it returns an empty object, so the SDK uses its
 * static defaults — remote config is additive, never blocking.
 */
export async function fetchRemoteConfig(
  partnerCode: string,
  slug: string,
  options: RemoteConfigOptions = {}
): Promise<Partial<SellwildConfig>> {
  const timeout = options.timeout ?? 5000

  // The loader knows only the default CDN.
  const pending = remoteConfigLoader && !options.baseUrl
    ? loadWith(remoteConfigLoader, partnerCode, slug, timeout, options.useCachedConfigFirst ?? false)
    : download(`${options.baseUrl || WIDGET_BASE_URL}/app/${partnerCode}/${slug}.json`, timeout)
  return options.signal ? unlessAborted(pending, options.signal) : pending
}

async function loadWith(
  loader: RemoteConfigLoader,
  partnerCode: string,
  slug: string,
  timeout: number,
  useCachedConfigFirst: boolean,
): Promise<Partial<SellwildConfig>> {
  try {
    const json = await loader.load(partnerCode, slug, { timeout, useCachedConfigFirst })
    return json ? mapRemoteConfig(JSON.parse(json) as Record<string, unknown>) : {}
  } catch {
    return {}
  }
}

/** Resolves to an empty config on abort; the shared download goes on. */
function unlessAborted(
  pending: Promise<Partial<SellwildConfig>>,
  signal: AbortSignal,
): Promise<Partial<SellwildConfig>> {
  if (signal.aborted) return Promise.resolve({})
  return new Promise((resolve) => {
    const onAbort = () => resolve({})
    signal.addEventListener('abort', onAbort)
    pending.then((config) => {
      signal.removeEventListener('abort', onAbort)
      resolve(config)
    })
  })
}

function download(url: string, timeout: number): Promise<Partial<SellwildConfig>> {
  const cached = lastGood.get(url)
  const age = cached ? Date.now() - cached.at : -1
  // A negative age means the device clock was moved back.
  if (cached && age >= 0 && age < REUSE_MS) return Promise.resolve(cached.config)

  // The timeout is part of the key: a caller never waits longer than it asked
  // to because it joined a more patient download.
  const key = `${timeout} ${url}`
  const joined = running.get(key)
  if (joined) return joined

  const started: Promise<Partial<SellwildConfig>> = request(url, timeout).then((outcome) => {
    // Cleared while it ran: answer the callers, keep nothing.
    if (running.get(key) !== started) return typeof outcome === 'string' ? {} : outcome
    running.delete(key)
    if (typeof outcome !== 'string') {
      lastGood.set(url, { config: outcome, at: Date.now() })
      denied.delete(url)
      return outcome
    }
    const refusals = outcome === 'denied' ? (denied.get(url) ?? 0) + 1 : 0
    if (outcome === 'denied') denied.set(url, refusals)
    if (outcome === 'gone' || refusals >= DENIED_ANSWERS_BEFORE_GONE) {
      lastGood.delete(url)
      denied.delete(url)
    }
    return lastGood.get(url)?.config ?? {}
  })
  running.set(key, started)
  return started
}

/** One request. Never rejects. */
async function request(
  url: string,
  timeout: number,
): Promise<Partial<SellwildConfig> | 'gone' | 'denied' | 'failed'> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), timeout)
  try {
    // Version beacon: a `SellwildSDK/<version> (react-native)` User-Agent fires
    // on every config download (independent of the events kill switch) and lands
    // in CloudFront cs(User-Agent) logs for an installed-base census. RN honors
    // the custom UA; browsers ignore it (web is out of scope for app census). No
    // query params — that would fragment the CloudFront cache.
    const res = await fetch(url, {
      signal: controller.signal,
      headers: { 'User-Agent': `SellwildSDK/${SDK_VERSION} (react-native)` },
    })
    if (res.status === 404 || res.status === 410) return 'gone'
    if (res.status === 403) return 'denied'
    if (!res.ok) return 'failed'
    const raw: unknown = await res.json()
    if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) return 'failed'
    return mapRemoteConfig(raw as Record<string, unknown>)
  } catch {
    return 'failed'
  } finally {
    clearTimeout(timer)
  }
}

/**
 * Makes the next `configure` download the config again instead of reusing one
 * from the last 5 minutes.
 */
export function clearRemoteConfigCache(): void {
  lastGood.clear()
  running.clear()
  denied.clear()
  remoteConfigLoader?.clear()
}
