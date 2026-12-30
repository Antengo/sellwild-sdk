// The URL a listing tap opens, the same as the web widget's listingUrl and
// withWidgetUid (spec/FEED-PARITY.md section 5). Pure. URLs are read and
// written by hand, not with `new URL`: React Native's URL lacks most of
// searchParams.

import type { FailureCode } from '../failures'
import { feedTag } from './hash'
import { NO_LINK_RULES, dataSourceOf, matchesHosts, type LinkRules } from './link-rules'
import { FEED_BASE, FEED_CONTROL, type FeedArmTag } from './slices'

export const PRODUCT_URL = 'https://sellwild.com/product'
/** The failure a refused or untaggable link reports. */
export const INVALID_LINK: FailureCode = 'listings.item_url.invalid'

const SELLWILD_LINK = /^https:\/\/(www\.)?sellwild\.com(?=[/?#]|$)/i
const SELLWILD_HOST = /(^|\.)sellwild\.com$/i
const DEALER_TAG = /^[a-z0-9_-]{1,40}$/i
const SCHEME = /^([a-zA-Z][a-zA-Z0-9+.-]*):/
/** The data source whose listings open their `remote_url` when the app config has no link rules, as before there were rules. */
const DEALER_SOURCE = '31'
const HTTP_URL = /^(https?):\/\/([^/?#]*)([^?#]*)(\?[^#]*)?(#[\s\S]*)?$/i

/** What a listing link needs. */
export interface ListingLinkInput {
  id: string | number
  url?: string | null
  dataSourceId?: string | number | null
  remote_url?: string | null
}

/** A resolved link, and the failures it raised. */
export interface ResolvedLink {
  url: string
  failures: Array<{ code: FailureCode, message: string }>
}

/**
 * Whether a link may be opened: http(s), or a relative path. The scheme is
 * read the way a URL parser reads it (leading spaces and controls dropped,
 * tabs and newlines removed), so ` javascript:` is caught too.
 */
export function isWebLink (url: string): boolean {
  // eslint-disable-next-line no-control-regex -- the URL parser's own strip set
  const cleaned = url.replace(/^[\u0000- ]+/, '').replace(/[\t\n\r]/g, '')
  const scheme = SCHEME.exec(cleaned)
  if (!scheme) return true
  const name = scheme[1].toLowerCase()
  return name === 'http' || name === 'https'
}

/** Whether a tapped link leaves sellwild.com (pf_fo / pf_co / pf_lo). */
export function isOffsite (url: string): boolean {
  const m = HTTP_URL.exec(url.trim())
  if (!m) return false
  const authority = m[2]
  const host = authority.slice(authority.lastIndexOf('@') + 1).split(':')[0]
  return !SELLWILD_HOST.test(host)
}

/** A dealer link with the partner code as `tagParam` (replacing any). A code that is not plain text leaves the link as it is. */
export function dealerTaggedUrl (url: string, partnerCode: string | null | undefined, tagParam: string): string {
  const code = String(partnerCode ?? '').trim().toLowerCase()
  if (!DEALER_TAG.test(code)) return url
  return setSearchParam(url, tagParam, code) ?? url
}

/** The shop's click tracker `clickUrl` deep-linking to a product, its `utm_*` parameters (any case) dropped. */
export function shopClickUrl (url: string, clickUrl: string): string {
  const product = removeSearchParams(url, (k) => k.toLowerCase().startsWith('utm_')) ?? url
  return clickUrl + encodeURIComponent(product)
}

/** The `&sw=<feedTag>` part of a sellwild.com product link; no tag reads as base, control, ''. */
export function armQuery (tag: Partial<FeedArmTag> | null | undefined): string {
  const t = tag || {}
  return `&sw=${feedTag(t.swx || FEED_BASE, t.swr || FEED_CONTROL, typeof t.swv === 'string' ? t.swv : '')}`
}

/**
 * A listing's tap URL, under the app config's link rules:
 * 1. its own url: a dealer link tagged with the partner code, a shop link
 *    through the click tracker, any other with the theme's `bhTag` as `tag`
 *    when set;
 * 2. a dealer data source listing's `remote_url`, tagged when it is a dealer link;
 * 3. else the sellwild.com product page with the partner and `sw=` (and the
 *    shop's product query for a shop data source listing).
 * A link that is not http(s) is refused: the product page instead, and a
 * `listings.item_url.invalid` failure. With no rules at all, links open as
 * they are, data source 31's `remote_url` too, as every SDK did before rules.
 */
export function listingUrl (
  listing: ListingLinkInput,
  tag: Partial<FeedArmTag> | null | undefined,
  partnerCode: string,
  bhTag?: string | null,
  rules: LinkRules = NO_LINK_RULES,
): ResolvedLink {
  const resolved = resolve(listing, tag, partnerCode, bhTag, rules)
  if (isWebLink(resolved.url)) return resolved
  const product = resolve({ ...listing, url: '', remote_url: undefined }, tag, partnerCode, bhTag, rules)
  return { url: product.url, failures: [{ code: INVALID_LINK, message: 'listing url refused: not an http(s) link' }] }
}

/**
 * The `remote_url` a listing with no url of its own opens, or null. The
 * dealer rule names the data source that has one; with no rules at all it is
 * DEALER_SOURCE.
 */
function dealerRemote (listing: ListingLinkInput, { dealer, shop }: LinkRules): string | null {
  const source = dealer ? dealer.dataSource : shop ? null : DEALER_SOURCE
  if (source === null || dataSourceOf(listing.dataSourceId) !== source) return null
  return typeof listing.remote_url === 'string' && listing.remote_url ? listing.remote_url : null
}

function resolve (
  listing: ListingLinkInput,
  tag: Partial<FeedArmTag> | null | undefined,
  partnerCode: string,
  bhTag: string | null | undefined,
  rules: LinkRules,
): ResolvedLink {
  const { dealer, shop } = rules
  const url = typeof listing.url === 'string' ? listing.url : ''
  if (url && dealer && matchesHosts(url, dealer.hosts)) return { url: dealerTaggedUrl(url, partnerCode, dealer.tagParam), failures: [] }
  if (url && shop && matchesHosts(url, shop.hosts)) return { url: shopClickUrl(url, shop.clickUrl), failures: [] }
  if (url) {
    if (!bhTag) return { url, failures: [] }
    const tagged = setSearchParam(url, 'tag', bhTag)
    if (tagged === null) return { url, failures: [{ code: INVALID_LINK, message: 'listing url cannot be tagged: not an absolute url' }] }
    return { url: tagged, failures: [] }
  }
  const remote = dealerRemote(listing, rules)
  if (remote) return { url: dealer && matchesHosts(remote, dealer.hosts) ? dealerTaggedUrl(remote, partnerCode, dealer.tagParam) : remote, failures: [] }
  const productQuery = shop && dataSourceOf(listing.dataSourceId) === shop.dataSource ? shop.productQuery : ''
  return { url: `${PRODUCT_URL}/${listing.id}?p=${partnerCode}&utm_source=${partnerCode}${armQuery(tag)}${productQuery}`, failures: [] }
}

/**
 * A sellwild.com link with the reader id as `sw_wuid` (replacing one already
 * there). Any other link, or no id, gives the url as it is.
 */
export function withWidgetUid (url: string, uid: string | null | undefined): string {
  if (!uid || !SELLWILD_LINK.test(url)) return url
  const hash = url.indexOf('#')
  const head = hash < 0 ? url : url.slice(0, hash)
  const q = head.indexOf('?')
  const params = q < 0 ? [] : head.slice(q + 1).split('&').filter((p) => p && !/^sw_wuid(=|$)/.test(p))
  params.push(`sw_wuid=${encodeURIComponent(uid)}`)
  return `${q < 0 ? head : head.slice(0, q)}?${params.join('&')}${hash < 0 ? '' : url.slice(hash)}`
}

// ── URL helpers: the WHATWG URL / URLSearchParams behaviour the web relies on ──

interface HttpUrl { origin: string, path: string, query: string | null, fragment: string }

function parseHttp (url: string): HttpUrl | null {
  const m = HTTP_URL.exec(url)
  if (!m) return null
  const authority = m[2]
  if (!authority) return null
  const at = authority.lastIndexOf('@')
  const host = at < 0 ? authority.toLowerCase() : authority.slice(0, at + 1) + authority.slice(at + 1).toLowerCase()
  return {
    origin: `${m[1].toLowerCase()}://${host}`,
    path: m[3] || '/',
    query: m[4] !== undefined ? m[4].slice(1) : null,
    fragment: m[5] || '',
  }
}

function parsePairs (query: string | null): Array<[string, string]> {
  return (query || '').split('&').filter(Boolean).map((part): [string, string] => {
    const eq = part.indexOf('=')
    return eq < 0 ? [formDecode(part), ''] : [formDecode(part.slice(0, eq)), formDecode(part.slice(eq + 1))]
  })
}

function serialize (u: HttpUrl, pairs: Array<[string, string]>): string {
  const q = pairs.map(([k, v]) => `${formEncode(k)}=${formEncode(v)}`).join('&')
  return u.origin + u.path + (q ? `?${q}` : '') + u.fragment
}

/**
 * `new URL(url)` + `searchParams.set(key, value)`: the first `key` gets
 * `value`, later ones go, or it is added at the end. Null for a URL that
 * cannot be read as absolute (a relative link). A non-http(s) absolute link
 * gets the pair appended (it is refused later anyway).
 */
export function setSearchParam (url: string, key: string, value: string): string | null {
  const u = parseHttp(url)
  if (!u) {
    if (!SCHEME.test(url)) return null
    const hash = url.indexOf('#')
    const head = hash < 0 ? url : url.slice(0, hash)
    return `${head}${head.indexOf('?') >= 0 ? '&' : '?'}${formEncode(key)}=${formEncode(value)}${hash < 0 ? '' : url.slice(hash)}`
  }
  const pairs = parsePairs(u.query)
  const first = pairs.findIndex(([k]) => k === key)
  if (first < 0) {
    pairs.push([key, value])
  } else {
    pairs[first] = [key, value]
    for (let i = pairs.length - 1; i > first; i--) if (pairs[i][0] === key) pairs.splice(i, 1)
  }
  return serialize(u, pairs)
}

/** `new URL(url)` with every search param whose name matches `drop` deleted; the URL as read when none does. */
export function removeSearchParams (url: string, drop: (name: string) => boolean): string | null {
  const u = parseHttp(url)
  if (!u) return null
  const pairs = parsePairs(u.query)
  if (!pairs.some(([k]) => drop(k))) return u.origin + u.path + (u.query !== null ? `?${u.query}` : '') + u.fragment
  return serialize(u, pairs.filter(([k]) => !drop(k)))
}

const HEX = '0123456789ABCDEF'

function utf8Encode (s: string): number[] {
  const out: number[] = []
  for (let i = 0; i < s.length; i++) {
    let cp = s.charCodeAt(i)
    if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1)
      if (d >= 0xdc00 && d <= 0xdfff) {
        cp = (cp - 0xd800) * 0x400 + (d - 0xdc00) + 0x10000
        i++
      }
    }
    if (cp >= 0xd800 && cp <= 0xdfff) cp = 0xfffd
    if (cp < 0x80) out.push(cp)
    else if (cp < 0x800) out.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f))
    else if (cp < 0x10000) out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f))
    else out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f))
  }
  return out
}

