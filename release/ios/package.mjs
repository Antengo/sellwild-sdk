// Turns build.sh's frameworks into XCFrameworks, with only what an app needs
// to link and import them. Works on copies, in the new output folder.
// Usage: node release/ios/package.mjs <build.sh work dir> <output dir>
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import { plainNames } from './interface.mjs'

const [work, out] = process.argv.slice(2)
if (!work || !out) throw new Error('usage: package.mjs <work dir> <output dir>')

// Left out: the fork's internal headers, and compiler files that carry doc
// comments, source positions or an interface only this compiler can read.
const skip = /\/(PrivateHeaders|Project)$|\.(swiftdoc|swiftsourceinfo|abi\.json|(package|private)\.swiftinterface)$/
const isCompilerModule = (p) => p.endsWith('.swiftmodule') && fs.statSync(p).isFile()

for (const [pod, name] of [['SellwildSDK', 'SellwildSDK'], ['SellwildPrebid', 'SellwildPrebidSDK']]) {
  const frameworks = ['iphoneos', 'iphonesimulator'].flatMap((sdk) => {
    const to = path.join(work, 'clean', sdk, `${name}.framework`)
    fs.cpSync(path.join(work, 'out', `Release-${sdk}`, pod, `${name}.framework`), to, {
      recursive: true,
      verbatimSymlinks: true,
      filter: (p) => !skip.test(p) && !isCompilerModule(p)
    })
    const modules = path.join(to, 'Modules', `${name}.swiftmodule`)
    for (const file of fs.readdirSync(modules).filter((f) => f.endsWith('.swiftinterface')).map((f) => path.join(modules, f))) {
      fs.writeFileSync(file, plainNames(fs.readFileSync(file, 'utf8'), name))
    }
    // Debug symbols hold source file names and this machine's folder names.
    execFileSync('strip', ['-S', path.join(to, name)], { stdio: ['ignore', 'ignore', 'inherit'] })
    return ['-framework', to]
  })
  execFileSync('xcodebuild', ['-create-xcframework', ...frameworks, '-output', path.join(out, `${name}.xcframework`)], { stdio: ['ignore', 'ignore', 'inherit'] })
}

// The fork's OMSDK binary, iOS only.
const om = 'OMSDK_Sellwild.xcframework'
fs.cpSync(path.join(work, 'Pods/SellwildPrebid/Frameworks', om), path.join(out, om), {
  recursive: true,
  verbatimSymlinks: true,
  filter: (p) => !path.basename(p).startsWith('tvos-')
})
const plist = path.join(out, om, 'Info.plist')
const info = JSON.parse(execFileSync('plutil', ['-convert', 'json', '-o', '-', plist], { encoding: 'utf8' }))
info.AvailableLibraries = info.AvailableLibraries.filter((lib) => lib.SupportedPlatform === 'ios')
fs.writeFileSync(plist, JSON.stringify(info))
execFileSync('plutil', ['-convert', 'xml1', plist])

// The fork is a changed copy of Prebid Mobile. Its license (Apache 2.0) says
// that whoever gets the framework also gets the license.
fs.mkdirSync(path.join(out, 'licenses'))
fs.copyFileSync(path.join(work, 'Pods/SellwildPrebid/LICENSE'), path.join(out, 'licenses/SellwildPrebidSDK.txt'))
