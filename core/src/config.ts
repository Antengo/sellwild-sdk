import { SellwildConfig, PartialSellwildConfig } from './types'
import { fetchRemoteConfigWithIssues, type RemoteConfigOptions } from './remote-config'
import { eventQueue } from './event-queue'
import { logFailure, setFailureContext, type LogFailureInput } from './failures'
import { coerceFlag } from './failures/core'
import { recordTiming, setTimingContext } from './timing'

export const WIDGET_BASE_URL = 'https://widget.sellwild.com'
export const SELLWILD_URL = 'https://sellwild.com'
export const EVENTS_URL = 'https://events.sellwild.com/events/queue'
export const DEFAULT_LISTINGS_URL = 'https://cache.sellwild.com/listings-img-data-sm'

/**
 * SDK version, stamped into analytics events (`attributes.sdkVersion`) and the
 * config-fetch User-Agent beacon so the installed base can be censused. Keep in
 * lockstep with the package manifests (package.json / podspec / build.gradle.kts)
 * and the native version constants.
 */
export const SDK_VERSION = '1.15.0'

const defaultConfig: Omit<SellwildConfig, 'partnerCode'> = {
  slug: '',
  name: '',
  listingsUrl: undefined,

  // Display defaults
  title: '',
  linkText: 'View all',
  buyNowText: 'Buy now',
  titleColor: '#000000',
  titleSize: 16,
  linkColor: '#0066cc',
  linkSize: 14,
  fontSize: 13,
  fontFamily: '',
  fontColor: '#ffffff',
  fontUrl: '',
  priceColor: '#333333',
  priceFontColor: '#ffffff',
  marginBottom: 10,
  cardWidth: '300px',
  cardHeight: '250px',
  overlayTitle: false,
  colors: ['#333333'],
  watermark: false,
  watermarkTitle: 'Powered%20by%20Sellwild',

  // Layout
  defaultWidth: 1200,
  breakpoints: { col2: 600, col3: 900, col4: 1200, col5: 1500, col6: 1800 },

  // Ads
  bannerZid: 0,
  bottomBannerZid: 0,
  mobileBannerZid: 0,
  mobileZids: [],
  displayZids: [],
  skyscraperZid: 0,
  hideBannerTop: false,
  hideBannerBottom: false,
  gamTag: '',
  gamTagDesc: '',
  gptProxyUrl: '',
  disableGpt: false,
  adUnits: '',
  safeFrame: false,
  adDisableDisplay: false,

  // Ad refresh
  adRefreshMax: 0,
  adRefreshMaxMobile: 0,
  adRefreshInterval: 30000,
  maxFailedAuctions: 3,
  prebidDefer: 0,
  prebidSrc: '',
  floorMultiplier: 1,

  // Compliance
  gppEnabled: false,
  tcfVersion: 0,
  consentManagement: '',
  schainSid: '',
  s2sConfig: '',
  iabCats: [],

  // Third-party
  boltive: false,
  boltiveClientId: '',
  lotame: false,
  audigent: false,
  identityHub: false,
  growthcode: '',
  bhTag: '',

  // Analytics — events on by default; CMS EVENTS_ENABLED=false is the kill switch
  eventsEnabled: true,
  // clientFailure reporting — on, every session; CMS FAILURES_ENABLED and
  // FAILURES_SAMPLE_RATE turn it off or sample it
  failuresEnabled: true,
  failuresSampleRate: 1,

  // Debug
  debug: false,
  membershipType: '',
  minBidCacheTTL: 0,
  eventHistoryTTL: 0,
}

/**
 * A copy of the SDK defaults. Arrays and objects in it are copied too, so the
 * caller can change it without touching the shared defaults. Pure.
 */
export function getDefaultConfig(): Omit<SellwildConfig, 'partnerCode'> {
  const copy: Record<string, unknown> = {}
  for (const [key, value] of Object.entries(defaultConfig)) {
    copy[key] = Array.isArray(value) ? [...value] : value !== null && typeof value === 'object' ? { ...value } : value
  }
  return copy as Omit<SellwildConfig, 'partnerCode'>
}

/**
 * `layers` spread over `defaults` in order, later layers winning key by key,
 * as configure() and buildConfigWithRemote() merge. A key a layer sets to
 * undefined still wins, as spread always has; an undefined layer adds
 * nothing. Pure.
 */
export function mergeConfig(
  defaults: Omit<SellwildConfig, 'partnerCode'>,
  ...layers: Array<Partial<SellwildConfig> | undefined>
): SellwildConfig {
  return layers.reduce<Record<string, unknown>>((merged, layer) => ({ ...merged, ...layer }), { ...defaults }) as unknown as SellwildConfig
}

/**
 * @deprecated since 1.2.0 — prefer `configure(partnerCode, slug)` for the
 * remote-config-first flow. `buildConfig` remains for static/offline integrations.
 */
export function buildConfig(partial: PartialSellwildConfig): SellwildConfig {
  return mergeConfig(defaultConfig, partial)
}

// Partner first, before any fetch, so a failed config fetch is still
// attributed to the partner and its slug (contracts/FAILURES.md 3.2).
function setRuntimePartner(partnerCode: string, slug: string): void {
  setFailureContext({ partnerCode, slug })
  eventQueue.setPartnerCode(partnerCode)
}