/**
 * UTF-8 bytes as text, as the WHATWG decoder reads them: a bad sequence
 * gives one U+FFFD for its longest valid start, and the byte that broke it
 * is read again.
 */
function utf8Decode (bytes: number[]): string {
  let out = ''
  let i = 0
  while (i < bytes.length) {
    const b = bytes[i]
    if (b < 0x80) {
      out += String.fromCharCode(b)
      i++
      continue
    }
    let need = 0
    let cp = 0
    let lower = 0x80
    let upper = 0xbf
    if (b >= 0xc2 && b <= 0xdf) {
      need = 1
      cp = b & 0x1f
    } else if (b >= 0xe0 && b <= 0xef) {
      need = 2
      cp = b & 0x0f
      if (b === 0xe0) lower = 0xa0
      if (b === 0xed) upper = 0x9f
    } else if (b >= 0xf0 && b <= 0xf4) {
      need = 3
      cp = b & 0x07
      if (b === 0xf0) lower = 0x90
      if (b === 0xf4) upper = 0x8f
    } else {
      out += '\ufffd'
      i++
      continue
    }
    let j = 1
    for (; j <= need; j++) {
      const c = bytes[i + j]
      if (c === undefined || c < lower || c > upper) break
      cp = (cp << 6) | (c & 0x3f)
      lower = 0x80
      upper = 0xbf
    }
    if (j <= need) {
      out += '\ufffd'
      i += j
      continue
    }
    out += String.fromCodePoint(cp)
    i += need + 1
  }
  return out
}

