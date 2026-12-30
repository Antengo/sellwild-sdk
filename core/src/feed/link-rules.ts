// The dealer and shop link rules of the remote app config's lower-case
// `linkRules` object (spec/FEED-PARITY.md section 5). The SDK holds no hosts
// or ids of its own: they all come from here.
//
// A missing, malformed or partial rule is off (`dealer` or `shop` null): links
// open as they are and taps send `click`. A bad value is not a failure; it is
// the same as no rule. Pure.

import { scalarText } from './text'

/** Car dealer links: tagged with the partner code as `tagParam`; their taps send `clickEvent`. */
export interface DealerLinkRule {
  hosts: string[]
  dataSource: string
  tagParam: string
  clickEvent: string
}

/** Shop links: opened through the click tracker `clickUrl`; a product page of a `dataSource` listing gets `productQuery`. */
export interface ShopLinkRule {
  hosts: string[]
  dataSource: string
  clickUrl: string
  productQuery: string
}

export interface LinkRules {
  dealer: DealerLinkRule | null
  shop: ShopLinkRule | null
}

/** The app config key. Lower-case: older SDKs pass UPPER_CASE object keys to Prebid Server. */
export const LINK_RULES_KEY = 'linkRules'

/** No rules: every link opens as it is, data source 31's `remote_url` too (links.ts). */
export const NO_LINK_RULES: LinkRules = Object.freeze({ dealer: null, shop: null })

const HOST = /^[a-z0-9-]+(\.[a-z0-9-]+)*$/
const HTTP = /^https?:\/\/[^/?#\s]+/i

type Obj = Record<string, unknown>

const objectOf = (raw: unknown): Obj | null =>
  raw !== null && typeof raw === 'object' && !Array.isArray(raw) ? raw as Obj : null

/** Non-blank text, trimmed; null for anything else. */
function textOf (o: Obj, key: string): string | null {
  const text = o[key]
  if (typeof text !== 'string') return null
  return text.trim() || null
}

/** Every entry a host name (trimmed, lower-cased); null when empty or any entry is not one. */
function hostsOf (raw: unknown): string[] | null {
  if (!Array.isArray(raw) || raw.length === 0) return null
  const hosts: string[] = []
  for (const h of raw) {
    const host = typeof h === 'string' ? h.trim().toLowerCase() : ''
    if (!HOST.test(host)) return null
    hosts.push(host)
  }
  return hosts
}

function dealerOf (raw: unknown): DealerLinkRule | null {
  const o = objectOf(raw)
  if (!o) return null
  const hosts = hostsOf(o.hosts)
  const dataSource = textOf(o, 'dataSource')
  const tagParam = textOf(o, 'tagParam')
  const clickEvent = textOf(o, 'clickEvent')
  if (!hosts || !dataSource || !tagParam || !clickEvent) return null
  return { hosts, dataSource, tagParam, clickEvent }
}

function shopOf (raw: unknown): ShopLinkRule | null {
  const o = objectOf(raw)
  if (!o) return null
  const hosts = hostsOf(o.hosts)
  const dataSource = textOf(o, 'dataSource')
  const clickUrl = textOf(o, 'clickUrl')
  const productQuery = o.productQuery
  if (!hosts || !dataSource || !clickUrl || !HTTP.test(clickUrl) || typeof productQuery !== 'string') return null
  return { hosts, dataSource, clickUrl, productQuery }
}

/**
 * The rules of one `linkRules` value. Each of `dealer` and `shop` is on only
 * when every one of its fields is there with the right type: `hosts` a
 * non-empty array of host names, `dataSource`, `tagParam`, `clickEvent`
 * non-blank text, `clickUrl` an absolute http(s) URL, `productQuery` text
 * (empty allowed).
 */
export function parseLinkRules (raw: unknown): LinkRules {
  const o = objectOf(raw)
  if (!o) return NO_LINK_RULES
  return { dealer: dealerOf(o.dealer), shop: shopOf(o.shop) }
}

/** The rules in a remote config payload (`config.remote`); none without them. */
export function linkRulesOf (remote: Record<string, unknown> | null | undefined): LinkRules {
  return parseLinkRules(remote ? remote[LINK_RULES_KEY] : undefined)
}

/**
 * Whether `url` is an http(s) link on one of `hosts` or a subdomain, with no
 * port or user info (the web's `hostLink`, `src/core/customizations/urls.ts`).
 */
export function matchesHosts (url: string, hosts: readonly string[]): boolean {
  // Host names hold only a-z, 0-9, '-' and '.' (parseLinkRules checks).
  const names = hosts.map((h) => h.replace(/\./g, '\\.')).join('|')
  return new RegExp(`^https?://([a-z0-9-]+\\.)*(${names})(?=[/?#]|$)`, 'i').test(url)
}

/** A listing's data source as text ('' when it has none), to compare with a rule's. */
export function dataSourceOf (raw: unknown): string {
  return scalarText(raw)
}
