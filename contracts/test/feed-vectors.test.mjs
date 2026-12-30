// spec/feed-vectors.json is made by spec/gen-vectors.mjs, never by hand. The
// widget repo it runs is private, so CI checks what it can without it: the
// file's shape, and that the script's own drift check catches a changed output.

import test from 'node:test'
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import { drift, format, regenerate } from '../../spec/gen-vectors.mjs'
import { CONTRACTS_DIR } from '../scripts/lib/paths.mjs'

const FILE = path.join(CONTRACTS_DIR, '..', 'spec', 'feed-vectors.json')
const text = fs.readFileSync(FILE, 'utf8')
const vectors = JSON.parse(text)
const sections = Object.entries(vectors).filter(([, value]) => Array.isArray(value))

test('the file is laid out as the script writes it, one case a line', () => {
  assert.equal(format(vectors), text)
})

test('every section has cases, and every case has an output', () => {
  assert.ok(sections.length > 30)
  for (const [name, cases] of sections) {
    assert.ok(cases.length > 0, name)
    cases.forEach((c, i) => assert.ok(Object.hasOwn(c, 'out'), `${name}[${i}] has no out`))
  }
})

test('no two cases of a section have the same inputs', () => {
  for (const [name, cases] of sections) {
    const inputs = cases.map(({ out: _, ...input }) => JSON.stringify(input))
    assert.equal(new Set(inputs).size, inputs.length, name)
  }
})

test('a changed output, a changed url and a missing one are drift; the same file is none', () => {
  assert.deepEqual(drift(vectors, vectors), [])
  const changed = structuredClone(vectors)
  changed.fnv1a32[0].out += 1
  changed.urls.manifestUrl += 'x'
  delete changed.urls.carSliceLightUrl
  const lines = drift(changed, vectors)
  assert.equal(lines.length, 3)
  assert.match(lines.join('\n'), /fnv1a32\[0\]/)
  assert.match(lines.join('\n'), /urls\[manifestUrl\]/)
  assert.match(lines.join('\n'), /urls\[carSliceLightUrl\]: the file has undefined/)
})

test('a section the script does not know is refused, not passed over', async () => {
  await assert.rejects(regenerate({}, { source: '', newHelper: [{ in: 1 }] }), /no web function is known for section newHelper/)
})

test('outputs are made again from the inputs, and an output in the file is never an input', async () => {
  const seen = []
  const web = { core: { fnv1a32: (v) => { seen.push(v); return 7 } } }
  const out = await regenerate(web, { source: 'old', fnv1a32: [{ in: 'a', out: 1 }, { in: 'b' }] })
  assert.deepEqual(out.fnv1a32, [{ in: 'a', out: 7 }, { in: 'b', out: 7 }])
  assert.deepEqual(seen, ['a', 'b'])
})

test('the made-up link rules are the only ones in the file', () => {
  for (const name of ['dealerTaggedUrl', 'shopClickUrl', 'listingUrl']) {
    for (const c of vectors[name]) {
      assert.deepEqual(c.linkRules.dealer.hosts, ['dealer.example'], name)
      assert.deepEqual(c.linkRules.shop.hosts, ['shop.example'], name)
    }
  }
})
