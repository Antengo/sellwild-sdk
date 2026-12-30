// Makes the npm packages to publish: one minified file per package with its
// type declarations, and no TypeScript source, comments or source maps in the
// code. React Native's bridge files (Swift, Objective-C, Kotlin) stay as
// source, because the app that installs them compiles them.
//
// The repo's own package.json files keep pointing at source, which the samples
// and tests use. So publish the folder this writes, never core/ or react-native/.
//
// Usage: node release/npm-pack.mjs <new or empty output dir>
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import { createRequire } from 'node:module'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { releaseVersion } from './versions.mjs'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')

/** The published package.json: the repo's, without what only the repo uses. */
export function publishedManifest (manifest, files) {
  const { scripts, devDependencies, files: _files, private: _private, ...rest } = manifest
  return { ...rest, main: 'dist/index.js', types: 'dist/index.d.ts', files, publishConfig: { access: 'public' } }
}

const fromCore = createRequire(path.join(root, 'core/package.json'))

async function bundle (pkg, out) {
  const { build } = fromCore('esbuild')
  await build({
    entryPoints: [path.join(root, pkg, 'src/index.ts')],
    outfile: path.join(out, 'dist/index.js'),
    bundle: true,
    // Everything a host app installs stays an import: one copy of each.
    packages: 'external',
    format: 'cjs',
    // Names the exports for Node's own `import { … }`, which can't see into
    // minified CommonJS. An app's test runner and server code import this way.
    platform: 'node',
    target: 'es2017',
    jsx: 'transform',
    minify: true,
    // logFailure sends error class names, and React shows component names.
    keepNames: true,
    legalComments: 'none',
    sourcemap: false,
    // React Native's tsconfig points core at its source; keep it an import.
    tsconfigRaw: '{}',
    logLevel: 'warning'
  })
}

/** The declarations whose comments a partner reads: the views and hooks, and core's settings. */
const documented = (pkg, file) => pkg === 'react-native' || file === 'types.d.ts'

/** Every other comment is a note to us, such as a pointer to a doc of this repo. */
function dropComments (pkg, dir) {
  const ts = fromCore('typescript')
  const printer = ts.createPrinter({ removeComments: true })
  for (const name of fs.readdirSync(dir, { recursive: true })) {
    if (!name.endsWith('.d.ts') || documented(pkg, name)) continue
    const file = path.join(dir, name)
    const source = ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true)
    fs.writeFileSync(file, printer.printFile(source))
  }
}

function declarations (pkg, out, paths) {
  const config = path.join(out, 'tsconfig.json')
  fs.writeFileSync(config, JSON.stringify({
    extends: path.join(root, pkg, 'tsconfig.json'),
    compilerOptions: {
      declaration: true,
      emitDeclarationOnly: true,
      noEmit: false,
      stripInternal: true,
      rootDir: path.join(root, pkg, 'src'),
      outDir: path.join(out, 'dist'),
      typeRoots: [path.join(root, pkg, 'node_modules/@types')],
      ...(paths ? { paths } : {})
    },
    include: [path.join(root, pkg, 'src')]
  }))
  execFileSync(path.join(root, pkg, 'node_modules/.bin/tsc'), ['-p', config], { stdio: 'inherit' })
  fs.unlinkSync(config)
  dropComments(pkg, path.join(out, 'dist'))
}

/** Only files in git: a local build or a note in the folder must not go out. */
const tracked = (dir, paths) => execFileSync('git', ['ls-files', '-z', '--', ...paths], { cwd: dir, encoding: 'utf8' })
  .split('\0').filter(Boolean)

export async function pack (to) {
  releaseVersion(root)
  fs.mkdirSync(to, { recursive: true })
  if (fs.readdirSync(to).length) throw new Error(`${to} is not empty; give a new folder`)
  const native = ['android/build.gradle', 'android/src/main', 'ios', 'SellwildSDK-RN.podspec']
  for (const [pkg, extra] of [['core', []], ['react-native', native]]) {
    const out = path.join(to, pkg)
    fs.mkdirSync(path.join(out, 'dist'), { recursive: true })
    // React Native's types are checked against core's published ones.
    declarations(pkg, out, pkg === 'react-native' && { '@sellwild/sdk-core': [path.join(to, 'core/dist/index.d.ts')] })
    await bundle(pkg, out)
    for (const file of tracked(path.join(root, pkg), [...extra, 'README.md'])) {
      fs.cpSync(path.join(root, pkg, file), path.join(out, file))
    }
    fs.copyFileSync(path.join(root, 'LICENSE'), path.join(out, 'LICENSE'))
    const manifest = JSON.parse(fs.readFileSync(path.join(root, pkg, 'package.json'), 'utf8'))
    fs.writeFileSync(path.join(out, 'package.json'), JSON.stringify(publishedManifest(manifest, ['dist', ...extra]), null, 2) + '\n')
  }
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (!process.argv[2]) throw new Error('usage: npm-pack.mjs <output dir>')
  const to = path.resolve(process.argv[2])
  await pack(to)
  console.log(`npm publish ${path.join(to, 'core')}\nnpm publish ${path.join(to, 'react-native')}`)
}
