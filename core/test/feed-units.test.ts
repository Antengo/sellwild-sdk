// The feed's pure helpers at their edges (spec/FEED-PARITY.md): hashing over
// UTF-8, the URL helpers against the WHATWG URL they copy, local files and
// house-ad cars, the exposure counts and the viewable rule.

import { afterEach, describe, expect, it, vi } from 'vitest'
import type { FeedLoad, FetchResult, SellwildListing } from '../src'
import { scalarText } from '../src/feed/text'
import { FEED, UID, config, eventList, exampleRules, feedFailures, feedFile, scriptedFetcher, sdk, testStorage } from './support/feed'

const listing = (fields: Record<string, unknown>) => fields as unknown as SellwildListing

// ── Hashing ──────────────────────────────────────────────────────────────────

/** FNV-1a 32 over TextEncoder's bytes: what the web hashes. */
function fnvOfUtf8 (s: string): number {
  let h = 0x811c9dc5
  for (const b of new TextEncoder().encode(s)) {
    h ^= b
    h = Math.imul(h, 0x01000193) >>> 0
  }
  return h >>> 0
}

describe('fnv1a32 over UTF-8', () => {
  it.each([
    ['ascii', 'reader-1'],
    ['two-byte', 'café ñ'],
    ['three-byte', '€ 漢字'],
    ['four-byte (a surrogate pair)', 'car 🚗'],
    ['a lone high surrogate', 'a\ud800b'],
    ['a lone high surrogate at the end', 'ab\ud800'],
    ['a lone low surrogate', 'a\udc00b'],
    ['a high surrogate before a non-surrogate', '\ud83dX'],
  ])('%s hashes as TextEncoder writes it', (_name, s) => {
    expect(sdk.fnv1a32(s)).toBe(fnvOfUtf8(s))
  })

  it('hashes anything that is not text as the empty string', () => {
    expect(sdk.fnv1a32(42)).toBe(fnvOfUtf8(''))
  })

  it('baseDigits reads a bad base as 16 and a bad value as 0', () => {
    expect(sdk.baseDigits(255, 1, 0)).toBe('ff')
    expect(sdk.baseDigits(255, 37, 4)).toBe('00ff')
    expect(sdk.baseDigits(-5, 10, 3)).toBe('000')
    expect(sdk.baseDigits(Number.NaN, 10, 0)).toBe('0')
  })
})

// ── URL helpers against WHATWG URL ───────────────────────────────────────────

const whatwgSet = (url: string, key: string, value: string) => {
  const u = new URL(url)
  u.searchParams.set(key, value)
  return u.href
}

