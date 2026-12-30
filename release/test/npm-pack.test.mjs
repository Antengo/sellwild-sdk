// node --test release/test/npm-pack.test.mjs
// Packs both packages for real, installs them in an empty app next to a stub
// React Native, and compares them with the source they were made from.
import assert from 'node:assert/strict'
import { execFileSync, spawnSync } from 'node:child_process'
import fs from 'node:fs'
import { createRequire } from 'node:module'
import os from 'node:os'
import path from 'node:path'
import test, { after, before } from 'node:test'
import { fileURLToPath } from 'node:url'
import { pack } from '../npm-pack.mjs'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..')
const tmp = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'sellwild-npm-pack-'))
const out = path.join(tmp, 'packages')
const app = path.join(tmp, 'app')
const packages = ['core', 'react-native']
const listed = {}

before(async () => {
  await pack(out)
  const modules = path.join(app, 'node_modules')
  for (const pkg of packages) {
    const json = execFileSync('npm', ['pack', '--json', '--pack-destination', tmp], { cwd: path.join(out, pkg), encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })
    const [{ filename, files }] = JSON.parse(json)
    listed[pkg] = files.map((f) => f.path)
    const { name } = JSON.parse(fs.readFileSync(path.join(out, pkg, 'package.json'), 'utf8'))
    fs.mkdirSync(path.join(modules, name), { recursive: true })
    execFileSync('tar', ['-xzf', path.join(tmp, filename), '--strip-components', '1', '-C', path.join(modules, name)])
  }
  for (const [name, code] of Object.entries({
    react: 'module.exports = { createElement () {}, memo: (c) => c, forwardRef: (c) => c, createContext: () => ({}), Component: class {}, PureComponent: class {} }',
    'react-native': `module.exports = {
      Platform: { OS: 'ios', select: (o) => o.ios }, NativeModules: {}, StyleSheet: { create: (s) => s },
      UIManager: { getViewManagerConfig: () => null }, requireNativeComponent: (n) => n,
      NativeEventEmitter: class { addListener () { return { remove () {} } } }, AppState: { addEventListener () { return { remove () {} } } }
    }`
  })) {
    fs.mkdirSync(path.join(modules, name), { recursive: true })
    fs.writeFileSync(path.join(modules, name, 'index.js'), code)
  }
})
after(() => fs.rmSync(tmp, { recursive: true, force: true }))

for (const pkg of packages) {
  test(`${pkg}: no JavaScript source, maps, tests or repo-only files`, () => {
    for (const file of listed[pkg]) {
      assert.ok(!/(^|\/)(src\/.*\.tsx?|test|node_modules)(\/|$)|\.map$|tsconfig/.test(file), file)
      if (/\.tsx?$/.test(file)) assert.match(file, /\.d\.ts$/)
    }
    assert.deepEqual(listed[pkg].filter((f) => f.endsWith('.js')), ['dist/index.js'])
    const code = fs.readFileSync(path.join(out, pkg, 'dist/index.js'), 'utf8')
    assert.doesNotMatch(code, /sourceMappingURL|contracts\/FAILURES\.md|\/\*\*/)
    assert.ok(code.split('\n').length < 60, 'the code is minified')
  })

  test(`${pkg}: package.json keeps what an app needs`, () => {
    const from = JSON.parse(fs.readFileSync(path.join(root, pkg, 'package.json'), 'utf8'))
    const to = JSON.parse(fs.readFileSync(path.join(out, pkg, 'package.json'), 'utf8'))
    for (const key of ['name', 'version', 'dependencies', 'peerDependencies']) assert.deepEqual(to[key], from[key], key)
    assert.equal(to.scripts, undefined)
    assert.equal(to.devDependencies, undefined)
    assert.equal(to.private, undefined)
    for (const key of ['main', 'types']) assert.ok(listed[pkg].includes(to[key]), key)
  })
}

test('react-native: every bridge file the app compiles is in the package', () => {
  const bridge = execFileSync('git', ['ls-files', 'react-native/ios', 'react-native/android/src/main', 'react-native/android/build.gradle', 'react-native/SellwildSDK-RN.podspec'], { cwd: root, encoding: 'utf8' })
    .trim().split('\n').map((f) => f.replace('react-native/', ''))
  assert.ok(bridge.length > 10)
  assert.deepEqual(bridge.filter((f) => !listed['react-native'].includes(f)), [])
})

