// Every case of spec/feed-vectors.json (made by running the web widget's own
// functions) through core. A new section in the file fails the coverage test
// until it has a check here.

import { describe, expect, it } from 'vitest'
import * as sdk from '../src'
import type { FeedArmTag, FetchResult, LocalCarLane, SellwildListing, SliceMissReason } from '../src'

type Case = Record<string, unknown>

// Loaded as JSON by vite at test time, as test/support/contracts.ts does.
const vectors = Object.values(import.meta.glob<Record<string, unknown>>('../../spec/feed-vectors.json', { eager: true, import: 'default' }))[0]

const str = (v: unknown) => v as string
const num = (v: unknown) => v as number
const strs = (v: unknown) => v as string[]
const noRng = () => {
  throw new Error('rng with an id')
}

/** The `linkRules` a link case was made under (spec 5); every link case carries them. */
function rulesOf (c: Case): sdk.LinkRules {
  expect(c.linkRules, 'a link case carries its linkRules').toBeTypeOf('object')
  return sdk.parseLinkRules(c.linkRules)
}

const checks: Record<string, (c: Case) => void> = {
  fnv1a32: (c) => expect(sdk.fnv1a32(str(c.in))).toBe(c.out),
  hashKey: (c) => expect(sdk.hashKey(str(c.in))).toBe(c.out),
  sliceStart: (c) => expect(sdk.sliceStart(num(c.count), str(c.readerId), noRng)).toBe(c.out),
  stepSlices: (c) => expect(sdk.stepSlices(strs(c.ids), num(c.start), num(c.step), num(c.n))).toEqual(c.out),
  rotationSlice: (c) => expect(sdk.rotationSlice(num(c.slices), str(c.readerId), num(c.nowMs))).toBe(c.out),
  everyNth: (c) => expect(sdk.everyNth(num(c.in))).toBe(c.out),
  manifestSliceIds: (c) => expect(sdk.manifestSliceIds(c.in)).toEqual(c.out),
  manifestSlices: (c) => expect(sdk.manifestSlices(c.json, str(c.lane), str(c.state))).toEqual(c.out),
  sliceCountOf: (c) => expect(sdk.sliceCountOf(c.in)).toBe(c.out),
  localCarLanes: (c) => expect(sdk.localCarLanes(c.in)).toEqual(c.out as LocalCarLane[]),
  normState: (c) => expect(sdk.normState(c.in) ?? null).toBe(c.out),
  feedTag: (c) => expect(sdk.feedTag(str(c.experiment), str(c.arm), str(c.rv))).toBe(c.out),
  feedCode: (c) => expect(sdk.feedCode(str(c.in))).toBe(c.out),
  dealerTaggedUrl: (c) => {
    const dealer = rulesOf(c).dealer
    expect(dealer, 'a dealerTaggedUrl case carries a dealer rule').not.toBeNull()
    expect(sdk.dealerTaggedUrl(str(c.url), str(c.partnerCode), (dealer as sdk.DealerLinkRule).tagParam)).toBe(c.out)
  },
  shopClickUrl: (c) => {
    const shop = rulesOf(c).shop
    expect(shop, 'a shopClickUrl case carries a shop rule').not.toBeNull()
    expect(sdk.shopClickUrl(str(c.url), (shop as sdk.ShopLinkRule).clickUrl)).toBe(c.out)
  },
  withWidgetUid: (c) => expect(sdk.withWidgetUid(str(c.url), c.uid as string | null)).toBe(c.out),
  listingUrl: (c) => {
    const theme = c.theme as { partnerCode: string, bhTag?: string }
    const r = sdk.listingUrl(c.listing as sdk.ListingLinkInput, c.config as Partial<FeedArmTag>, theme.partnerCode, theme.bhTag, rulesOf(c))
    expect(r.url).toBe(c.out)
  },
  insertEveryNth: (c) => expect(sdk.insertEveryNth(strs(c.primary), strs(c.secondary), num(c.everyN), (s) => s)).toEqual(c.out),
  localCarsIntegration: (c) => expect(sdk.localCarsIntegration(c.setting, () => num(c.rng))).toEqual(c.out),
  sliceStartNoId: (c) => expect(sdk.sliceStart(num(c.count), null, () => num(c.rng))).toBe(c.out),
  envFlag: (c) => expect(sdk.envFlag(c.in)).toBe(c.out),
  slicesShareOf: (c) => expect(sdk.slicesShareOf(c.in)).toBe(c.out),
  onSlicesSide: (c) => expect(sdk.onSlicesSide(c.share, c.uid as string | null, num(c.random))).toBe(c.out),
  joinSlices: (c) => {
    const files = (c.slices as Array<{ id: string, listings: string[], rv?: string }>).map(({ id, listings, rv }) => ({
      id,
      listings: listings.map((l) => ({ id: l }) as unknown as SellwildListing),
      rv: rv ?? null,
    }))
    const joined = sdk.joinSlices(files, 'rv' in c ? { rv: c.rv } : {}, 'examplepub')
    const out = c.out as { ids: string[], slices: string[], tag: FeedArmTag }
    expect(joined.listings.map((l) => l.id)).toEqual(out.ids)
    expect(out.ids.map((id) => joined.sliceOf.get(id))).toEqual(out.slices)
    expect(joined.tag).toEqual(out.tag)
  },
  fallbackTag: (c) => expect(sdk.fallbackTag(str(c.code), c.reason as SliceMissReason)).toEqual(c.out),
  bigSlices: (c) => expect(sdk.bigSlices(c.in)).toBe(c.out),
  photoOnCdn: (c) => expect(sdk.photoOnCdn(str(c.in))).toBe(c.out),
  sliceReadCode: (c) => {
    const answer: FetchResult = c.answer === 'network' ? { kind: 'network' }
      : c.answer === 200 ? { kind: 'body', text: c.json ? '{}' : '<html>', headers: {} }
        : { kind: 'http', status: num(c.answer) }
    const read = sdk.sliceReadOf(answer, c.stage as 'm' | 's')
    expect(read.ok ? 'ok' : read.why).toBe(c.out)
  },
  nextSlices: (c) => expect(sdk.nextSlices(c.slice as number | null, num(c.slices), num(c.count))).toEqual(c.out),
  insertShuffled: (c) => expect(sdk.insertShuffled(strs(c.primary), strs(c.secondary), num(c.everyN), () => num(c.rng), (s) => s)).toEqual(c.out),
  titleKey: (c) => expect(sdk.titleKey(c.in)).toBe(c.out),
  carKind: (c) => expect(sdk.carKind(c.in)).toBe(c.out),
  pickExtraCar: (c) => {
    const cars = (c.cars as Array<{ id: string, title: string, photo: boolean }>)
      .map(({ id, title, photo }) => ({ id, title, photos: photo ? [{ url: `https://img.example/${id}.jpg` }] : [] }) as unknown as SellwildListing)
    const page = c.page as Record<'ids' | 'titles' | 'kinds' | 'neighborKinds', string[]>
    const shown = { ids: new Set(page.ids), titles: new Set(page.titles), kinds: new Set(page.kinds), neighborKinds: new Set(page.neighborKinds) }
    expect(sdk.pickExtraCar(cars, shown)?.id ?? null).toBe(c.out)
  },
}