describe('setSearchParam and removeSearchParams match WHATWG URL', () => {
  const urls = [
    'https://a.example/p?x=%E2%82%AC&y=%F0%9F%98%80',
    'https://a.example/p?bad=%C3&lone=%FF&cont=%80',
    'https://a.example/p?over=%E0%80%80&surr=%ED%A0%80&big=%F4%90%80%80&short=%F0%9F',
    'https://a.example/p?plus=a+b&raw=€&emoji=🚗&half=%4&end=%',
    'https://a.example/p?flag&=v&k=',
    'https://user@Host.Example/p?a=1#frag',
    'https://a.example?x=1',
    'http://a.example/p?c2=%C2%A9&e0=%E0%A0%80&f0=%F0%90%80%80&f4=%F4%8F%BF%BF',
    'https://a.example/p?e0=%E0%80&ed=%ED%A0&f0=%F0%80&f4=%F4%90&end=%E2%82',
    'https://a.example/p?c2x=%C2x&e2x=%E2%82x&f0x=%F0%9F%98x&c0=%C0%80&f5=%F5%80',
  ]
  for (const url of urls) {
    it(`set: ${url}`, () => {
      expect(sdk.setSearchParam(url, 'tag', 'v é\ud800')).toBe(whatwgSet(url, 'tag', 'v é\ud800'))
      expect(sdk.setSearchParam(url, 'x', '1')).toBe(whatwgSet(url, 'x', '1'))
    })
  }

  it('set: a high surrogate before a plain letter, in the URL and in the value', () => {
    const url = 'https://a.example/p?k=\ud83dX'
    expect(sdk.setSearchParam(url, 'v', '\ud83dY')).toBe(whatwgSet(url, 'v', '\ud83dY'))
  })

  it('remove: drops the matching params as URLSearchParams.delete does', () => {
    const url = 'https://a.example/p?utm_a=1&k=%E2%82%AC&utm_b=2#f'
    const u = new URL(url)
    u.searchParams.delete('utm_a')
    u.searchParams.delete('utm_b')
    expect(sdk.removeSearchParams(url, (k) => k.startsWith('utm_'))).toBe(u.href)
    expect(sdk.removeSearchParams('https://a.example/p', () => true)).toBe('https://a.example/p')
    expect(sdk.removeSearchParams('/relative?a=1', () => true)).toBeNull()
  })

  it('set: a URL with no host is not read as absolute; another scheme gets the pair appended', () => {
    expect(sdk.setSearchParam('http:///x', 'tag', 'v')).toBe('http:///x?tag=v')
    expect(sdk.setSearchParam('mailto:a@b.example', 'tag', 'v w')).toBe('mailto:a@b.example?tag=v+w')
    expect(sdk.setSearchParam('app:x?y=1#top', 'tag', 'v')).toBe('app:x?y=1&tag=v#top')
  })
})