test('core: exports what the source exports', async () => {
  const require = createRequire(path.join(app, 'index.js'))
  const { build } = createRequire(path.join(root, 'core/package.json'))('esbuild')
  const plain = path.join(tmp, 'source.cjs')
  await build({ entryPoints: [path.join(root, 'core/src/index.ts')], bundle: true, packages: 'external', format: 'cjs', outfile: plain })
  const names = Object.keys(require(plain)).sort()
  assert.ok(names.length > 50)
  assert.deepEqual(Object.keys(require('@sellwild/sdk-core')).sort(), names)
})

test('react-native: loads on the published core and has every public name', () => {
  const require = createRequire(path.join(app, 'index.js'))
  const sdk = require('@sellwild/react-native-sdk')
  const types = fs.readFileSync(path.join(root, 'react-native/src/index.ts'), 'utf8')
  const names = [...types.matchAll(/export \{([^}]*)\}/g)].flatMap((m) => m[1].replace(/\/\/.*$/gm, '').split(',')).map((n) => n.trim().split(/\s+as\s+/).pop()).filter(Boolean)
  assert.ok(names.includes('SellwildFeed') && names.length > 8)
  assert.deepEqual(names.filter((n) => sdk[n] === undefined), [])
  // One copy of core: what React Native re-exports is the app's own core.
  assert.equal(sdk.buildConfig, require('@sellwild/sdk-core').buildConfig)
})

test('the types compile in an app', () => {
  fs.writeFileSync(path.join(app, 'app.ts'), `
    import { configure, buildConfig, type SellwildConfig, type SellwildFeedProps } from '@sellwild/react-native-sdk'
    import type { SellwildListing } from '@sellwild/sdk-core'
    const props: Partial<SellwildFeedProps> = {}
    export async function run (): Promise<SellwildConfig> { void props; return (await configure('a', 'b')) ?? buildConfig({ partnerCode: 'a' }) }
    export const title = (l: SellwildListing): string => l.title
    // @ts-expect-error a wrong type is still an error, so the types are real
    export const wrong: number = buildConfig({ partnerCode: 'a' }).partnerCode
  `)
  const types = path.join(root, 'react-native/node_modules')
  fs.writeFileSync(path.join(app, 'tsconfig.json'), JSON.stringify({
    compilerOptions: {
      strict: true, noEmit: true, skipLibCheck: false, module: 'esnext', moduleResolution: 'bundler', target: 'es2020', lib: ['es2020'], jsx: 'react', types: [],
      paths: { react: [path.join(types, '@types/react')], 'react-native': [path.join(types, '@types/react-native')] }
    },
    files: ['app.ts']
  }))
  const tsgo = path.join(root, 'react-native/node_modules/.bin/tsgo')
  const { stdout } = spawnSync(tsgo, ['-p', app], { encoding: 'utf8' })
  assert.equal(stdout, '')
})

test('only files in git go out', () => {
  const git = (pkg) => execFileSync('git', ['ls-files'], { cwd: path.join(root, pkg), encoding: 'utf8' }).split('\n')
  for (const pkg of packages) {
    const others = listed[pkg].filter((f) => !f.startsWith('dist/') && !['package.json', 'LICENSE'].includes(f))
    assert.ok(others.includes('README.md'))
    assert.deepEqual(others.filter((f) => !git(pkg).includes(f)), [])
  }
})

test('core: Node can import every name from a module', () => {
  const names = Object.keys(createRequire(path.join(app, 'index.js'))('@sellwild/sdk-core'))
  fs.writeFileSync(path.join(app, 'app.mjs'), `import { ${names.join(', ')} } from '@sellwild/sdk-core'\nconsole.log(typeof buildConfig)`)
  assert.equal(execFileSync(process.execPath, [path.join(app, 'app.mjs')], { encoding: 'utf8' }), 'function\n')
})

test('neither package can be published from its source folder', () => {
  for (const pkg of packages) {
    const { scripts, private: isPrivate } = JSON.parse(fs.readFileSync(path.join(root, pkg, 'package.json'), 'utf8'))
    assert.equal(isPrivate, true)
    assert.equal(scripts.prepublishOnly, 'node ../release/refuse-publish.mjs')
  }
  assert.throws(() => execFileSync(process.execPath, [path.join(root, 'release/refuse-publish.mjs')], { stdio: 'pipe' }))
})