/** application/x-www-form-urlencoded, as URLSearchParams writes it. */
function formEncode (s: string): string {
  let out = ''
  for (const c of utf8Encode(s)) {
    if ((c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || (c >= 0x30 && c <= 0x39) || c === 0x2a || c === 0x2d || c === 0x2e || c === 0x5f) out += String.fromCharCode(c)
    else if (c === 0x20) out += '+'
    else out += '%' + HEX[c >> 4] + HEX[c & 0xf]
  }
  return out
}

const isHex = (c: string) => /^[0-9a-fA-F]$/.test(c)

function formDecode (s: string): string {
  const bytes: number[] = []
  for (let i = 0; i < s.length; i++) {
    const c = s[i]
    if (c === '+') bytes.push(0x20)
    else if (c === '%' && i + 2 < s.length && isHex(s[i + 1]) && isHex(s[i + 2])) {
      bytes.push(parseInt(s.slice(i + 1, i + 3), 16))
      i += 2
    } else {
      const code = s.charCodeAt(i)
      const pair = code >= 0xd800 && code <= 0xdbff && i + 1 < s.length
      for (const b of utf8Encode(pair ? s.slice(i, i + 2) : c)) bytes.push(b)
      if (pair) i++
    }
  }
  return utf8Decode(bytes)
}
