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
