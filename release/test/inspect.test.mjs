// node --test release/test/inspect.test.mjs
import assert from 'node:assert/strict'
import test from 'node:test'
import { isExpected, leaks } from '../ios/inspect.mjs'

const device = 'ios-arm64/SellwildSDK.framework'
const simulator = 'ios-arm64_x86_64-simulator/SellwildSDK.framework'

test('a framework may hold what an app links and imports', () => {
  for (const file of [
    'Info.plist', `${device}/SellwildSDK`, `${device}/Info.plist`, `${device}/PrivacyInfo.xcprivacy`,
    `${device}/Headers/SellwildSDK-Swift.h`, `${device}/Modules/module.modulemap`,
    `${device}/Modules/SellwildSDK.swiftmodule/arm64-apple-ios.swiftinterface`,
    `${simulator}/Modules/SellwildSDK.swiftmodule/x86_64-apple-ios-simulator.swiftinterface`
  ]) assert.equal(isExpected('SellwildSDK', file), true, file)
  assert.equal(isExpected('OMSDK_Sellwild', 'ios-arm64/OMSDK_Sellwild.framework/_CodeSignature/CodeResources'), true)
})

test('anything else stops the build', () => {
  for (const file of [
    `${device}/SellwildConfig.swift`, `${device}/Modules/SellwildSDK.swiftmodule/arm64-apple-ios.swiftdoc`,
    `${device}/Modules/SellwildSDK.swiftmodule/arm64-apple-ios.private.swiftinterface`,
    `${device}/Modules/SellwildSDK.swiftmodule/arm64-apple-ios.package.swiftinterface`,
    `${device}/Modules/SellwildSDK.swiftmodule/arm64-apple-ios.abi.json`,
    `${device}/PrivateHeaders/Inner.h`, `${device}/Headers/notes.md`, `${device}/config.json`, `${device}/.DS_Store`,
    `${device}/_CodeSignature/CodeResources`, 'ios-arm64/dSYMs/SellwildSDK.framework.dSYM/Contents/Info.plist',
    'tvos-arm64/SellwildSDK.framework/SellwildSDK', 'ios-arm64/Other.framework/Other', 'README.md'
  ]) assert.equal(isExpected('SellwildSDK', file), false, file)
})

test('finds the build machine, source files and our own docs', () => {
  for (const line of [
    '/Users/runner/work/sellwild-sdk/x', 'at /private/var/folders/ab/T/x', '/tmp/build/a', '/Volumes/Data/x', '/home/me/x',
    '/Applications/Xcode_16.4.app/Contents', '/opt/homebrew/bin', 'x/DerivedData/Pods/y',
    '/src/Feed.swift', 'error in /a/b/Loader.mm', '/// See contracts/FAILURES.md section 9', 'per spec/FEED-PARITY.md', 'see AGENTS.md'
  ]) assert.deepEqual(leaks(`fine\n${line}\nfine`), [line])
})

test('leaves names, addresses and module paths alone', () => {
  const text = ['SellwildSDK/SellwildFeedView.swift', 'https://widget.sellwild.com/app/', '/openrtb2/auction', '@executable_path/Frameworks', '/System/Library/Frameworks/UIKit.framework', 'the spec / the release'].join('\n')
  assert.deepEqual(leaks(text), [])
})
