// node --test release/test/android.test.mjs
import assert from 'node:assert/strict'
import test from 'node:test'
import { isExpected, keptIn, membersOf, problemsOf } from '../check/android.mjs'

const kept = ['com.sellwild.sdk.A']
const members = (...lines) => membersOf(['public final class com.sellwild.sdk.A {', ...lines.map((l) => `  ${l}`), '}'].join('\n'), kept)
const good = {
  files: ['AndroidManifest.xml', 'classes.jar'],
  ours: ['com.sellwild.sdk.A', 'com.sellwild.sdk.Secret', 'com.sellwild.sdk.HttpException'],
  theirs: ['com.sellwild.sdk.A', 'com.sellwild.sdk.b', 'com.sellwild.sdk.HttpException'],
  kept,
  before: members('public int size();'),
  after: members('public int size();'),
  texts: [['com.sellwild.sdk.A', 'SDK com.sellwild.sdk.a']],
}

test('a library with its public classes, and the rest renamed, is fine', () => {
  assert.deepEqual(problemsOf(good), [])
})

test('says what is wrong', () => {
  const say = (change) => problemsOf({ ...good, ...change })
  assert.deepEqual(say({ files: ['mapping.txt'] }), ['not a file apps need: mapping.txt'])
  assert.deepEqual(say({ theirs: [] }), ['gone from the library: com.sellwild.sdk.A'])
  assert.deepEqual(say({ kept: ['com.sellwild.sdk.A', 'com.sellwild.sdk.B'] }), ["the keep rules name a class we don't have: com.sellwild.sdk.B"])
  assert.deepEqual(say({ after: members('public long size();') }), ['its public members changed: com.sellwild.sdk.A'])
  assert.deepEqual(say({ theirs: good.ours }), ['its name is still readable: com.sellwild.sdk.Secret'])
  assert.deepEqual(say({ theirs: [...good.theirs, 'com.sellwild.sdk.B'] }), ["a Mac can't unzip two names that differ only in case: com.sellwild.sdk.B"])
  assert.deepEqual(say({ texts: [['com.sellwild.sdk.a', 'x SellwildFeedView.kt y']] }), ['our file name SellwildFeedView.kt in com.sellwild.sdk.a'])
})

test('the order of members does not matter, nor do internal ones', () => {
  assert.deepEqual(
    members('public int size();', 'public int a();', 'public void drop$sellwild_sdk_release();', 'public static int access$getX$p(com.sellwild.sdk.A);',
      'public com.sellwild.sdk.A(com.sellwild.sdk.Secret);').get('com.sellwild.sdk.A'),
    members('public int a();', 'public int size();').get('com.sellwild.sdk.A'))
})

test('reads the kept classes from the rules, nested ones too', () => {
  assert.deepEqual(keptIn('# -keep class com.sellwild.sdk.No {\n-keep class com.sellwild.sdk.A$B { public protected *; }\n-keep class kotlin.Metadata { *; }'), ['com.sellwild.sdk.A$B'])
})

test('R8 leaves its mapping at home', () => {
  assert.ok(isExpected('classes.jar'))
  for (const f of ['mapping.txt', 'classes/A.kt', 'configuration.txt']) assert.ok(!isExpected(f), f)
})
