#!/usr/bin/env node
// Makes spec/feed-vectors.json (FEED-PARITY.md section 11): the file holds each
// case's inputs, and this runs the web widget's own functions on them and
// writes the outputs.
//
//   node spec/gen-vectors.mjs --widget ../sellwild-widget            write
//   node spec/gen-vectors.mjs --widget ../sellwild-widget --check    fail on drift, write nothing
//   ... --ref <git ref>                                              default origin/master
//
// The widget repo is private: this file names no partner of it, and prints
// nothing of its link rules. The link cases use made-up rules, written over
// the web's own in a temporary copy before it is bundled.
//
// Needs core's dev packages (npm install in core/), for esbuild.

import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import { createRequire } from 'node:module'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const SPEC_DIR = path.dirname(fileURLToPath(import.meta.url))
const VECTORS = path.join(SPEC_DIR, 'feed-vectors.json')
const SOURCE = 'sellwild-widget origin/master, its own functions run by spec/gen-vectors.mjs (FEED-PARITY.md section 11)'

/** The web modules the cases run, by the name the checks below use. */
const MODULES = {
  core: 'src/failures/core',
  arm: 'src/utils/feedArm',
  slices: 'src/utils/slices',
  share: 'src/utils/slicesShare',
  flag: 'src/core/customizations/envFlag',
  state: 'src/core/utils/stateSlices',
  local: 'src/core/utils/localizedListings',
  mix: 'src/core/utils/localizedMix',
  urls: 'src/core/customizations/urls',
  house: 'src/ads/houseAdPlan',
}

/** The made-up link rules, in the shape of the web's own file. */
const RULES = {
  dealer: { hosts: ['dealer.example'], dataSource: '31', tagParam: 'tag', clickEvent: 'clickDealer' },
  shop: { hosts: ['shop.example'], dataSource: '35', clickUrl: 'https://clicks.example/click', program: '100001', defaultSite: '2000002' },
}

/** The one export of `module` whose name ends in `ending`: the public repo does not spell it. */
function exportEnding (module, ending) {
  const names = Object.keys(module).filter((name) => name.endsWith(ending))
  if (names.length !== 1) throw new Error(`the web's urls module has ${names.length} exports ending in ${ending}`)
  return module[names[0]]
}

/** The shop site in a case's rules. */
const ownSite = (rules) => /[?&]a=(\d+)/.exec(rules.shop.clickUrl)[1]

/** A theme whose every other setting is the app's own shop site (its key is not spelled here). */
const themeOf = (theme, rules) => new Proxy({ ...theme }, {
  get: (t, key) => (key in t ? t[key] : rules.shop.productQuery ? { siteId: ownSite(rules) } : undefined),
})

const listing = (id) => ({ id })
const fixed = (n) => () => n

/** The web's own path from slice files to one feed: startSlices and readSlices, with files from the case. */
async function joined (web, c) {
  const feed = 'https://cache.sellwild.com/listings-img-data-sm-examplepub'
  const files = new Map(c.slices.map((s) => [web.slices.sliceUrl(feed, s.id), { result: { rs: s.listings.map(listing), config: s.rv === undefined ? {} : { rv: s.rv } } }]))
  files.set(web.slices.manifestUrl(feed, 'examplepub'), { ...(c.rv === undefined ? {} : { rv: c.rv }), slices: c.slices.map((s) => s.id) })
  web.slices.resetSliceListings()
  // No reader id: the pick starts at a random slice, held at the case's first.
  const random = Math.random
  Math.random = () => 0
  let read
  try {
    const picked = web.slices.startSlices(feed, 'examplepub', null, (url) => Promise.resolve(files.get(url)), c.slices.length)
    read = await web.slices.readSlices(feed, 'examplepub', picked, () => 1000)
  } finally {
    Math.random = random
  }
  if (!('file' in read)) throw new Error(`the case misses: ${read.miss.reason}`)
  const { rs, config } = read.file.result
  return { ids: rs.map((l) => l.id), slices: rs.map((l) => web.slices.sliceOfListing(l)), tag: { swx: config.swx, swr: config.swr, swv: config.swv, swc: config.swc } }
}

/** A reply as the web's reader sees it, from a case's plain words. */
const reply = (c) => (c.answer === 'network'
  ? { kind: 'network', error: new TypeError('Failed to fetch') }
  : { kind: 'response', ok: c.answer < 400, status: c.answer, body: c.json ? { ok: true, value: {} } : { ok: false, error: new SyntaxError('bad') } })

