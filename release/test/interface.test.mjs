// node --test release/test/interface.test.mjs
import assert from 'node:assert/strict'
import test from 'node:test'
import { plainNames } from '../ios/interface.mjs'

const plain = (text) => plainNames(text, 'SellwildSDK')

test('our types lose the module name, others keep theirs', () => {
  assert.equal(
    plain('public init(config: SellwildSDK.SellwildConfig, size: [SellwildSDK.AdSize], url: Foundation.URL?)'),
    'public init(config: SellwildConfig, size: [AdSize], url: Foundation.URL?)')
})

test('the type named as the module keeps its own name', () => {
  assert.equal(plain('extension SellwildSDK.SellwildSDK {'), 'extension SellwildSDK {')
  assert.equal(plain('let a: SellwildSDK.SellwildSDK.Option'), 'let a: SellwildSDK.Option')
})

test('imports, flags and longer names are untouched', () => {
  for (const line of ['@_exported import SellwildSDK', '// swift-module-flags: -module-name SellwildSDK', 'x: MySellwildSDK.Thing', 'x: SellwildPrebidSDK.AdUnit', 'x: Swift::Int']) {
    assert.equal(plain(line), line)
  }
})

test('names in backticks lose the module name too', () => {
  assert.equal(plain('let a: `SellwildSDK`.AdSize'), 'let a: AdSize')
  assert.equal(plain('let a: SellwildSDK.`default`'), 'let a: `default`')
})

test('text in strings is not changed', () => {
  const line = '@available(*, deprecated, message: "Use \\"SellwildSDK.configure\\", then SellwildSDK.shared")'
  assert.equal(plain(`${line} public func a(b: SellwildSDK.AdSize = "SellwildSDK.x")`), `${line} public func a(b: AdSize = "SellwildSDK.x")`)
  const block = 'let a = """\nSellwildSDK.one "SellwildSDK.two\n"""\nlet b: SellwildSDK.AdSize'
  assert.equal(plain(block), block.replace('b: SellwildSDK.', 'b: '))
})

test('stops when a nested type has the name of a top-level one', () => {
  const clash = 'public struct Options {\n}\npublic class SellwildFeedView {\n  public enum Options {\n  }\n}'
  assert.throws(() => plain(clash), /Options is a top-level type and a nested one/)
  assert.doesNotThrow(() => plain(clash.replace('public struct Options', 'public struct Other')))
})
