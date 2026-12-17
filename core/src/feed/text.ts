// A config or feed value as text, for values that are text or numbers when
// they are right. Anything else (an object, an array, a function) is ''.

/** `v` as text: a string as it is, a number or boolean as String(v), anything else ''. */
export function scalarText (v: unknown): string {
  if (typeof v === 'string') return v
  if (typeof v === 'number') return String(v)
  if (typeof v === 'boolean') return v ? 'true' : 'false'
  return ''
}