/** What each section's case gives, run on the web's functions. A new section needs a line here and a check on every platform. */
const RUN = {
  fnv1a32: (w, c) => w.core.fnv1a32(c.in),
  hashKey: (w, c) => w.arm.hashKey(c.in),
  envFlag: (w, c) => w.flag.envFlag(c.in),
  sliceStart: (w, c) => w.state.sliceStart(c.count, c.readerId),
  sliceStartNoId: (w, c) => w.state.sliceStart(c.count, null, fixed(c.rng)),
  stepSlices: (w, c) => w.state.stepSlices(c.ids, c.start, c.step, c.n),
  rotationSlice: (w, c) => w.local.rotationSlice(c.slices, c.readerId, c.nowMs),
  everyNth: (w, c) => w.local.everyNth(c.in),
  manifestSliceIds: (w, c) => w.slices.manifestSliceIds(c.in),
  manifestSlices: (w, c) => w.state.manifestSlices(c.json, c.lane, c.state),
  sliceCountOf: (w, c) => w.slices.sliceCountOf(c.in),
  slicesShareOf: (w, c) => w.share.slicesShareOf(c.in),
  onSlicesSide: (w, c) => w.share.onSlicesSide(c.share, c.uid, c.random),
  joinSlices: joined,
  fallbackTag: (w, c) => {
    const { swx, swr, swv, swc } = w.slices.taggedFallback({ result: { rs: [], config: { rv: 'r1' } } }, c.code, c.reason).result.config
    return { swx, swr, swv, swc }
  },
  bigSlices: (w, c) => w.state.bigSlices(c.in),
  photoOnCdn: (w, c) => w.state.photosOnCdn([{ id: '1', photos: [{ url: c.in }] }])[0].photos[0].url,
  sliceReadCode: (w, c) => w.state.sliceReadOf(reply(c), c.stage).why ?? 'ok',
  localCarLanes: (w, c) => w.local.localCarLanes(c.in),
  localCarsIntegration: (w, c) => {
    const { lane, baseUrl, urlTemplate, frequency, slices } = w.local.localCarsIntegration(c.setting, fixed(c.rng))
    return { lane, baseUrl, urlTemplate, frequency, slices }
  },
  nextSlices: (w, c) => w.local.nextSlices(c.slice, c.slices, c.count),
  normState: (w, c) => w.local.normState(c.in) ?? null,
  feedTag: (w, c) => w.arm.feedTag(c.experiment, c.arm, c.rv),
  feedCode: (w, c) => w.arm.feedCode(c.in),
  insertEveryNth: (w, c) => w.mix.insertEveryNth(c.primary.map(listing), c.secondary.map(listing), c.everyN).map((l) => l.id),
  insertShuffled: (w, c) => w.mix.insertShuffled(c.primary.map(listing), c.secondary.map(listing), c.everyN, fixed(c.rng)).map((l) => l.id),
  titleKey: (w, c) => w.house.titleKey(c.in),
  carKind: (w, c) => w.house.carKind(c.in),
  pickExtraCar: (w, c) => {
    const page = { ids: new Set(c.page.ids), titles: new Set(c.page.titles), kinds: new Set(c.page.kinds), neighborKinds: new Set(c.page.neighborKinds) }
    const cars = c.cars.map((car) => ({ id: car.id, title: car.title, photos: car.photo ? [{ url: 'https://photos.example/1.webp' }] : [] }))
    return w.house.pickExtraCar(cars, page)?.id ?? null
  },
  dealerTaggedUrl: (w, c) => exportEnding(w.urls, 'TaggedUrl')(c.url, c.partnerCode),
  shopClickUrl: (w, c) => {
    const click = Object.entries(w.urls).filter(([name, value]) => name.endsWith('ClickUrl') && typeof value === 'function')
    if (click.length !== 1) throw new Error(`the web's urls module has ${click.length} click functions`)
    return click[0][1](c.url, ownSite(c.linkRules))
  },
  withWidgetUid: (w, c) => w.urls.withWidgetUid(c.url, c.uid),
  listingUrl: (w, c) => w.urls.listingUrl({ url: '', ...c.listing }, c.config, themeOf(c.theme, c.linkRules)).value,
}

