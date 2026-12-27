// Applies the install steps of the React Native guide (docs-site/guide/react-native.md)
// to a fresh React Native app, for the scratch-app release check.
// Usage: node patch-app.mjs <app dir> <app name> <sdk version> <fork tag>
import fs from 'node:fs'
import path from 'node:path'

const [appDir, appName, sdkVersion, forkTag] = process.argv.slice(2)
if (!appDir || !appName || !sdkVersion || !forkTag) {
  console.error('usage: node patch-app.mjs <app dir> <app name> <sdk version> <fork tag>')
  process.exit(1)
}

function edit(file, change) {
  const full = path.join(appDir, file)
  const before = fs.readFileSync(full, 'utf8')
  const after = change(before)
  if (after === before) {
    console.error(`${file}: nothing changed; the app template may have moved`)
    process.exit(1)
  }
  fs.writeFileSync(full, after)
  console.log(`patched ${file}`)
}

// iOS: platform 15, static frameworks and the three pods by git tag.
const pods = [
  `  use_frameworks! :linkage => :static`,
  `  pod 'SellwildSDK', :git => 'https://github.com/Antengo/sellwild-sdk.git', :tag => '${sdkVersion}'`,
  `  pod 'SellwildPrebid', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '${forkTag}'`,
  `  pod 'SellwildPrebidGAMEventHandlers', :git => 'https://github.com/Antengo/sellwild-prebid-mobile-ios.git', :tag => '${forkTag}'`,
].join('\n')
edit('ios/Podfile', (text) => {
  const target = `target '${appName}' do`
  if (!text.includes(target)) return text
  return text
    // At least 15.0, which the SDK needs; a newer React Native asks for more.
    .replace(/^platform :ios,\s*(.+)$/m, (line, current) =>
      current.trim() === 'min_ios_version_supported'
        ? `platform :ios, [min_ios_version_supported, '15.0'].max_by { |v| Gem::Version.new(v.to_s) }`
        : line)
    .replace(target, `${target}\n${pods}\n`)
})

// Android: Sellwild's Maven repository, and the Kotlin 1.9 pin where it applies.
edit('android/build.gradle', (text) => {
  let out = `${text}
allprojects {
    repositories {
        google()
        mavenCentral()
        maven { url "https://maven.sellwild.com/releases" }
    }
}
`
  if (/kotlinVersion\s*=\s*["']1\.9/.test(text)) {
    out += `
subprojects {
    afterEvaluate {
        configurations.all {
            resolutionStrategy {
                force "org.jetbrains.kotlin:kotlin-stdlib:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-common:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-jdk7:$kotlinVersion"
                force "org.jetbrains.kotlin:kotlin-stdlib-jdk8:$kotlinVersion"
            }
        }
    }
}
`
  }
  return out
})

// The app itself: the guide's feed example.
fs.copyFileSync(new URL('./App.tsx', import.meta.url), path.join(appDir, 'App.tsx'))
console.log('wrote App.tsx')
