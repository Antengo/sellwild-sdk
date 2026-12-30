// node --test release/test/assemble.test.mjs
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { FRAMEWORKS, localPackageSwift, packageSwift, podspec, readme, readSource } from '../assemble.mjs'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const read = (p) => fs.readFileSync(path.join(root, p), 'utf8')
const source = readSource(read('SellwildSDK.podspec'), read('Package.swift'))
const shas = Object.fromEntries(FRAMEWORKS.map((name, i) => [name, String(i).repeat(64)]))
const url = 'https://example.com/releases/9.9.9'
const template = read('release/public/Package.swift')

test('Package.swift: every framework has its own checksum and nothing is left to fill in', () => {
  const out = packageSwift(template, source, url, shas)
  for (const name of FRAMEWORKS) {
    assert.match(out, new RegExp(`${name}\\.xcframework\\.zip",\\s*checksum: "${shas[name]}"`))
  }
  assert.ok(out.includes(`let release = "${url}"`))
  assert.ok(out.includes(source.boltiveUrl) && out.includes(source.boltiveSha))
  assert.doesNotMatch(out, /__/)
})

test('Package.swift: stops when the Google Mobile Ads range differs from the source package', () => {
  assert.throws(() => packageSwift(template, { ...source, gma: '"13.0.0"..<"15.0.0"' }, url, shas), /Google Mobile Ads range/)
})

test('Package.swift: stops when a checksum is missing', () => {
  assert.throws(() => packageSwift(template.replace('__SHA_SellwildSDK__', '__SHA_Other__'), source, url, shas), /placeholder/)
})

test('Package.swift for the checks reads the frameworks on disk', () => {
  const out = localPackageSwift(packageSwift(template, source, url, shas))
  for (const name of FRAMEWORKS) assert.ok(out.includes(`path: "${name}.xcframework"`))
  assert.ok(!out.includes(url))
  assert.ok(out.includes(source.boltiveUrl))
})

test('podspec: the compiled framework instead of the sources, the rest unchanged', () => {
  const before = read('SellwildSDK.podspec')
  const out = podspec(before, url, shas.SellwildSDK)
  assert.doesNotMatch(out, /source_files|\.swift'/)
  assert.ok(out.includes("s.vendored_frameworks = 'SellwildSDK.xcframework'"))
  assert.ok(out.includes(`'${url}/SellwildSDK.xcframework.zip'`))
  assert.ok(out.includes(`${shas.SellwildSDK}  SellwildSDK.xcframework.zip`))
  const dependencies = (text) => text.match(/^\s*s\.dependency .*$/gm)
  assert.deepEqual(dependencies(out), dependencies(before))
  assert.ok(dependencies(out).length >= 4)
})

test('podspec: stops when there is no sources line to replace', () => {
  assert.throws(() => podspec('Pod::Spec.new { }', url, 'x'), /source_files/)
})

test('README: no folders or maintainer docs of this repo', () => {
  const out = readme(read('README.md'))
  assert.doesNotMatch(out, /Repository layout|RELEASING|DEPLOYMENT|ARCHITECTURE|\]\(\.\/(?!LICENSE)/)
  assert.match(out, /^## Install$/m)
  assert.match(out, /^## License$/m)
})

test('Android: the published library has no sources jar', () => {
  assert.doesNotMatch(read('android/build.gradle.kts'), /^\s*(withSourcesJar\(|.*sourcesJar)/m)
})