function urls (w) {
  const feed = 'https://cache.sellwild.com/listings-img-data-sm-avif-examplepub'
  const lane = 'cars-examplepub'
  const id = 'cars-examplepub-tx-20261215-3'
  return {
    cacheBase: w.slices.cacheBase(feed),
    manifestUrl: w.slices.manifestUrl(feed, 'examplepub'),
    sliceUrlAvif: w.slices.sliceUrl(feed, 's-a1'),
    sliceUrlWebp: w.slices.sliceUrl('https://cache.sellwild.com/listings-img-data-sm-examplepub', 's-a1'),
    carManifestUrl: w.state.carManifestUrl(lane, 'TX'),
    carSliceUrl: w.state.carSliceUrl(lane, id),
    carSliceLightUrl: w.state.carSliceLightUrl(lane, id),
    carsFileId: w.local.localCarsFileId(lane, 'TX', 7),
    localFileId: w.local.localFileId('TX', 7),
  }
}

/** The widget's code at `ref`, copied to `dir` with the made-up link rules, bundled and loaded. */
async function loadWeb (widget, ref, dir) {
  const tar = execFileSync('git', ['-C', widget, 'archive', ref, 'src', 'package.json', 'tsconfig.json'], { maxBuffer: 1 << 28 })
  execFileSync('tar', ['-x', '-C', dir], { input: tar })
  fs.writeFileSync(path.join(dir, 'src/core/customizations/link-rules.json'), JSON.stringify(RULES))
  const entry = path.join(dir, 'vectors-entry.ts')
  fs.writeFileSync(entry, Object.entries(MODULES).map(([name, file]) => `export * as ${name} from './${file}'\n`).join(''))
  const { build } = createRequire(path.join(SPEC_DIR, '../core/package.json'))('esbuild')
  const outfile = path.join(dir, 'vectors.mjs')
  await build({ entryPoints: [entry], outfile, bundle: true, format: 'esm', platform: 'browser', target: 'es2022', logLevel: 'error', define: { 'process.env.NODE_ENV': '"test"' } })
  return import(pathToFileURL(outfile).href)
}

/** The vectors file with every output made again; the inputs and their order are kept. */
export async function regenerate (web, vectors) {
  const out = { source: SOURCE }
  for (const [name, cases] of Object.entries(vectors)) {
    if (name === 'source') continue
    if (name === 'urls') {
      out.urls = urls(web)
      continue
    }
    if (!Object.hasOwn(RUN, name)) throw new Error(`no web function is known for section ${name}`)
    out[name] = []
    for (const c of cases) {
      const { out: _, ...input } = c
      out[name].push({ ...input, out: (await RUN[name](web, input)) ?? null })
    }
  }
  return out
}

/** The cases whose output is not the web's, as short text. */
export function drift (have, want) {
  const lines = []
  for (const name of Object.keys(want)) {
    if (name === 'source') continue
    const pairs = name === 'urls' ? Object.keys(want.urls).map((k) => [k, have.urls?.[k], want.urls[k]]) : want[name].map((c, i) => [i, have[name][i].out, c.out])
    for (const [at, a, b] of pairs) if (JSON.stringify(a) !== JSON.stringify(b)) lines.push(`${name}[${at}]: the file has ${JSON.stringify(a)}, the web gives ${JSON.stringify(b)}`)
  }
  return lines
}

/** The file's text: one case a line, so a diff shows the cases that changed. */
export function format (vectors) {
  const sections = Object.entries(vectors).map(([name, value]) => {
    if (!Array.isArray(value)) return `  ${JSON.stringify(name)}: ${JSON.stringify(value, null, 2).replace(/\n/g, '\n  ')}`
    return `  ${JSON.stringify(name)}: [\n${value.map((c) => `    ${JSON.stringify(c)}`).join(',\n')}\n  ]`
  })
  return `{\n${sections.join(',\n')}\n}\n`
}

async function main (argv) {
  const value = (flag, fallback) => (argv.includes(flag) ? argv[argv.indexOf(flag) + 1] : fallback)
  const widget = path.resolve(value('--widget', path.join(SPEC_DIR, '../../sellwild-widget')))
  const ref = value('--ref', 'origin/master')
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'feed-vectors-'))
  try {
    const have = JSON.parse(fs.readFileSync(VECTORS, 'utf8'))
    const want = await regenerate(await loadWeb(widget, ref, dir), have)
    if (argv.includes('--check')) {
      const lines = drift(have, want)
      if (lines.length) {
        process.stderr.write(`${lines.join('\n')}\n${lines.length} outputs differ from the web\n`)
        return 1
      }
      process.stdout.write('the vectors match the web\n')
      return 0
    }
    fs.writeFileSync(VECTORS, format(want))
    process.stdout.write(`wrote ${Object.values(want).reduce((n, v) => n + (Array.isArray(v) ? v.length : 0), 0)} cases\n`)
    return 0
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) process.exitCode = await main(process.argv.slice(2))
