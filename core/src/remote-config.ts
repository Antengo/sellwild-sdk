import { SellwildConfig, AdStack } from './types'
import { WIDGET_BASE_URL, SDK_VERSION } from './config'
import { logFailure, logFailuresWithFlags, type LogFailureInput } from './failures'
import { coerceFlag, coerceRate, parseRate } from './failures/core'
import { jsonKind, parseErrorName } from './json-kind'
import { monotonicMs } from './timing'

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

  // clientFailure kill switch and session sample rate (contracts/FAILURES.md 10)
  FAILURES_ENABLED: 'failuresEnabled',
  FAILURES_SAMPLE_RATE: 'failuresSampleRate',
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
 *
 * Pure: it does not report the values it had to ignore or coerce.
 * mapRemoteConfigWithIssues returns those too, and fetchRemoteConfig reports
 * them.
 */
export function mapRemoteConfig(raw: Record<string, unknown>): Partial<SellwildConfig> {
  return mapRemoteConfigWithIssues(raw).config
}

/** A mapped remote config and the failures found while mapping it. */
export interface RemoteConfigMapping {
  config: Partial<SellwildConfig>
  /**
   * How long the fetch took to answer (ms, monotonic), when it answered:
   * configure() records it as the config.fetch timing once the config's own
   * TIMING_* values apply (FAILURES.md 18.1).
   */
  fetchMs?: number
  /**
   * One report per CDN key whose value was ignored or coerced:
   * config.adstack.invalid (AD_STACK, AD_STACK_BY_ZONE) and
   * config.field.invalid (IAB_CATS, EVENTS_ENABLED, FAILURES_ENABLED,
   * FAILURES_SAMPLE_RATE). For the caller to report under the config's own
   * EVENTS_ENABLED, FAILURES_ENABLED and FAILURES_SAMPLE_RATE
   * (FAILURES.md 10.1).
   */
  issues: LogFailureInput[]
}

/** mapRemoteConfig, plus the values it had to ignore or coerce. Pure. */
export function mapRemoteConfigWithIssues(raw: Record<string, unknown>): RemoteConfigMapping {
  const mapped: Record<string, unknown> = { remote: raw }
  const issues: LogFailureInput[] = []

  for (const [cdnKey, value] of Object.entries(raw)) {
    const configKey = KEY_MAP[cdnKey]
    if (configKey !== undefined && value !== undefined && value !== null && value !== '') {
      const problem = configValueProblem(configKey, value)
      if (problem) issues.push({ code: problem.code, component: 'remoteConfig', severity: 'warn', message: `${cdnKey} ${problem.text}` })
      mapped[configKey] = coerceConfigValue(configKey, value)
    }
  }

  return { config: mapped as Partial<SellwildConfig>, issues }
}

type ConfigValueProblem = { code: 'config.adstack.invalid' | 'config.field.invalid'; text: string }

// Why coerceConfigValue has to ignore or coerce a value, or null when it
// reads it as sent. The text follows the CDN key in the report and never
// holds the value itself.
function configValueProblem(configKey: string, value: unknown): ConfigValueProblem | null {
  const field = (text: string): ConfigValueProblem => ({ code: 'config.field.invalid', text })
  const adstack = (text: string): ConfigValueProblem => ({ code: 'config.adstack.invalid', text })
  switch (configKey) {
    case 'eventsEnabled':
    case 'failuresEnabled':
      return ['boolean', 'number', 'string'].includes(typeof value) ? null : field(`is ${jsonKind(value)}, read as on`)
    case 'failuresSampleRate':
      // A number outside 0..1 is not an issue: the app-config contract allows
      // it and says the client clamps it (FAILURES.md 5.4). Above 1 reads as
      // 1, every session. Below 0 reads as 0, which samples out every
      // non-fatal report, this one included, so it could never be sent.
      return parseRate(value) === null ? field('is not a number or decimal text, read as 1') : null
    case 'iabCats':
      return Array.isArray(value) || typeof value === 'string' ? null : field(`is ${jsonKind(value)}, read as []`)
    case 'adStack':
      return parseAdStack(value) ? null : adstack(typeof value === 'string' ? 'is not a known mode, read as unset' : `is ${jsonKind(value)}, read as unset`)
    case 'adStackByZone': {
      if (!value || typeof value !== 'object' || Array.isArray(value)) return adstack(`is ${jsonKind(value)}, not a map, read as unset`)
      const modes = Object.values(value as Record<string, unknown>)
      const unknown = modes.filter((mode) => !parseAdStack(mode)).length
      return unknown === 0 ? null : adstack(`has ${unknown} of ${modes.length} zones with an unknown mode, dropped`)
    }
    default:
      return null
  }
}

