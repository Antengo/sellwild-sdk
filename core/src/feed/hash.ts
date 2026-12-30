// The feed's hashes, the same as the web widget's (spec/FEED-PARITY.md
// section 1). Pure. Two FNV-1a variants, because the web has two:
//
// - fnv1a32 hashes the string's UTF-8 bytes (a lone surrogate counts as
//   U+FFFD). Reader places in slices (sliceStart, rotationSlice) use it.
// - hashKey hashes the UTF-16 code units (`charCodeAt`). The click tag
//   (feedTag) uses it.
//
// UTF-8 is encoded by hand: not every React Native engine has TextEncoder.

const OFFSET = 0x811c9dc5
const PRIME = 0x01000193

/** 36^6: a click tag is six base-36 characters. */
const TAG_SPACE = 2176782336

const DIGITS = '0123456789abcdefghijklmnopqrstuvwxyz'

function utf8Bytes (cp: number): number[] {
  if (cp < 0x80) return [cp]
  if (cp < 0x800) return [0xc0 | (cp >> 6), 0x80 | (cp & 0x3f)]
  if (cp < 0x10000) return [0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f)]
  return [0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f)]
}

/** Each code point of `s`; a lone surrogate reads as U+FFFD, as TextEncoder writes it. */
function codePoints (s: string): number[] {
  const out: number[] = []
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i)
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1)
      if (d >= 0xdc00 && d <= 0xdfff) {
        out.push((c - 0xd800) * 0x400 + (d - 0xdc00) + 0x10000)
        i++
        continue
      }
    }
    out.push(c >= 0xd800 && c <= 0xdfff ? 0xfffd : c)
  }
  return out
}

/** How many UTF-8 bytes `s` takes. */
export function utf8Length (s: string): number {
  return codePoints(s).reduce((n, cp) => n + utf8Bytes(cp).length, 0)
}

/** FNV-1a 32-bit over the UTF-8 bytes of `s`, unsigned. Anything that is not a string hashes as ''. */
export function fnv1a32 (s: unknown): number {
  let h = OFFSET
  for (const cp of codePoints(typeof s === 'string' ? s : '')) {
    for (const b of utf8Bytes(cp)) {
      h ^= b
      h = Math.imul(h, PRIME) >>> 0
    }
  }
  return h >>> 0
}

/** FNV-1a 32-bit over the UTF-16 code units of `key`, unsigned (the web's `hashKey`). */
export function hashKey (key: string): number {
  let h = OFFSET
  for (let i = 0; i < key.length; i++) {
    h ^= key.charCodeAt(i)
    h = Math.imul(h, PRIME) >>> 0
  }
  return h >>> 0
}

/**
 * `value` in `base` (2-36), lower case, left-padded with '0' to `width`. A
 * base outside 2-36 reads as 16; a value that is not a positive number is 0.
 */
export function baseDigits (value: number, base: number, width: number): string {
  const b = Number.isInteger(base) && base >= 2 && base <= 36 ? base : 16
  let n = Number.isFinite(value) && value > 0 ? Math.floor(value) : 0
  let out = ''
  do {
    out = DIGITS.charAt(n % b) + out
    n = Math.floor(n / b)
  } while (n > 0)
  while (out.length < width) out = '0' + out
  return out
}

/** The click tag: base36(hashKey("experiment|arm|rv") mod 36^6), six characters. */
export function feedTag (experiment: string, arm: string, rv: string): string {
  return baseDigits(hashKey(`${experiment}|${arm}|${rv}`) % TAG_SPACE, 36, 6)
}
