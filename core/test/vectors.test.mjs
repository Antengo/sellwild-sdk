// Every case of spec/feed-vectors.json (made by running the web widget's own
// functions) through core. A new section in the file fails the coverage test
// until it has a check here.

import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'

const sdk = createRequire(import.meta.url)('../dist/index.js')
const vectors = JSON.parse(readFileSync(new URL('../../spec/feed-vectors.json', import.meta.url), 'utf8'))

const checks = {
  fnv1a32: (c) => assert.equal(sdk.fnv1a32(c.in), c.out),
  hashKey: (c) => assert.equal(sdk.hashKey(c.in), c.out),
  sliceStart: (c) => assert.equal(sdk.sliceStart(c.count, c.readerId, () => { throw new Error('rng with an id') }), c.out),
  stepSlices: (c) => assert.deepEqual(sdk.stepSlices(c.ids, c.start, c.step, c.n), c.out),
  rotationSlice: (c) => assert.equal(sdk.rotationSlice(c.slices, c.readerId, c.nowMs), c.out),
  everyNth: (c) => assert.equal(sdk.everyNth(c.in), c.out),
  manifestSliceIds: (c) => assert.deepEqual(sdk.manifestSliceIds(c.in), c.out),
  manifestSlices: (c) => assert.deepEqual(sdk.manifestSlices(c.json, c.lane, c.state), c.out),
  sliceCountOf: (c) => assert.equal(sdk.sliceCountOf(c.in), c.out),
  localCarLanes: (c) => assert.deepEqual(sdk.localCarLanes(c.in), c.out),
  normState: (c) => assert.equal(sdk.normState(c.in) ?? null, c.out),
  feedTag: (c) => assert.equal(sdk.feedTag(c.experiment, c.arm, c.rv), c.out),
  feedCode: (c) => assert.equal(sdk.feedCode(c.in), c.out),
  lotlinxTaggedUrl: (c) => assert.equal(sdk.dealerTaggedUrl(c.url, c.partnerCode), c.out),
  tradedoublerClickUrl: (c) => assert.equal(sdk.trackerClickUrl(c.url, c.site), c.out),
  withWidgetUid: (c) => assert.equal(sdk.withWidgetUid(c.url, c.uid), c.out),
  listingUrl: (c) => {
    const r = sdk.listingUrl(c.listing, c.config, c.theme.partnerCode, c.theme.bhTag, undefined)
    assert.equal(r.url, c.out)
  },
  insertEveryNth: (c) => assert.deepEqual(sdk.insertEveryNth(c.primary, c.secondary, c.everyN, (s) => s), c.out),
  localCarsIntegration: (c) => assert.deepEqual(sdk.localCarsIntegration(c.setting, () => c.rng), c.out),
  sliceStartNoId: (c) => assert.equal(sdk.sliceStart(c.count, null, () => c.rng), c.out),
}

/** The urls section is one object: the pub and lane read back from the web's own URLs. */
function checkUrls (u) {
  const pub = u.manifestUrl.slice(u.manifestUrl.lastIndexOf('/') + 1).replace(/\.json$/, '')
  const lane = u.carManifestUrl.split('/vehicles/')[1].split('/')[0]
  const avifFeed = `https://cache.sellwild.com/listings-img-data-sm-avif-${pub}`
  const webpFeed = `https://cache.sellwild.com/listings-img-data-sm-${pub}`
  assert.equal(sdk.cacheBase(avifFeed), u.cacheBase)
  assert.equal(sdk.manifestUrl(avifFeed, pub), u.manifestUrl)
  assert.equal(sdk.sliceUrl(avifFeed, 's-a1'), u.sliceUrlAvif)
  assert.equal(sdk.sliceUrl(webpFeed, 's-a1'), u.sliceUrlWebp)
  assert.equal(sdk.carManifestUrl(lane, 'TX'), u.carManifestUrl)
  const sliceId = u.carSliceUrl.slice(u.carSliceUrl.lastIndexOf('/') + 1).replace(/\.json$/, '')
  assert.equal(sdk.carSliceUrl(lane, sliceId), u.carSliceUrl)
  assert.equal(sdk.localCarsFileId(lane, 'TX', 7), u.carsFileId)
  assert.equal(sdk.localFileId('TX', 7), u.localFileId)
}

test('every vector section has a check', () => {
  const sections = Object.keys(vectors).filter((k) => k !== 'source')
  const missing = sections.filter((k) => !(k in checks) && k !== 'urls')
  assert.deepEqual(missing, [])
})

test('urls', () => checkUrls(vectors.urls))

for (const [name, check] of Object.entries(checks)) {
  test(`vectors: ${name}`, () => {
    const cases = vectors[name]
    assert.ok(Array.isArray(cases) && cases.length > 0, `no cases for ${name}`)
    cases.forEach((c, i) => {
      try {
        check(c)
      } catch (error) {
        error.message = `${name}[${i}] ${JSON.stringify(c)}: ${error.message}`
        throw error
      }
    })
  })
}