/**
 * Coerce CDN values into the shape SellwildConfig expects.
 *
 * The CMS sometimes ships scalar values where the SDK type is an array (e.g.
 * `IAB_CATS: "IAB15"` instead of `["IAB15"]`). Normalize at the boundary so
 * downstream code can rely on the typed contract.
 */
function coerceConfigValue(configKey: string, value: unknown): unknown {
  if (configKey === 'eventsEnabled' || configKey === 'failuresEnabled') {
    // Kill switches: enabled unless the CMS ships an explicitly falsy value.
    // The CMS may store booleans as real JSON booleans OR strings, so coerce
    // both (contracts/FAILURES.md 5.3: false/0/no/off, ASCII trim and case).
    // Anything else (unexpected shape) leaves them ON.
    return coerceFlag(value, true)
  }
  if (configKey === 'failuresSampleRate') {
    // A number or decimal text clamped to 0..1; anything else is 1 (FAILURES.md 5.4).
    return coerceRate(value)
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
 * iOS and Android rules exactly, the copy saved on the device included. A
 * loader reports its own failed downloads; core does not report them again.
 * It also times them (config.fetch, contracts/FAILURES.md 18.1): only it knows
 * whether a config was downloaded or reused, so core gets no `fetchMs` from it.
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

/** The CDN URL of an app config: `{baseUrl}/app/{partnerCode}/{slug}.json`. Pure. */
export function buildRemoteConfigUrl(baseUrl: string, partnerCode: string, slug: string): string {
  return `${baseUrl}/app/${partnerCode}/${slug}.json`
}

/**
 * The config fetch headers: the `SellwildSDK/<version> (react-native)`
 * User-Agent version beacon (see requestConfig). Pure.
 */
export function remoteConfigHeaders(sdkVersion: string): Record<string, string> {
  return { 'User-Agent': `SellwildSDK/${sdkVersion} (react-native)` }
}

/**
 * Which failure a config fetch or body read that rejected reports: the
 * timeout when it fired, else `code`. A caller's abort never gets here: it
 * ends that caller's wait and leaves the shared download alone. Pure.
 */
export function classifyFetchError<C extends 'config.fetch.network' | 'config.fetch.parse'>(
  code: C,
  timedOut: boolean,
): C | 'config.fetch.timeout' {
  return timedOut ? 'config.fetch.timeout' : code
}

/** How long a downloaded config is reused. Matches the CDN's `max-age`. */
const REUSE_MS = 300_000

/** How many 403 answers in a row mean the config was removed. */
const DENIED_ANSWERS_BEFORE_GONE = 3

/** What a config request can answer instead of a config. */
type NoConfig = 'gone' | 'denied' | 'failed'

/** The last good download per URL. Older than `REUSE_MS`, it is only a fallback. */
const lastGood = new Map<string, { mapping: RemoteConfigMapping; at: number }>()
/** Downloads in progress, per URL and timeout. */
const running = new Map<string, Promise<RemoteConfigMapping>>()
/** 403 answers in a row, per URL. */
const denied = new Map<string, number>()
/** The last JSON the loader gave per URL, mapped: the same text again is the same config. */
const lastLoaded = new Map<string, { json: string; mapping: RemoteConfigMapping }>()
/** The mappings whose issues and fetch time a caller already took (takeOnce). */
const taken = new WeakSet<RemoteConfigMapping>()

const emptyMapping = (): RemoteConfigMapping => ({ config: {}, issues: [] })

/**
 * `mapping` for one caller: its issues and fetch time go to the first caller
 * only, so a config shared by several calls or reused from memory is reported
 * once.
 */
function takeOnce(mapping: RemoteConfigMapping): RemoteConfigMapping {
  if (taken.has(mapping)) return { config: mapping.config, issues: [] }
  taken.add(mapping)
  return mapping
}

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
 *
 * Each failed download is reported once with logFailure (config.fetch.*,
 * config.parse.invalid), however many calls share it, and so is each CDN
 * value that had to be ignored or coerced (config.adstack.invalid,
 * config.field.invalid; see mapRemoteConfigWithIssues). A caller's abort ends
 * only its own call and is not a failure.
 *
 * The value reports honor the fetched config's own EVENTS_ENABLED,
 * FAILURES_ENABLED and FAILURES_SAMPLE_RATE (FAILURES.md 10.1) as well as
 * the failure context's: each goes out only when both allow it
 * (logFailuresWithFlags). The failure context does not change, so fetching a
 * config never turns reports on or off for anything else. configure() does
 * not call this; it applies the whole config, overrides included, to the
 * context and then reports the same issues.
 */
export async function fetchRemoteConfig(
  partnerCode: string,
  slug: string,
  options: RemoteConfigOptions = {}
): Promise<Partial<SellwildConfig>> {
  const { config, issues } = await fetchRemoteConfigWithIssues(partnerCode, slug, options)
  logFailuresWithFlags(
    { eventsEnabled: config.eventsEnabled, failuresEnabled: config.failuresEnabled, failuresSampleRate: config.failuresSampleRate },
    issues,
  )
  return config
}

/**
 * fetchRemoteConfig, but the CMS values it had to ignore or coerce come back
 * as `issues` (each with the config URL) instead of being reported, so the
 * caller can report them once the config's own kill switches are applied
 * (FAILURES.md 10.1). A failure to load the config is still reported here:
 * no config flags exist yet, and unset flags mean on (FAILURES.md 3.2).
 * A config reused from memory, or shared with a call that already took them,
 * comes back with no issues.
 */
export async function fetchRemoteConfigWithIssues(
  partnerCode: string,
  slug: string,
  options: RemoteConfigOptions = {}
): Promise<RemoteConfigMapping> {
  const url = buildRemoteConfigUrl(options.baseUrl || WIDGET_BASE_URL, partnerCode, slug)
  const timeout = options.timeout ?? 5000

  // The loader knows only the default CDN.
  const pending = remoteConfigLoader && !options.baseUrl
    ? loadWith(remoteConfigLoader, partnerCode, slug, url, { timeout, useCachedConfigFirst: options.useCachedConfigFirst ?? false })
    : download(url, slug, timeout)
  const mapping = await (options.signal ? unlessAborted(pending, options.signal) : pending)
  return takeOnce(mapping)
}

/** The config from the loader. Never rejects. */
async function loadWith(
  loader: RemoteConfigLoader,
  partnerCode: string,
  slug: string,
  url: string,
  options: { timeout: number; useCachedConfigFirst: boolean },
): Promise<RemoteConfigMapping> {
  let json: string | null
  try {
    json = await loader.load(partnerCode, slug, options)
  } catch (error) {
    // The React Native loader never rejects, so its own report cannot cover this.
    logFailure({ code: 'config.fetch.network', component: 'remoteConfig', message: 'the config loader failed', error, url, context: { slug } })
    return emptyMapping()
  }
  // None: never downloaded, or removed. The loader reported why.
  if (!json) return emptyMapping()
  const last = lastLoaded.get(url)
  if (last?.json === json) return last.mapping

  let raw: unknown
  try {
    raw = JSON.parse(json)
  } catch (error) {
    logFailure({ ...notJson(error), component: 'remoteConfig', url, context: { slug } })
    return emptyMapping()
  }
  const mapping = mapBody(raw, url, slug)
  if (!mapping) return emptyMapping()
  lastLoaded.set(url, { json, mapping })
  return mapping
}

/** Resolves to an empty config on abort; the shared download goes on. */
function unlessAborted(pending: Promise<RemoteConfigMapping>, signal: AbortSignal): Promise<RemoteConfigMapping> {
  if (signal.aborted) return Promise.resolve(emptyMapping())
  return new Promise((resolve) => {
    const onAbort = () => resolve(emptyMapping())
    signal.addEventListener('abort', onAbort)
    void pending.then((mapping) => {
      signal.removeEventListener('abort', onAbort)
      resolve(mapping)
    })
  })
}

/** The recent config, the download in progress, or a new download. Never rejects. */
function download(url: string, slug: string, timeout: number): Promise<RemoteConfigMapping> {
  const cached = lastGood.get(url)
  const age = cached ? Date.now() - cached.at : -1
  // A negative age means the device clock was moved back.
  if (cached && age >= 0 && age < REUSE_MS) return Promise.resolve(cached.mapping)

  // The timeout is part of the key: a caller never waits longer than it asked
  // to because it joined a more patient download.
  const key = `${timeout} ${url}`
  const joined = running.get(key)
  if (joined) return joined

  const started: Promise<RemoteConfigMapping> = requestConfig(url, slug, timeout).then((outcome) => {
    // Cleared while it ran: answer the callers, keep nothing.
    if (running.get(key) !== started) return typeof outcome === 'string' ? emptyMapping() : outcome
    running.delete(key)
    if (typeof outcome !== 'string') {
      lastGood.set(url, { mapping: outcome, at: Date.now() })
      denied.delete(url)
      return outcome
    }
    const refusals = outcome === 'denied' ? (denied.get(url) ?? 0) + 1 : 0
    if (outcome === 'denied') denied.set(url, refusals)
    if (outcome === 'gone' || refusals >= DENIED_ANSWERS_BEFORE_GONE) {
      lastGood.delete(url)
      denied.delete(url)
    }
    return lastGood.get(url)?.mapping ?? emptyMapping()
  })
  running.set(key, started)
  return started
}

/** One request, its failure reported here, once per download. Never rejects. */
async function requestConfig(url: string, slug: string, timeout: number): Promise<RemoteConfigMapping | NoConfig> {
  const controller = new AbortController()
  let timedOut = false
  const timer = setTimeout(() => {
    timedOut = true
    controller.abort()
  }, timeout)
  // A fetch or body read that rejected, reported as classifyFetchError says.
  const failed = (failure: FetchFailure): 'failed' => {
    const code = classifyFetchError(failure.code, timedOut)
    logFailure(code === 'config.fetch.timeout'
      ? { code, component: 'remoteConfig', message: `no answer in ${timeout} ms`, url, context: { slug, timeoutMs: timeout } }
      : { ...failure, component: 'remoteConfig', url, context: { slug } })
    return 'failed'
  }

  try {
    // Version beacon: a `SellwildSDK/<version> (react-native)` User-Agent fires
    // on every config download (independent of the events kill switch) and lands
    // in CloudFront cs(User-Agent) logs for an installed-base census. RN honors
    // the custom UA; browsers ignore it (web is out of scope for app census). No
    // query params — that would fragment the CloudFront cache.
    let res: Response
    const started = monotonicMs()
    try {
      res = await fetch(url, { signal: controller.signal, headers: remoteConfigHeaders(SDK_VERSION) })
    } catch (error) {
      return failed({ code: 'config.fetch.network', error })
    }
    if (!res.ok) {
      // A missing config answers 403 AccessDenied XML (contracts/samples).
      logFailure({ code: 'config.fetch.http', component: 'remoteConfig', message: `HTTP ${res.status}`, httpStatus: res.status, url, context: { slug, status: res.status } })
      if (res.status === 404 || res.status === 410) return 'gone'
      return res.status === 403 ? 'denied' : 'failed'
    }

    let raw: unknown
    try {
      raw = await res.json()
    } catch (error) {
      return failed(notJson(error))
    }
    const mapping = mapBody(raw, url, slug)
    return mapping ? { ...mapping, fetchMs: monotonicMs() - started } : 'failed'
  } finally {
    clearTimeout(timer)
  }
}

interface FetchFailure {
  code: 'config.fetch.network' | 'config.fetch.parse'
  error: unknown
  message?: string
}

// Only the error's name is sent: its message quotes part of the body.
function notJson(error: unknown): FetchFailure {
  return { code: 'config.fetch.parse', message: 'config body is not JSON', error: parseErrorName(error) }
}

/** A parsed config body mapped, each issue with its URL; null, reported, when it is not an object. */
function mapBody(raw: unknown, url: string, slug: string): RemoteConfigMapping | null {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    logFailure({ code: 'config.parse.invalid', component: 'remoteConfig', message: `config JSON is ${jsonKind(raw)}`, url, context: { slug } })
    return null
  }
  const { config, issues } = mapRemoteConfigWithIssues(raw as Record<string, unknown>)
  return { config, issues: issues.map((issue) => ({ ...issue, url })) }
}

/**
 * Makes the next `configure` download the config again instead of reusing one
 * from the last 5 minutes.
 */
export function clearRemoteConfigCache(): void {
  lastGood.clear()
  running.clear()
  denied.clear()
  lastLoaded.clear()
  remoteConfigLoader?.clear()
}
