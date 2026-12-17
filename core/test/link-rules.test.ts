// The app config's `linkRules` (spec/FEED-PARITY.md section 5): a bad value is
// the same as none, and never a failure. Example hosts and ids only.

import { describe, expect, it } from 'vitest'
import { EXAMPLE_LINK_RULES, feedFailures, sdk } from './support/feed'

const CLICK_URL = EXAMPLE_LINK_RULES.shop.clickUrl
const dealerWith = (key: string, value: unknown) => sdk.parseLinkRules({ dealer: { ...EXAMPLE_LINK_RULES.dealer, [key]: value } })
const shopWith = (key: string, value: unknown) => sdk.parseLinkRules({ shop: { ...EXAMPLE_LINK_RULES.shop, [key]: value } })

describe('linkRules', () => {
  it('full rules parse into both rules', () => {
    const rules = sdk.linkRulesOf({ linkRules: { ...EXAMPLE_LINK_RULES, shop: { ...EXAMPLE_LINK_RULES.shop, productQuery: '&tda=7' } } })
    expect(rules).toEqual({
      dealer: { hosts: ['dealer.example'], dataSource: '31', tagParam: 'tag', clickEvent: 'clickDealer' },
      shop: { hosts: ['shop.example'], dataSource: '35', clickUrl: CLICK_URL, productQuery: '&tda=7' },
    })
    expect(feedFailures()).toEqual([])
  })

  it('no config, no key or a value that is not an object is no rules', () => {
    expect(sdk.linkRulesOf(undefined)).toBe(sdk.NO_LINK_RULES)
    expect(sdk.linkRulesOf(null)).toBe(sdk.NO_LINK_RULES)
    expect(sdk.linkRulesOf({ other: 1 })).toBe(sdk.NO_LINK_RULES)
    expect(sdk.linkRulesOf({ linkRules: 'x' })).toBe(sdk.NO_LINK_RULES)
    expect(sdk.linkRulesOf({ linkRules: [EXAMPLE_LINK_RULES] })).toBe(sdk.NO_LINK_RULES)
    // UPPER_CASE is a different key: older SDKs pass those to Prebid Server.
    expect(sdk.linkRulesOf({ LINKRULES: EXAMPLE_LINK_RULES })).toBe(sdk.NO_LINK_RULES)
    expect(sdk.parseLinkRules({})).toEqual(sdk.NO_LINK_RULES)
    expect(sdk.parseLinkRules({ dealer: 'x', shop: 1 })).toEqual(sdk.NO_LINK_RULES)
    expect(sdk.parseLinkRules({ dealer: null, shop: [] })).toEqual(sdk.NO_LINK_RULES)
    expect(feedFailures()).toEqual([])
  })

  it('a missing dealer or shop turns only that rule off', () => {
    const dealerOnly = sdk.parseLinkRules({ dealer: EXAMPLE_LINK_RULES.dealer })
    expect(dealerOnly.dealer).not.toBeNull()
    expect(dealerOnly.shop).toBeNull()
    const shopOnly = sdk.parseLinkRules({ shop: EXAMPLE_LINK_RULES.shop })
    expect(shopOnly.dealer).toBeNull()
    expect(shopOnly.shop).not.toBeNull()
  })

  it.each(['hosts', 'dataSource', 'tagParam', 'clickEvent'])('a dealer rule with no or a non-text %s is off', (key) => {
    expect(dealerWith(key, undefined).dealer).toBeNull()
    expect(dealerWith(key, null).dealer).toBeNull()
    expect(dealerWith(key, 31).dealer).toBeNull()
  })

  it('a malformed dealer rule is off, never a failure', () => {
    expect(dealerWith('tagParam', '  ').dealer).toBeNull()
    expect(dealerWith('hosts', []).dealer).toBeNull()
    expect(dealerWith('hosts', ['dealer.example', 7]).dealer).toBeNull()
    expect(dealerWith('hosts', ['dealer.example:8080']).dealer).toBeNull()
    expect(dealerWith('hosts', ['']).dealer).toBeNull()
    expect(dealerWith('hosts', ['a..example']).dealer).toBeNull()
    expect(dealerWith('hosts', 'dealer.example').dealer).toBeNull()
    expect(feedFailures()).toEqual([])
  })

  it.each(['hosts', 'dataSource', 'clickUrl', 'productQuery'])('a shop rule with no or a non-text %s is off', (key) => {
    expect(shopWith(key, undefined).shop).toBeNull()
    expect(shopWith(key, null).shop).toBeNull()
    expect(shopWith(key, 35).shop).toBeNull()
  })

  it('a shop rule whose clickUrl is not an absolute http(s) URL is off; an empty productQuery is fine', () => {
    expect(shopWith('clickUrl', 'javascript:alert(1)').shop).toBeNull()
    expect(shopWith('clickUrl', '/click?url=').shop).toBeNull()
    expect(shopWith('clickUrl', 'https://').shop).toBeNull()
    expect(shopWith('clickUrl', ' HTTPS://Clicks.Example/c?url= ').shop?.clickUrl).toBe('HTTPS://Clicks.Example/c?url=')
    expect(shopWith('productQuery', '').shop?.productQuery).toBe('')
  })

  it('values are trimmed and hosts lower-cased', () => {
    const rules = sdk.parseLinkRules({ dealer: { ...EXAMPLE_LINK_RULES.dealer, hosts: [' Dealer.Example ', 'b.example'], dataSource: ' 31 ' } })
    expect(rules.dealer?.hosts).toEqual(['dealer.example', 'b.example'])
    expect(rules.dealer?.dataSource).toBe('31')
  })

  it('a rule matches its hosts and their subdomains, http(s), no port or user info', () => {
    const hosts = ['dealer.example', 'cars.example']
    expect(sdk.matchesHosts('https://dealer.example', hosts)).toBe(true)
    expect(sdk.matchesHosts('http://a.b.dealer.example/x', hosts)).toBe(true)
    expect(sdk.matchesHosts('HTTPS://WWW.DEALER.EXAMPLE?x=1', hosts)).toBe(true)
    expect(sdk.matchesHosts('https://cars.example#top', hosts)).toBe(true)
    expect(sdk.matchesHosts('https://dealer.example.evil.example/x', hosts)).toBe(false)
    expect(sdk.matchesHosts('https://notdealer.example/x', hosts)).toBe(false)
    expect(sdk.matchesHosts('https://dealer-other.example/car/1', hosts)).toBe(false)
    expect(sdk.matchesHosts('https://dealer.example:8080/x', hosts)).toBe(false)
    expect(sdk.matchesHosts('https://user@dealer.example/x', hosts)).toBe(false)
    expect(sdk.matchesHosts('ftp://dealer.example/x', hosts)).toBe(false)
    expect(sdk.matchesHosts('/relative', hosts)).toBe(false)
    // The dot in a host is a dot, not any character.
    expect(sdk.matchesHosts('https://dealerxexample/x', hosts)).toBe(false)
  })

  it('dataSourceOf reads a number or text id; none is empty', () => {
    expect(sdk.dataSourceOf(31)).toBe('31')
    expect(sdk.dataSourceOf('35')).toBe('35')
    expect(sdk.dataSourceOf(undefined)).toBe('')
    expect(sdk.dataSourceOf(null)).toBe('')
  })
})
