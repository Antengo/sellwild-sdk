// node --test release/test/public-enums.test.mjs
//
// An app that installs the compiled SDK gets a warning, and in Swift 6 an
// error, when it switches over one of our enums without `@unknown default`,
// unless the enum is @frozen. From source it never did. So the ones an app
// may switch over are frozen, and a new enum has to choose.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const sources = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../ios/Sources/SellwildSDK')
/** Lists that get longer with every release, and that apps only pass in. */
const GROWS = ['SellwildFailureCode', 'SellwildFailureComponent', 'SellwildFailureSeverity']

test('every public enum with cases is frozen, or known to grow', () => {
  const found = { frozen: [], open: [] }
  for (const file of fs.readdirSync(sources, { recursive: true }).filter((f) => f.endsWith('.swift'))) {
    const text = fs.readFileSync(path.join(sources, file), 'utf8')
    for (const [, frozen, name, body] of text.matchAll(/^(@frozen )?public (?:indirect )?enum (\w+)[^\n]*\{\n([\s\S]*?)^\}/gm)) {
      if (/^ {4}case /m.test(body)) found[frozen ? 'frozen' : 'open'].push(name)
    }
  }
  assert.deepEqual(found.open.sort(), GROWS)
  assert.deepEqual(found.frozen.sort(), ['AdSize', 'SellwildAdError', 'SellwildAdStack', 'SellwildColorMode', 'SellwildError'])
})