describe('links', () => {
  it('dealerTaggedUrl: no code or a code that is not plain text leaves the link', () => {
    expect(sdk.dealerTaggedUrl('https://www.dealer.example/?a=1', null, 'tag')).toBe('https://www.dealer.example/?a=1')
    expect(sdk.dealerTaggedUrl('https://www.dealer.example/?a=1', 'two words', 'tag')).toBe('https://www.dealer.example/?a=1')
    expect(sdk.dealerTaggedUrl('dealer:/x', 'examplepub', 'tag')).toBe('dealer:/x?tag=examplepub')
    expect(sdk.dealerTaggedUrl('/rel', 'examplepub', 'tag')).toBe('/rel')
  })

  it('dealerTaggedUrl: the code goes in the rule\'s tagParam', () => {
    expect(sdk.dealerTaggedUrl('https://dealer.example/?ref=old&a=1', 'ExamplePub', 'ref')).toBe('https://dealer.example/?ref=examplepub&a=1')
  })

  it('shopClickUrl keeps a link it cannot read as it is', () => {
    expect(sdk.shopClickUrl('/p/6?utm_a=1', 'https://clicks.example/c?url=')).toBe(`https://clicks.example/c?url=${encodeURIComponent('/p/6?utm_a=1')}`)
  })

  it('armQuery: no tag reads as base, control and no rv', () => {
    expect(sdk.armQuery(null)).toBe(`&sw=${sdk.feedTag('base', 'control', '')}`)
    expect(sdk.armQuery({ swx: 'slices', swr: 's-a1', swv: 7 as unknown as string })).toBe(`&sw=${sdk.feedTag('slices', 's-a1', '')}`)
  })

  it('listingUrl: a dealer listing with a remote_url elsewhere opens it as it is', () => {
    expect(sdk.listingUrl({ id: 1, dataSourceId: 31, remote_url: 'https://cars.example/car' }, null, 'examplepub', null, exampleRules()).url).toBe('https://cars.example/car')
    expect(sdk.listingUrl({ id: 2, url: null, dataSourceId: 35 }, null, 'examplepub', null, exampleRules()).url).toMatch(/^https:\/\/sellwild\.com\/product\/2\?p=examplepub&utm_source=examplepub&sw=[0-9a-z]{6}$/)
  })

  it('listingUrl: with no rules, dealer and shop links open as given, and so does a data source 31 remote_url', () => {
    expect(sdk.listingUrl({ id: 1, url: 'https://www.dealer.example/?a=1' }, null, 'examplepub').url).toBe('https://www.dealer.example/?a=1')
    expect(sdk.listingUrl({ id: 2, url: 'https://shop.example/p?utm_a=1' }, null, 'examplepub').url).toBe('https://shop.example/p?utm_a=1')
    expect(sdk.listingUrl({ id: 3, dataSourceId: '31', remote_url: 'https://dealer.example/car' }, null, 'examplepub', 'bh-20').url).toBe('https://dealer.example/car')
    expect(sdk.listingUrl({ id: 8, dataSourceId: '7', remote_url: 'https://dealer.example/car' }, null, 'examplepub').url).toMatch(/^https:\/\/sellwild\.com\/product\/8\?/)
    expect(sdk.listingUrl({ id: 9, dataSourceId: '31', remote_url: 'javascript:alert(1)' }, null, 'examplepub')).toMatchObject({
      url: expect.stringMatching(/^https:\/\/sellwild\.com\/product\/9\?/) as string,
      failures: [{ code: 'listings.item_url.invalid' }],
    })
    expect(sdk.listingUrl({ id: 4, dataSourceId: '35' }, null, 'examplepub').url).toMatch(/^https:\/\/sellwild\.com\/product\/4\?p=examplepub&utm_source=examplepub&sw=[0-9a-z]{6}$/)
  })

  it('listingUrl: with rules, the rules decide: only the dealer rule\'s data source opens its remote_url', () => {
    const car = { id: 3, dataSourceId: '31', remote_url: 'https://dealer.example/car' }
    const { dealer, shop } = exampleRules()
    // No dealer rule: as before there were rules, a shop rule or not.
    expect(sdk.listingUrl(car, null, 'examplepub', null, { dealer: null, shop }).url).toBe('https://dealer.example/car')
    expect(sdk.listingUrl(car, null, 'examplepub', null, { dealer: { ...dealer!, dataSource: '40' }, shop: null }).url).toMatch(/^https:\/\/sellwild\.com\/product\/3\?/)
  })

  it('listingUrl: a relative link has no page to be read against: refused like one that is not http(s), tagged or not', () => {
    for (const url of ['/item/8', 'item/8', '//cdn.example/item/8', '?id=8', '#8', 'https:/item/8', 'https:item/8', 'http://', 'https:///item/8', 'www.example.com/item/8']) {
      for (const bhTag of [undefined, 'bh-1']) {
        const r = sdk.listingUrl({ id: 8, url }, null, 'examplepub', bhTag, exampleRules())
        expect(r.url, url).toMatch(/^https:\/\/sellwild\.com\/product\/8\?p=examplepub&/)
        expect(r.failures.map((f) => f.code), url).toEqual(['listings.item_url.invalid'])
      }
    }
    expect(sdk.listingUrl({ id: 9, dataSourceId: '31', remote_url: '/car/9' }, null, 'examplepub')).toMatchObject({
      url: expect.stringMatching(/^https:\/\/sellwild\.com\/product\/9\?/) as string,
      failures: [{ code: 'listings.item_url.invalid' }],
    })
  })

  it('isWebLink: absolute http(s) only, read as a URL parser reads it', () => {
    for (const url of ['https://a.example/x', ' HTTP://a.example', 'ht\ttps://a.example/x', 'https://user@a.example:8080/x']) expect(sdk.isWebLink(url), url).toBe(true)
    for (const url of ['', ' ', '/x', 'x', '//a.example/x', 'javascript:alert(1)', 'java\tscript:x', 'mailto:a@b.example', 'https:', 'https://', 'https://?x', 'https://#x', 'app://a.example']) expect(sdk.isWebLink(url), url).toBe(false)
  })

  it('listingUrl: a shop data source product page gets the product query; a dealer listing with no remote_url opens its product page', () => {
    expect(sdk.listingUrl({ id: 5, dataSourceId: 35 }, null, 'examplepub', null, exampleRules('&tda=9')).url).toMatch(/&sw=[0-9a-z]{6}&tda=9$/)
    expect(sdk.listingUrl({ id: 6, dataSourceId: '31', remote_url: '' }, null, 'examplepub', null, exampleRules()).url).toMatch(/^https:\/\/sellwild\.com\/product\/6\?/)
    expect(sdk.listingUrl({ id: 6, dataSourceId: '31' }, null, 'examplepub', null, exampleRules()).url).toMatch(/^https:\/\/sellwild\.com\/product\/6\?/)
    expect(sdk.listingUrl({ id: 7, remote_url: 'https://dealer.example/car' }, null, 'examplepub', null, exampleRules()).url).toMatch(/^https:\/\/sellwild\.com\/product\/7\?/)
  })

  it('withWidgetUid replaces an old sw_wuid and keeps the fragment', () => {
    expect(sdk.withWidgetUid('https://sellwild.com/product/1?a=1&sw_wuid=old&&b=2#top', UID)).toBe(`https://sellwild.com/product/1?a=1&b=2&sw_wuid=${UID}#top`)
    expect(sdk.withWidgetUid('https://shop.example/x', UID)).toBe('https://shop.example/x')
    expect(sdk.withWidgetUid('https://sellwild.com/x', null)).toBe('https://sellwild.com/x')
  })
})

