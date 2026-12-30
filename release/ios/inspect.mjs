// Fails when a compiled framework holds something it must not: source files,
// source or build paths, debug info, or an interface older compilers can't read.
// Usage: node release/ios/inspect.mjs <dir with the .xcframeworks>
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'

const dir = process.argv[2]
// Each framework, and one it must tell the linker about (the Podfile says why).
const ours = { SellwildSDK: 'GoogleMobileAds', SellwildPrebidSDK: 'OMSDK_Sellwild' }
const problems = []

const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => {
  const p = path.join(d, e.name)
  return e.isDirectory() ? walk(p) : [p]
})
const run = (cmd, args) => execFileSync(cmd, args, { maxBuffer: 1 << 30, encoding: 'latin1' })

for (const [name, needs] of Object.entries(ours)) {
  const files = walk(path.join(dir, `${name}.xcframework`))
  const binaries = files.filter((f) => path.basename(f) === name)
  if (binaries.length !== 2) problems.push(`${name}: ${binaries.length} binaries, expected a device and a simulator one`)
  for (const file of files) {
    if (/\.(swift|m|mm|c|map|swiftsourceinfo|swiftdoc|dSYM)$/.test(file)) problems.push(`source or debug file: ${file}`)
  }
  for (const binary of binaries) {
    const paths = run('strings', ['-', binary]).split('\n').filter((l) => /\/Users\/|\/private\/|\/tmp\/|\/DerivedData\/|\/home\/|^\/.*\.(swift|mm?|c|h|o)$/.test(l))
    if (paths.length) problems.push(`${binary}: ${paths.length} build paths, such as ${paths[0]}`)
    const commands = run('otool', ['-l', binary])
    if (/__debug_info|__DWARF/.test(commands)) problems.push(`${binary}: has debug info`)
    if (!commands.includes(`string #2 ${needs}\n`)) problems.push(`${binary}: does not tell the linker it needs ${needs}`)
  }
  const interfaces = files.filter((f) => f.endsWith('.swiftinterface'))
  if (!interfaces.length) problems.push(`${name}: no .swiftinterface`)
  for (const file of interfaces) {
    // Newer Swift compilers write `Module::Type`, which earlier ones reject.
    if (/\bSwift::/.test(fs.readFileSync(file, 'utf8'))) {
      const message = `${path.relative(dir, file)}: only new Swift compilers can read it; build the release with an older Xcode`
      if (process.env.ALLOW_NEW_SWIFT_INTERFACE) console.warn(`warning: ${message}`)
      else problems.push(message)
    }
  }
}
if (problems.length) {
  console.error(problems.join('\n'))
  process.exit(1)
}
console.log('frameworks: no source, build paths or debug info')