// After the remote config resolves: the EVENTS_ENABLED kill switch, debug and
// the clientFailure flags. `eventsEnabled` is coerced again because host
// overrides are not type-checked at runtime (an `undefined` would otherwise
// turn events off). Then the CMS values the fetch had to ignore or coerce are
// reported, so they honor this config's kill switches (FAILURES.md 10.1).
function applyRuntimeFlags(config: SellwildConfig, issues: readonly LogFailureInput[], fetchMs?: number): void {
  eventQueue.setRemoteEnabled(coerceFlag(config.eventsEnabled, true))
  setTimingContext({
    timingEnabled: config.remote?.TIMING_ENABLED,
    timingSampleRate: config.remote?.TIMING_SAMPLE_RATE,
    remote: config.remote,
  })
  setFailureContext({
    debug: config.debug,
    eventsEnabled: config.eventsEnabled,
    failuresEnabled: config.failuresEnabled,
    failuresSampleRate: config.failuresSampleRate,
  })
  for (const issue of issues) logFailure(issue)
  if (fetchMs !== undefined) recordTiming('config.fetch', fetchMs)
}

/**
 * @deprecated since 1.2.0 — prefer `configure(partnerCode, slug, { overrides })`.
 *
 * Builds config with remote overrides from the CDN.
 *
 * Merge order: defaults → partner static config → remote CDN config
 *
 * The remote config is fetched from widget.sellwild.com/app/{partnerCode}/{slug}.json.
 * If the fetch fails (network, timeout, 404), falls back to the static config
 * so the app is never blocked by remote config availability. The fetch
 * reports its own failure (logFailure); this fallback does not report it again.
 * CMS values the fetch had to ignore or coerce are reported after the merged
 * config's kill switches apply, as configure() does.
 */
export async function buildConfigWithRemote(
  partial: PartialSellwildConfig,
  remoteSlug: string,
  options?: RemoteConfigOptions,
): Promise<SellwildConfig> {
  setRuntimePartner(partial.partnerCode, remoteSlug)
  const { config: remote, issues, fetchMs } = await fetchRemoteConfigWithIssues(partial.partnerCode, remoteSlug, options)
  const config = mergeConfig(defaultConfig, partial, remote)
  applyRuntimeFlags(config, issues, fetchMs)
  return config
}

export interface ConfigureOptions extends RemoteConfigOptions {
  /**
   * App-controlled values that override the remote CDN config.
   * Use this for values the host app must control at runtime — for example,
   * `appBundleId` from the host's bundle metadata, or `debug: __DEV__`.
   *
   * Merge order: defaults → remote CDN config → overrides
   */
  overrides?: Partial<SellwildConfig>
}

/**
 * The first-class entry point for the SDK in 1.2.0+. Fetches the partner's
 * remote config from the Sellwild CDN and returns a fully-populated
 * `SellwildConfig`.
 *
 * The CDN JSON at `https://widget.sellwild.com/app/{partnerCode}/{slug}.json`
 * carries `LISTINGS`, ad zones, refresh intervals, partners, and compliance
 * flags. Anything missing falls back to the SDK's deterministic defaults.
 *
 * Failure handling: if the fetch fails (network error, timeout, non-2xx),
 * `configure` returns a defaulted `SellwildConfig` with the supplied
 * `partnerCode` and `slug`. Ads still render — `listingsUrl` falls back to
 * the general listings cache (`DEFAULT_LISTINGS_URL`). The fetch reports the
 * failure itself (logFailure, attributed to `partnerCode`).
 *
 * Runtime state: sets the partner for events and failure reports before the
 * fetch, then applies `eventsEnabled` to the events queue (an app's own
 * `eventQueue.setEnabled(false)` still stands) and `debug`,
 * `failuresEnabled` and `failuresSampleRate` to failure reporting. Only then
 * does it report the CMS values it had to ignore or coerce
 * (config.adstack.invalid, config.field.invalid), so a config that turns
 * events or failures off sends no report about itself.
 *
 * @example
 *   const config = await configure('acme', 'acme-main')
 *
 * @example with overrides
 *   const config = await configure('acme', 'acme-main', {
 *     overrides: { appBundleId: 'com.acme.app', debug: __DEV__ },
 *   })
 */
export async function configure(
  partnerCode: string,
  slug: string,
  options: ConfigureOptions = {},
): Promise<SellwildConfig> {
  const { overrides, ...remoteOptions } = options
  setRuntimePartner(partnerCode, slug)
  const { config: remote, issues, fetchMs } = await fetchRemoteConfigWithIssues(partnerCode, slug, remoteOptions)
  const config = mergeConfig(defaultConfig, { partnerCode, slug }, remote, overrides)
  applyRuntimeFlags(config, issues, fetchMs)
  return config
}

export function getMainUrl(config: SellwildConfig, type: 'sell' | 'post' | 'buy', source: string): string {
  const base = SELLWILD_URL
  const params = new URLSearchParams({
    p: config.partnerCode,
    utm_source: source,
    utm_medium: 'widget',
  })
  return `${base}/${type}?${params.toString()}`
}

export function currencyToSymbol(currency: string): string {
  const map: Record<string, string> = {
    USD: '$',
    EUR: '€',
    GBP: '£',
    CAD: 'CA$',
    AUD: 'A$',
  }
  return map[currency] || currency || '$'
}
