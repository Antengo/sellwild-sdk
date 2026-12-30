// Fails when the Android library that partners get is not what it should be: a
// public class changed by R8, one of our own names still readable, a file that
// is not on the list below, or our file names in it.
//
//   (cd android && ./gradlew assembleRelease)
//   node release/check/android.mjs
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const ANDROID = path.join(path.dirname(fileURLToPath(import.meta.url)), '../../android')
const run = (cmd, args) => execFileSync(cmd, args, { maxBuffer: 1 << 30, encoding: 'utf8' })

/** What an AAR needs. Anything else stays home, R8's mapping file first of all. */
export const isExpected = (file) =>
  ['AndroidManifest.xml', 'classes.jar', 'R.txt', 'proguard.txt', 'META-INF/com/android/build/gradle/aar-metadata.properties'].includes(file)

/** The classes an app may name, from the keep rules. */
export const keptIn = (rules) => [...rules.matchAll(/^-keep class (com\.sellwild\.\S+) \{/gm)].map((m) => m[1])

/**
 * Each class's public members, sorted, by class name. Kotlin's `internal` ones are public in
 * bytecode but not for apps: they have the module's name on the end, or a type that is not public.
 */
export function membersOf (javap, kept) {
  const isInternal = (line) => /\$\w+_(release|debug)\b|\baccess\$/.test(line) ||
    (line.match(/com\.sellwild\.sdk\.[\w.$]+/g) ?? []).some((type) => !kept.includes(type))
  const classes = new Map()
  let members = []
  for (const line of javap.split('\n')) {
    const head = /^(?!\s).*?\b(?:class|interface) (com\.sellwild\.[\w.$]+)/.exec(line)
    if (head) classes.set(head[1], members = [line.trim()])
    else if (/^\s+\S.*;$/.test(line) && !isInternal(line)) members.push(line.trim())
  }
  for (const list of classes.values()) list.sort()
  return classes
}

export function problemsOf ({ files, ours, theirs, kept, before, after, texts }) {
  const problems = files.filter((f) => !isExpected(f)).map((f) => `not a file apps need: ${f}`)
  for (const name of kept) {
    if (!ours.includes(name)) problems.push(`the keep rules name a class we don't have: ${name}`)
    else if (!theirs.includes(name)) problems.push(`gone from the library: ${name}`)
    else if (before.get(name)?.join('\n') !== after.get(name)?.join('\n')) problems.push(`its public members changed: ${name}`)
  }
  // An error's class name goes into our reports, and Android reads the provider's from the manifest.
  const named = (name) => kept.includes(name) || /(Exception|Error|InitProvider)$/.test(name)
  for (const name of ours) if (!named(name) && theirs.includes(name)) problems.push(`its name is still readable: ${name}`)
  const lower = theirs.map((name) => name.toLowerCase())
  for (const [i, name] of theirs.entries()) if (lower.indexOf(lower[i]) !== i) problems.push(`a Mac can't unzip two names that differ only in case: ${name}`)
  for (const [name, text] of texts) {
    const file = /\b[A-Z]\w+\.kt\b/.exec(text)
    if (file) problems.push(`our file name ${file[0]} in ${name}`)
  }
  return problems
}

function main () {
  const aar = path.join(ANDROID, 'build/outputs/aar/sellwild-sdk-release.aar')
  // The compiler's output, before R8.
  const compiled = path.join(ANDROID, 'build/tmp/kotlin-classes/release')
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'sellwild-aar-'))
  try {
    const list = (jar) => run('unzip', ['-Z1', jar]).split('\n').filter((f) => f && !f.endsWith('/'))
    const names = (files) => files.filter((f) => f.endsWith('.class')).map((f) => f.slice(0, -6).replaceAll('/', '.'))
    run('unzip', ['-q', aar, '-d', dir])
    const jar = path.join(dir, 'classes.jar')
    const kept = keptIn(fs.readFileSync(path.join(ANDROID, 'proguard-rules.pro'), 'utf8'))
    const [ours, theirs] = [names(fs.readdirSync(compiled, { recursive: true })), names(list(jar))]
    const members = (from, all) => membersOf(run('javap', ['-protected', '-cp', from, ...kept.filter((k) => all.includes(k))]), kept)
    run('unzip', ['-qo', jar, '-d', path.join(dir, 'classes')])
    const problems = problemsOf({
      files: [...list(aar), ...list(jar).filter((f) => !f.endsWith('.class') && !/^META-INF\/.*\.kotlin_module$/.test(f))],
      ours,
      theirs,
      kept,
      before: members(compiled, ours),
      after: members(jar, theirs),
      texts: theirs.map((n) => [n, fs.readFileSync(path.join(dir, 'classes', `${n.replaceAll('.', '/')}.class`), 'latin1')]),
    })
    if (fs.readFileSync(path.join(dir, 'proguard.txt'), 'utf8').trim() !== fs.readFileSync(path.join(ANDROID, 'consumer-rules.pro'), 'utf8').trim()) {
      problems.push("the app's rules in the library are not consumer-rules.pro")
    }
    for (const p of problems) console.error(`android: ${p}`)
    console.log(`android: ${kept.length} public classes kept, ${ours.length} classes became ${theirs.length}, ${Math.round(fs.statSync(jar).size / 1024)} KB, ${problems.length} problem(s)`)
    process.exitCode = problems.length ? 1 : 0
  } finally {
    fs.rmSync(dir, { recursive: true })
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main()
