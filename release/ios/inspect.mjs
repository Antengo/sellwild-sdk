// Fails when a compiled framework holds something it must not: a file that is
// not on the list below, a source or build path, a pointer to this repo's own
// docs, debug info, a missing processor type, or an interface older compilers
// can't read.
// Usage: node release/ios/inspect.mjs <dir with the .xcframeworks>
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

// Each framework, and one it must tell the linker about (the Podfile says why).
const ours = { SellwildSDK: 'GoogleMobileAds', SellwildPrebidSDK: 'OMSDK_Sellwild' }
const SLICES = { 'ios-arm64': ['arm64'], 'ios-arm64_x86_64-simulator': ['arm64', 'x86_64'] }

/** What an app needs to link and import a framework. Anything else stays home. */
export function isExpected (name, file) {
  if (file === 'Info.plist') return true
  const [slice, framework, ...rest] = file.split('/')
  if (!Object.hasOwn(SLICES, slice) || framework !== `${name}.framework`) return false
  const inside = rest.join('/')
  if ([name, 'Info.plist', 'PrivacyInfo.xcprivacy', 'Modules/module.modulemap'].includes(inside)) return true
  if (/^Headers\/\w[\w-]*\.h$/.test(inside)) return true
  // Open Measurement's own signature, from the fork.
  if (!ours[name]) return inside === '_CodeSignature/CodeResources'
  return new RegExp(`^Modules/${name}\\.swiftmodule/(arm64|x86_64)-apple-ios(-simulator)?\\.swiftinterface$`).test(inside)
}

const MACHINE = /\/(Users|private|tmp|Volumes|home|root|builds?|opt|var\/folders|DerivedData|Applications\/Xcode[^/]*)\/\S/
const SOURCE = /(^|[\s"'(])\/\S*\.(swift|mm?|c|cpp|h|o)\b/
const OUR_DOCS = /\b(contracts|spec|scripts|release)\/[\w./-]+\.(md|json|mjs|sh)\b|\b(AGENTS|CLAUDE|FAILURES|FEED-PARITY|RELEASING)\.md\b/

/** The lines that say where the framework was built or point into this repo. */
export const leaks = (text) => text.split('\n').filter((l) => MACHINE.test(l) || SOURCE.test(l) || OUR_DOCS.test(l))

const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => {
  const p = path.join(d, e.name)
  return e.isDirectory() ? walk(p) : [p]
})
const run = (cmd, args) => execFileSync(cmd, args, { maxBuffer: 1 << 30, encoding: 'latin1' })

function inspect (dir, name) {
  const problems = []
  const root = path.join(dir, `${name}.xcframework`)
  const files = walk(root).map((f) => path.relative(root, f))
  for (const file of files) if (!isExpected(name, file)) problems.push(`${name}: not a file apps need: ${file}`)
  for (const [slice, archs] of Object.entries(SLICES)) {
    const inside = `${slice}/${name}.framework`
    if (!files.includes(`${inside}/${name}`)) {
      problems.push(`${name}: no binary in ${slice}`)
      continue
    }
    const binary = path.join(root, inside, name)
    const has = run('lipo', ['-archs', binary]).trim().split(/\s+/).sort()
    if (has.join() !== archs.join()) problems.push(`${name}: ${slice} is built for ${has.join(' ')}, expected ${archs.join(' ')}`)
    const interfaces = files.filter((f) => f.startsWith(`${inside}/`) && f.endsWith('.swiftinterface'))
    if (ours[name] && interfaces.length !== archs.length) problems.push(`${name}: ${slice} has ${interfaces.length} interfaces, expected ${archs.length}`)
    const commands = run('otool', ['-l', binary])
    if (/__debug_info|__DWARF/.test(commands)) problems.push(`${name}: ${slice} has debug info`)
    if (ours[name] && !commands.includes(`string #2 ${ours[name]}\n`)) problems.push(`${name}: ${slice} does not tell the linker it needs ${ours[name]}`)
  }
  for (const file of files) {
    const full = path.join(root, file)
    const text = path.basename(file) === name ? run('strings', ['-', full]) : fs.readFileSync(full, 'utf8')
    const found = leaks(text)
    if (found.length) problems.push(`${name}: ${file} has ${found.length} paths or notes of ours, such as ${found[0].trim().slice(0, 200)}`)
    // Newer Swift compilers write `Module::Type`, which earlier ones reject.
    if (file.endsWith('.swiftinterface') && /\bSwift::/.test(text)) {
      const message = `${name}: ${file}: only new Swift compilers can read it; build the release with an older Xcode`
      if (process.env.ALLOW_NEW_SWIFT_INTERFACE) console.warn(`warning: ${message}`)
      else problems.push(message)
    }
  }
  return problems
}

if (process.argv[1] && fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const problems = [...Object.keys(ours), 'OMSDK_Sellwild'].flatMap((name) => inspect(process.argv[2], name))
  if (problems.length) {
    console.error(problems.join('\n'))
    process.exit(1)
  }
  console.log('frameworks: only the files apps need, no build paths or debug info')
}
