// node --test release/test/versions.test.mjs
import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import { releaseVersion } from '../versions.mjs'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const read = (file) => fs.readFileSync(path.join(root, file), 'utf8')
const version = releaseVersion(root)
/** The checkout with one text changed in one file. */
const withChange = (file, from, to) => (f) => {
  if (f !== file) return read(f)
  const text = read(f)
  assert.ok(text.includes(from), `${file} has ${from}`)
  return text.replace(from, to)
}

test('this checkout has one version', () => {
  assert.match(version, /^\d+\.\d+\.\d+$/)
})

for (const [file, from, to] of [
  ['core/package.json', `"version": "${version}"`, '"version": "9.9.9"'],
  ['core/src/config.ts', `SDK_VERSION = '${version}'`, "SDK_VERSION = '9.9.9'"],
  ['react-native/package.json', `"version": "${version}"`, '"version": "9.9.9"'],
  ['react-native/package.json', `"@sellwild/sdk-core": "^${version}"`, '"@sellwild/sdk-core": "^9.9.9"'],
  ['react-native/package.json', `"@sellwild/sdk-core": "^${version}"`, '"@sellwild/sdk-core": "file:../core"'],
  ['react-native/android/build.gradle', `com.sellwild:sdk:${version}`, 'com.sellwild:sdk:9.9.9'],
  ['android/build.gradle.kts', `version = "${version}"`, 'version = "9.9.9"'],
  ['android/src/main/kotlin/com/sellwild/sdk/SellwildSDK.kt', `SDK_VERSION = "${version}"`, 'SDK_VERSION = "9.9.9"'],
  ['ios/Sources/SellwildSDK/SellwildRemoteConfig.swift', `sdkVersion = "${version}"`, 'sdkVersion = "9.9.9"'],
  ['SellwildSDK.podspec', `= '${version}'`, "= '9.9.9'"]
]) {
  test(`stops when only ${file} says ${to}`, () => {
    assert.throws(() => releaseVersion(root, withChange(file, from, to)), (e) =>
      e.message.includes('not the same everywhere') && e.message.includes(file) && /9\.9\.9|not found/.test(e.message))
  })
}