/** The urls section is one object: the pub and lane read back from the web's own URLs. */
function checkUrls (u: Record<string, string>) {
  const pub = u.manifestUrl.slice(u.manifestUrl.lastIndexOf('/') + 1).replace(/\.json$/, '')
  const lane = u.carManifestUrl.split('/vehicles/')[1].split('/')[0]
  const avifFeed = `https://cache.sellwild.com/listings-img-data-sm-avif-${pub}`
  const webpFeed = `https://cache.sellwild.com/listings-img-data-sm-${pub}`
  expect(sdk.cacheBase(avifFeed)).toBe(u.cacheBase)
  expect(sdk.manifestUrl(avifFeed, pub)).toBe(u.manifestUrl)
  expect(sdk.sliceUrl(avifFeed, 's-a1')).toBe(u.sliceUrlAvif)
  expect(sdk.sliceUrl(webpFeed, 's-a1')).toBe(u.sliceUrlWebp)
  expect(sdk.carManifestUrl(lane, 'TX')).toBe(u.carManifestUrl)
  const sliceId = u.carSliceUrl.slice(u.carSliceUrl.lastIndexOf('/') + 1).replace(/\.json$/, '')
  expect(sdk.carSliceUrl(lane, sliceId)).toBe(u.carSliceUrl)
  expect(sdk.carSliceLightUrl(lane, sliceId)).toBe(u.carSliceLightUrl)
  expect(sdk.localCarsFileId(lane, 'TX', 7)).toBe(u.carsFileId)
  expect(sdk.localFileId('TX', 7)).toBe(u.localFileId)
}

/** The sections of a vectors file that have no check here. */
function uncheckedSections (file: Record<string, unknown>): string[] {
  return Object.keys(file).filter((k) => k !== 'source' && k !== 'urls' && !(k in checks))
}

describe('feed vectors', () => {
  it('every vector section has a check', () => {
    expect(uncheckedSections(vectors)).toEqual([])
  })

  it('a section with no check is caught', () => {
    expect(uncheckedSections({ ...vectors, newHelper: [{ in: 1, out: 1 }] })).toEqual(['newHelper'])
  })

  it('urls', () => checkUrls(vectors.urls as Record<string, string>))

  for (const [name, check] of Object.entries(checks)) {
    it(`vectors: ${name}`, () => {
      const cases = vectors[name] as Case[]
      expect(Array.isArray(cases) && cases.length > 0, `no cases for ${name}`).toBe(true)
      cases.forEach((c, i) => {
        try {
          check(c)
        } catch (error) {
          ;(error as Error).message = `${name}[${i}] ${JSON.stringify(c)}: ${(error as Error).message}`
          throw error
        }
      })
    })
  }
})