// ── Local files ──────────────────────────────────────────────────────────────

describe('local files', () => {
  const sports = { baseUrl: 'https://cache.example', urlTemplate: 'sports-img-data-sm-{state}.json', frequency: 10, forceState: undefined, source: undefined }
  const other = { ...sports, urlTemplate: 'other-{state}.json' }

  it('localCarsPercent: true is 10, numbers and numeric text count, anything else is off', () => {
    expect(sdk.localCarsPercent(true)).toBe(10)
    expect(sdk.localCarsPercent('true')).toBe(10)
    expect(sdk.localCarsPercent('25')).toBe(25)
    expect(sdk.localCarsPercent(250)).toBe(100)
    expect(sdk.localCarsPercent('lots')).toBe(0)
    expect(sdk.localCarsPercent(Number.NaN)).toBe(0)
    expect(sdk.localCarsPercent({})).toBe(0)
    expect(sdk.localCarLanes([null, 'x', { lane: 'a-b', percent: 60 }, { lane: 'a-b', percent: 60 }])).toEqual([{ lane: 'a-b', percent: 100 }])
  })

  it('URLs and ids are null for a lane, state or id they cannot hold', () => {
    expect(sdk.carManifestUrl('Bad Lane', 'TX')).toBeNull()
    expect(sdk.carManifestUrl('cars', 'Texas')).toBeNull()
    expect(sdk.carSliceUrl('cars', 'Bad Id')).toBeNull()
    expect(sdk.sportsManifestUrl(other, 'TX')).toBeNull()
    expect(sdk.sportsManifestUrl(sports, 'T')).toBeNull()
    expect(sdk.sportsManifestUrl(sports, 'TX')).toBe('https://cache.example/sports-slices/states/tx.json')
    expect(sdk.sportsSliceUrl(other, 'sports-tx-1')).toBeNull()
    expect(sdk.sportsSliceUrl(sports, 'Bad Id')).toBeNull()
    expect(sdk.localFileId('t x')).toBeNull()
    expect(sdk.localCarsFileId('cars', 't x', 1)).toBeNull()
    expect(sdk.localCarsFileId('Bad Lane', 'tx', 1)).toBeNull()
    expect(sdk.localCarsFileId('a'.repeat(25), 'tx-'.padEnd(40, 'x'), 1)).toBeNull()
  })

  it('manifestSlices reads only this version, lane and state, with at least one slice id', () => {
    const good = { v: 1, lane: 'cars', state: 'TX', slices: ['a-1', 'a-1', 'Bad', 7, 'b-2'] }
    expect(sdk.manifestSlices(good, 'cars', 'tx')).toEqual(['a-1', 'b-2'])
    expect(sdk.manifestSlices(null, 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices([good], 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices({ ...good, v: 2 }, 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices({ ...good, lane: 'other' }, 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices({ ...good, state: 7 }, 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices({ ...good, state: 'or' }, 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices({ ...good, slices: 'a-1' }, 'cars', 'tx')).toBeNull()
    expect(sdk.manifestSlices({ ...good, slices: ['Bad'] }, 'cars', 'tx')).toBeNull()
  })

  it('sliceListings keeps objects from result.rs; none is null', () => {
    expect(sdk.sliceListings({ result: { rs: [{ id: 1 }, null, 'x'] } })).toEqual([{ id: 1 }])
    expect(sdk.sliceListings({ result: { rs: [null] } })).toBeNull()
    expect(sdk.sliceListings({ result: 'x' })).toBeNull()
    expect(sdk.sliceListings(null)).toBeNull()
  })

  it('rotationSlice and nextSlices', () => {
    expect(sdk.rotationSlice(1, UID, 0)).toBeNull()
    expect(sdk.rotationSlice(10, null, 0, () => 0.55)).toBe(6)
    expect(sdk.rotationSlice(10, '  ', 3_600_000, () => 0)).toBe(2)
    expect(sdk.nextSlices(null, 10, 2)).toEqual([])
    expect(sdk.nextSlices(3, 1, 2)).toEqual([])
    expect(sdk.nextSlices(0, 10, 2)).toEqual([])
    expect(sdk.nextSlices(11, 10, 2)).toEqual([])
    expect(sdk.nextSlices(10, 10, 2)).toEqual([1, 2])
    expect(sdk.nextSlices(1, 2, 5)).toEqual([2])
  })

  it('insertEveryNth and shuffle', () => {
    expect(sdk.insertEveryNth(['1'], ['a'], 0)).toEqual(['1'])
    expect(sdk.insertEveryNth([], ['a'], 2)).toEqual([])
    expect(sdk.insertEveryNth([listing({ id: 1 }), listing({ title: 'no id' })], [listing({ title: 'no id' }), listing({ id: 2 })], 2).map((l) => l.id)).toEqual([1, 2, undefined])
    expect(sdk.shuffle([1, 2, 3], () => 0.99)).toEqual([1, 2, 3])
    expect(sdk.shuffle([1, 2, 3])).toHaveLength(3)
    expect(sdk.insertShuffled(['1', '2'], ['a'], 2, () => 0, (s) => s)).toEqual(['1', 'a', '2'])
  })

  it('sliceReadOf names a slice read by stage and outcome', () => {
    expect(sdk.sliceReadOf({ kind: 'http', status: 403 }, 's')).toEqual({ ok: false, why: 's404' })
    expect(sdk.sliceReadOf({ kind: 'http', status: 502 }, 's')).toEqual({ ok: false, why: 's5xx', broken: 'http', status: 502 })
  })
})

// ── House-ad cars ────────────────────────────────────────────────────────────

describe('house-ad cars', () => {
  it('titleKey and carKind', () => {
    expect(sdk.titleKey('2019 Ford F-150!')).toBe('2019fordf150')
    expect(sdk.titleKey(null)).toBe('')
    expect(sdk.carKind('2019 Ford F-150 XLT')).toBe('ford f-150')
    expect(sdk.carKind('Ford Ranger 2019')).toBe('ford ranger')
    expect(sdk.carKind(undefined)).toBe('')
  })

  const car = (id: string, title: string, photo = true) => listing({ id, title, photos: photo ? [{ url: `https://img.example/${id}.jpg` }] : [] })
  const page = (o: { ids?: string[], titles?: string[], kinds?: string[], neighborKinds?: string[] }) => ({
    ids: new Set(o.ids ?? []),
    titles: new Set(o.titles ?? []),
    kinds: new Set(o.kinds ?? []),
    neighborKinds: new Set(o.neighborKinds ?? []),
  })

  it('pickExtraCar: a car of a kind no card shows; else one unlike the cards beside the slot; never one on the feed or without a photo', () => {
    const cars = [
      car('a', '2020 Ford Ranger', false),
      car('b', '2020 Ford Ranger'),
      car('c', '2021 Honda Civic'),
      car('d', '2022 Toyota Camry'),
      car('e', '2023 Tesla Model 3'),
      listing({ title: '2018 Kia Soul', photos: [{ url: 'https://img.example/k.jpg' }] }),
    ]
    expect(sdk.pickExtraCar(cars, page({ ids: ['b'], kinds: ['honda civic', 'toyota camry', 'tesla model'] }))?.title).toBe('2018 Kia Soul')
    expect(sdk.pickExtraCar(cars, page({ titles: ['2021hondacivic'], kinds: ['ford ranger', 'toyota camry', 'tesla model', 'kia soul'], neighborKinds: ['ford ranger', 'toyota camry'] }))?.id).toBe('e')
    expect(sdk.pickExtraCar(cars, page({ kinds: ['ford ranger', 'honda civic', 'toyota camry', 'tesla model', 'kia soul'], neighborKinds: ['ford ranger', 'honda civic', 'toyota camry', 'tesla model', 'kia soul'] }))).toBeNull()
    expect(sdk.pickExtraCar([listing({ id: 'x', title: 'Van' })], page({}))).toBeNull()
  })
})

// ── Events and exposure ──────────────────────────────────────────────────────

describe('events', () => {
  it('clickEvent: none without an id; no tag leaves the arm keys out', () => {
    expect(sdk.clickEvent({}, 'slug', 'examplepub', null)).toBeNull()
    expect(sdk.clickEvent({ id: 5 }, '', 'examplepub', null)).toEqual({
      event: 'click',
      label: '5',
      attributes: { target: 'listing', widgetType: 'app', code: 'examplepub', version: sdk.SDK_VERSION, release: sdk.SDK_VERSION },
    })
  })

  it('clickEvent: the dealer rule\'s event for a listing of its data source only', () => {
    const dealer = exampleRules().dealer
    expect(sdk.clickEvent({ id: 5, dataSourceId: 31 }, '', 'examplepub', null, dealer)?.event).toBe('clickDealer')
    expect(sdk.clickEvent({ id: 5, dataSourceId: '35' }, '', 'examplepub', null, dealer)?.event).toBe('click')
    expect(sdk.clickEvent({ id: 5 }, '', 'examplepub', null, dealer)?.event).toBe('click')
    expect(sdk.clickEvent({ id: 5, dataSourceId: 31 }, '', 'examplepub', null, null)?.event).toBe('click')
  })

  it('exposure: a click or a view of a file not yet noted as drawn counts: it was on screen', () => {
    const e = new sdk.FeedExposure(null, FEED)
    e.noteLocalClick('cars', 'f0', true)
    e.noteLocalDrawn('cars', 'f0')
    e.noteLocalSeen('local', 'g0', '7')
    expect(e.attributes()).toEqual({ pf_cf: 'f0', pf_cs: '0', pf_ck: '1', pf_co: '1', pf_lf: 'g0', pf_ls: '1', pf_lk: '0', pf_lo: '0' })
  })

  it('exposure: a file past the 5 of a kind has no counts', () => {
    const e = new sdk.FeedExposure(null, FEED)
    for (let i = 0; i < 6; i++) e.noteLocalClick('cars', `f${i}`, false)
    expect(e.attributes()).toEqual({ pf_cf: 'f0', pf_cs: '0', pf_ck: '1', pf_co: '0', pf_cx: 'f1:0:1:0,f2:0:1:0,f3:0:1:0,f4:0:1:0' })
  })

  it('exposure: pf_ids are the listings seen, in order, once each: ids of 1 to 20 digits, at most 40', () => {
    const e = new sdk.FeedExposure(null, FEED)
    expect(e.attributes()).toEqual({})
    for (const id of ['7', 'car-1', '', '12345678901234567890', '123456789012345678901', ' 9', '-3', '1.5', '7', '٣', '3']) e.noteListingSeen(id)
    expect(e.attributes().pf_ids).toBe('7,12345678901234567890,3')
    for (let i = 100; i < 200; i++) e.noteListingSeen(String(i))
    const ids = e.attributes().pf_ids.split(',')
    expect(ids).toHaveLength(40)
    expect(ids.slice(0, 5)).toEqual(['7', '12345678901234567890', '3', '100', '101'])
  })

  it('exposure: on-site local clicks count as not off-site; a file drawn twice is one file', () => {
    const e = new sdk.FeedExposure({ swx: 'base', swr: 'control', swv: '', swc: '' }, 'https://cache.example/')
    e.noteLocalDrawn('cars', 'f0')
    e.noteLocalDrawn('cars', 'f0')
    e.noteLocalClick('cars', 'f0', false)
    e.noteLocalDrawn('cars', 'f1')
    e.noteFeedSeen()
    e.noteFeedClick(false)
    expect(e.attributes()).toEqual({ pf_fx: 'base', pf_fr: 'control', pf_fk: '1', pf_fo: '0', pf_cf: 'f0', pf_cs: '0', pf_ck: '1', pf_co: '0' })
  })

  it('feedViewEvent is null with nothing to send', () => {
    expect(sdk.feedViewEvent(new sdk.FeedExposure(null, FEED), 'examplepub')).toBeNull()
  })

  it('feedCode names a feed by its URL', () => {
    expect(sdk.feedCode('https://cache.example/')).toBe('')
    expect(sdk.feedCode('https://cache.example/listings-img-data-sm')).toBe('_main')
    expect(sdk.feedCode('https://cache.example/a/My Feed.json?x=1')).toBe('My-Feed')
  })

  it('scalarText: text and numbers as they are, booleans as words, anything else empty', () => {
    expect(scalarText('a')).toBe('a')
    expect(scalarText(7)).toBe('7')
    expect(scalarText(true)).toBe('true')
    expect(scalarText(false)).toBe('false')
    expect(scalarText({})).toBe('')
  })
})

// ── Viewable, steps, the session's edges ─────────────────────────────────────

describe('viewable and steps', () => {
  it('a tracker with no wait makes a card viewable on its first report', () => {
    const v = new sdk.ViewabilityTracker(0.5, 0)
    expect(v.report('a', 1, 0)).toBe(true)
  })

  it('a slice picked twice keeps its first key', async () => {
    const storage = testStorage()
    const steps = new sdk.SliceSteps(storage)
    await steps.pickSlices('k1', ['s-a1'], UID, 1, () => 0)
    await steps.pickSlices('k2', ['s-a1'], UID, 1, () => 0)
    await steps.noteSeen('s-a1')
    expect([...storage.items.keys()]).toEqual(['_sw_slice_step:k1'])
  })
})

function fakeLoad (fields: Partial<FeedLoad> = {}): FeedLoad {
  return {
    listings: [],
    mixed: Promise.resolve(null),
    config: {},
    widgetCacheVersionId: '0',
    feedUrl: FEED,
    tag: { swx: 'base', swr: 'control', swv: '', swc: '' },
    sliceReads: {},
    hasCarLanes: false,
    state: null,
    moreCars: null,
    localTagOf: () => null,
    sliceOf: () => null,
    stepFileOf: () => null,
    ...fields,
  }
}

describe('session edges', () => {
  it('a load with an unset slice read, cards with no id, no slug and no reader id', () => {
    const sink = eventList()
    const s = new sdk.FeedSession({
      load: fakeLoad({ listings: [listing({ title: 'no id' }), listing({ id: 1 })], sliceReads: { cars: undefined, local: 'm404' } }),
      config: config({}, { slug: undefined }),
      steps: new sdk.SliceSteps(null),
      sink,
      linkUid: null,
    })
    s.cardDrawn(listing({ title: 'no id' }))
    s.cardDrawn(listing({ title: 'no id' }))
    expect(sink.events).toEqual([])
    expect(s.reportVisibility(listing({ id: 1 }), 0, 0)).toBe(false)
    expect(s.urlFor(null as unknown as string)).toBe('https://sellwild.com/product/')
    s.tap(listing({ id: 1 }))
    expect(sink.named('click')[0].attributes?.widgetName).toBeUndefined()
    s.finish()
    expect(sink.named('feedView')[0].attributes).toEqual({ code: 'examplepub', release: sdk.SDK_VERSION, pf_lr: 'm404' })
  })

  it('a viewable card with no id counts for the feed, and adds nothing to pf_ids', () => {
    const sink = eventList()
    const s = new sdk.FeedSession({ load: fakeLoad({ listings: [listing({ title: 'no id' })] }), config: config(), steps: new sdk.SliceSteps(null), sink, linkUid: null })
    s.cardViewable(listing({ title: 'no id' }))
    s.finish()
    const attributes = sink.named('feedView')[0].attributes || {}
    expect(attributes.pf_fx).toBe('base')
    expect('pf_ids' in attributes).toBe(false)
  })
})

it('feed failures from these helpers are checked where they happen', () => {
  expect(feedFailures()).toEqual([])
})

describe('more edges', () => {
  it('parseFeedFile: listings of a JSON body, null for one that is not JSON', () => {
    expect(sdk.parseFeedFile('{"result":{"rs":[{"id":1}]}}')?.listings).toEqual([{ id: 1 }])
    expect(sdk.parseFeedFile('not json')).toBeNull()
  })

  it('feedPartnerCode: none is empty', () => {
    expect(sdk.feedPartnerCode({ partnerCode: undefined as unknown as string })).toBe('')
  })

  it('listingIdOf: not an object has no id', () => {
    expect(sdk.listingIdOf(null)).toBeNull()
    expect(sdk.listingIdOf({ id: true })).toBeNull()
  })

  it('a tap URL for a card that is neither a listing nor an id is the bare product page', () => {
    const s = new sdk.FeedSession({ load: fakeLoad(), config: config(), steps: new sdk.SliceSteps(null), sink: eventList(), linkUid: null })
    expect(s.urlFor(7 as unknown as string)).toBe('https://sellwild.com/product/')
  })

  it('a session with no remote config resolves links with no own tracker site', () => {
    const s = new sdk.FeedSession({ load: fakeLoad({ listings: [listing({ id: 3 })] }), config: config({}, { remote: undefined }), steps: new sdk.SliceSteps(null), sink: eventList(), linkUid: null })
    expect(s.urlFor('3')).toMatch(/^https:\/\/sellwild\.com\/product\/3\?p=examplepub&/)
  })

  it('a loader with no delay, no remote and a state it cannot read falls back to the numbered car file', async () => {
    // A body with no headers at all.
    const fetcher = scriptedFetcher({ [FEED]: { kind: 'body', text: JSON.stringify(feedFile([1])) } as FetchResult })
    const loader = new sdk.FeedLoader({ fetcher, steps: new sdk.SliceSteps(null), readerId: null })
    const cars = { source: undefined, baseUrl: 'https://cache.example/', urlTemplate: 'cars-{state}.json', frequency: 10, forceState: undefined, lane: 'examplecars', slices: 1, percent: 10 }
    expect(await loader.carSide(cars, 'T1').first()).toEqual({ list: null, arm: null })
    expect(fetcher.calls).toEqual([])
    const r = await loader.load({ ...config(), remote: undefined })
    expect(r.ok && r.load.listings.map((l) => l.id)).toEqual(['1'])
  })
})

describe('loadSellwildFeed defaults', () => {
  afterEach(() => { vi.unstubAllGlobals() })

  it('with no fetcher or storage it uses fetch and the shared memory store', async () => {
    const fetchMock = vi.fn(() => Promise.resolve(new Response(JSON.stringify(feedFile([4])))))
    vi.stubGlobal('fetch', fetchMock)
    const sink = eventList()
    const r = await sdk.loadSellwildFeed(config(), { sink, rng: () => 0, now: () => 0, delay: () => Promise.resolve() })
    expect(r.ok && r.listings.map((l) => l.id)).toEqual(['4'])
    expect(fetchMock).toHaveBeenCalledTimes(1)
  })
})
