// The .swiftinterface is what an app's compiler reads instead of our source.
//
// Older compilers write each of our types with the module's name in front:
// SellwildSDK.SellwildConfig. But the module SellwildSDK also has a type
// SellwildSDK, so an app's compiler looks for SellwildConfig inside that type
// and fails. Inside the module the plain name means the same.
//
// Strings are left alone: a deprecation message may name `SellwildSDK.configure`.
// A nested type with the name of a top-level one stops the build, because it
// would be read in its place once the module's name is gone.
export function plainNames (text, module) {
  const clash = nestedClash(text)
  if (clash) throw new Error(`${module}: ${clash} is a top-level type and a nested one; rename one of them`)
  const string = '"""[\\s\\S]*?"""|"(?:[^"\\\\\\n]|\\\\.)*"'
  const name = `(?<![\\w.\`])(?:${module}|\`${module}\`)\\.(?=[\\w\`])`
  return text.replace(new RegExp(`(${string})|${name}`, 'g'), (_, kept) => kept ?? '')
}

const DECLARES = /\b(?:class|struct|enum|protocol|actor|typealias|associatedtype)\s+`?(\w+)/

/** A name declared both at the top level and inside a type. */
function nestedClash (text) {
  const top = new Set()
  const nested = new Set()
  for (const line of text.split('\n')) {
    if (line.startsWith('//')) continue
    const declared = line.match(DECLARES)?.[1]
    // The compiler indents everything inside a type, and nothing else.
    if (declared) (/^\s/.test(line) ? nested : top).add(declared)
  }
  return [...nested].find((n) => top.has(n))
}
