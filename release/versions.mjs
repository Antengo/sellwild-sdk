// One version number is written in many files (RELEASING.md, Hard Rules). A
// release with one of them left behind installs, then loads an older part: npm
// can't take that back. So nothing is packed until they all agree.
import fs from 'node:fs'
import path from 'node:path'

const PLACES = [
  ['core/package.json', /^ {2}"version": "([^"]+)"/m],
  ['core/src/config.ts', /^export const SDK_VERSION = '([^']+)'/m],
  ['react-native/package.json', /^ {2}"version": "([^"]+)"/m],
  // What a React Native app installs next to the package.
  ['react-native/package.json', /"@sellwild\/sdk-core": "\^([^"]+)"/],
  ['react-native/android/build.gradle', /implementation "com\.sellwild:sdk:([^"]+)"/],
  ['android/build.gradle.kts', /^ *version = "([^"]+)"/m],
  ['android/src/main/kotlin/com/sellwild/sdk/SellwildSDK.kt', /const val SDK_VERSION = "([^"]+)"/],
  ['ios/Sources/SellwildSDK/SellwildRemoteConfig.swift', /static let sdkVersion = "([^"]+)"/],
  ['SellwildSDK.podspec', /^\s*s\.version\s*=\s*'([^']+)'/m]
]

/** The one version of this checkout. Throws with every place that says something else. */
export function releaseVersion (root, read = (file) => fs.readFileSync(path.join(root, file), 'utf8')) {
  const found = PLACES.map(([file, pattern]) => ({ file, version: read(file).match(pattern)?.[1] }))
  const version = found[0].version
  if (!version || found.some((f) => f.version !== version)) {
    throw new Error('the version is not the same everywhere:\n' +
      found.map((f) => `  ${f.version ?? 'not found'}  ${f.file}`).join('\n'))
  }
  return version
}
