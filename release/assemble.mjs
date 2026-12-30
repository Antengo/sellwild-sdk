// Writes the files of the public release repo from this checkout and the
// compiled frameworks: Package.swift, the podspec, the README, the licenses and
// the zips to attach to the GitHub release. The version, the fork pin and the
// dependencies come from this checkout's podspec and Package.swift, so they
// can't drift. built-from.json says which commit it all came from.
//
// Usage: node release/assemble.mjs <frameworks dir> <new or empty output dir> [--local | --release]
//   --local    points Package.swift and the podspec at files on disk, for the checks
//   --release  refuses a version that is out already, and files that are not in a commit
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { releaseVersion } from './versions.mjs'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const REPO = 'https://github.com/Antengo/sellwild-sdk'
export const FRAMEWORKS = ['SellwildSDK', 'SellwildPrebidSDK', 'OMSDK_Sellwild']

const pick = (text, pattern, what) => {
  const m = text.match(pattern)
  if (!m) throw new Error(`${what} not found`)
  return m[1]
}

/** What the release files need, read from the source Package.swift. */
export function readSource (packageText) {
  return {
    boltiveUrl: pick(packageText, /url: "([^"]+boltive[^"]+\.zip)"/i, 'Boltive url'),
    boltiveSha: pick(packageText, /boltive[^"]+\.zip",\s*checksum: "([0-9a-f]{64})"/i, 'Boltive checksum'),
    gma: pick(packageText, /google-mobile-ads\.git",\s*("[\d.]+"\.\.<"[\d.]+")/, 'Google Mobile Ads range')
  }
}

export function packageSwift (template, source, releaseUrl, shas) {
  let text = template
    .replace('__RELEASE_URL__', releaseUrl)
    .replace('__BOLTIVE_URL__', source.boltiveUrl)
    .replace('__BOLTIVE_SHA__', source.boltiveSha)
  for (const name of FRAMEWORKS) text = text.replace(`__SHA_${name}__`, shas[name])
  if (/__[A-Z]+_/.test(text)) throw new Error('Package.swift: a placeholder is left')
  if (!text.includes(source.gma)) throw new Error(`Package.swift: the Google Mobile Ads range is not ${source.gma}`)
  return text
}

/** Package.swift for the checks: the frameworks on disk, not the release zips. */
export const localPackageSwift = (text) =>
  text.replace(/url: "\\\(release\)\/(\w+)\.xcframework\.zip",\s*checksum: "[^"]*"/g, 'path: "$1.xcframework"')
    .replace(/^let release = .*\n\n/m, '')

/** The source podspec with the compiled framework in place of the sources. */
export function podspec (text, releaseUrl, sha) {
  const zip = 'SellwildSDK.xcframework.zip'
  let found = false
  const out = text.replace(/^( *)s\.source_files\s*=.*$/m, (_, pad) => {
    found = true
    return [
      '# The compiled SDK is attached to the GitHub release, not kept in git.',
      "s.vendored_frameworks = 'SellwildSDK.xcframework'",
      's.prepare_command = <<-CMD',
      '  set -e',
      `  curl -fsSL -o ${zip} '${releaseUrl}/${zip}'`,
      `  echo '${sha}  ${zip}' | shasum -a 256 -c -`,
      `  unzip -qo ${zip}`,
      'CMD'
    ].map((line) => pad + line).join('\n')
  })
  if (!found) throw new Error('podspec: no s.source_files line')
  return out
}

/** The README without the part about this repo's folders and maintainer docs. */
export function readme (text) {
  const out = text.replace(/^## Repository layout\n[\s\S]*?(?=^## )/m, '')
  if (out === text) throw new Error('README: no Repository layout section')
  return out
}

function emptyDir (dir) {
  fs.mkdirSync(dir, { recursive: true })
  if (fs.readdirSync(dir).length) throw new Error(`${dir} is not empty; give a new folder`)
}

/** Why this can't be released, or null. A tag never moves, so its version is used up. */
export function releaseProblem (version, tags, changes) {
  if (tags.trim()) return `${version} is released already; raise the version`
  if (changes.trim()) return `files that are not in a commit:\n${changes.trimEnd()}`
  return null
}

const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' })

function main () {
  const flags = process.argv.slice(2).filter((a) => a.startsWith('--'))
  const [from, to] = process.argv.slice(2).filter((a) => !a.startsWith('--')).map((p) => path.resolve(p))
  if (!from || !to || flags.length > 1 || flags.some((f) => !['--local', '--release'].includes(f))) {
    throw new Error('usage: assemble.mjs <frameworks dir> <output dir> [--local | --release]')
  }
  const local = flags.includes('--local')
  const read = (p) => fs.readFileSync(path.join(root, p), 'utf8')
  const version = releaseVersion(root)
  if (flags.includes('--release')) {
    const problem = releaseProblem(version, git('ls-remote', '--tags', `${REPO}.git`, version), git('status', '--porcelain'))
    if (problem) throw new Error(problem)
  }

  const built = execFileSync('plutil', ['-extract', 'CFBundleShortVersionString', 'raw', path.join(from, 'SellwildSDK.xcframework/ios-arm64/SellwildSDK.framework/Info.plist')], { encoding: 'utf8' }).trim()
  if (built !== version) throw new Error(`the frameworks are ${built}, this checkout is ${version}; build them again`)

  emptyDir(to)
  const repo = path.join(to, 'repo')
  const assets = path.join(to, 'assets')
  fs.mkdirSync(repo)
  fs.mkdirSync(assets)

  const shas = {}
  for (const name of FRAMEWORKS) {
    const framework = path.join(from, `${name}.xcframework`)
    const zip = path.join(assets, `${name}.xcframework.zip`)
    execFileSync('ditto', ['-c', '-k', '--norsrc', '--keepParent', framework, zip])
    shas[name] = createHash('sha256').update(fs.readFileSync(zip)).digest('hex')
    if (local) fs.cpSync(framework, path.join(repo, `${name}.xcframework`), { recursive: true, verbatimSymlinks: true })
  }

  const source = readSource(read('Package.swift'))
  const releaseUrl = `${REPO}/releases/download/${version}`
  const manifest = packageSwift(read('release/public/Package.swift'), source, releaseUrl, shas)
  // The check runs the podspec's real prepare_command, against a file: address.
  const podUrl = local ? pathToFileURL(assets).href : releaseUrl
  fs.cpSync(path.join(root, 'release/public/Sources'), path.join(repo, 'Sources'), { recursive: true })
  fs.copyFileSync(path.join(root, 'LICENSE'), path.join(repo, 'LICENSE'))
  fs.copyFileSync(path.join(root, 'release/public/THIRD-PARTY.md'), path.join(repo, 'THIRD-PARTY.md'))
  fs.cpSync(path.join(from, 'licenses'), path.join(repo, 'licenses'), { recursive: true })
  fs.writeFileSync(path.join(repo, 'README.md'), readme(read('README.md')))
  fs.writeFileSync(path.join(repo, 'Package.swift'), local ? localPackageSwift(manifest) : manifest)
  fs.writeFileSync(path.join(repo, 'SellwildSDK.podspec'), podspec(read('SellwildSDK.podspec'), podUrl, shas.SellwildSDK))
  fs.writeFileSync(path.join(to, 'built-from.json'), JSON.stringify({ version, commit: git('rev-parse', 'HEAD').trim(), sha256: shas }, null, 2) + '\n')
  console.log(`${version}: the public repo's files are in ${repo}\nattach to the GitHub release: ${assets}`)
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) main()
