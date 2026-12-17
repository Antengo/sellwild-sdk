// The reader id (`_sw_uid`, spec/FEED-PARITY.md words 1): a lower-case UUID
// v4 kept for good in the host's storage. An id stored upper-case (or with
// spaces) by an older SDK is cleaned on read and written back. Storage that
// fails is reported; the id then lives in memory for this run.

import { errorName, type FailureReporter } from './failures'
import type { FeedStorage } from './storage'

export const UID_KEY = '_sw_uid'

type CryptoLike = { randomUUID?: () => string, getRandomValues?: (a: Uint8Array) => Uint8Array }

/** A new lower-case UUID v4: crypto when the runtime has it, else Math.random. */
export function newUid (): string {
  try {
    const c = (globalThis as { crypto?: CryptoLike }).crypto
    if (c && typeof c.randomUUID === 'function') return c.randomUUID().toLowerCase()
    const bytes = new Uint8Array(16)
    if (c && typeof c.getRandomValues === 'function') c.getRandomValues(bytes)
    else for (let i = 0; i < 16; i++) bytes[i] = Math.floor(Math.random() * 256)
    bytes[6] = (bytes[6] & 0x0f) | 0x40
    bytes[8] = (bytes[8] & 0x3f) | 0x80
    let hex = ''
    for (let i = 0; i < 16; i++) hex += (bytes[i] < 16 ? '0' : '') + bytes[i].toString(16)
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
  } catch {
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (ch) => {
      const r = Math.floor(Math.random() * 16)
      return (ch === 'x' ? r : (r & 0x3) | 0x8).toString(16)
    })
  }
}

/** A stored id as the SDK keeps it: trimmed, lower case; null for none. */
export function normalizeUid (stored: unknown): string | null {
  if (typeof stored !== 'string') return null
  const id = stored.trim().toLowerCase()
  return id ? id : null
}

/** Ids made when storage failed, per storage, so one run keeps one id. */
const memoryIds = new WeakMap<object, string>()
let noStorageId: string | null = null

/**
 * The reader id from `storage`: the stored one (cleaned and written back if
 * it changed), else a new one, stored. Never rejects.
 */
export async function readReaderId (storage: FeedStorage | null | undefined, reporter: FailureReporter, make: () => string = newUid): Promise<string> {
  if (!storage) return noStorageId || (noStorageId = make())
  let stored: unknown = null
  try {
    stored = await storage.getItem(UID_KEY)
  } catch (error) {
    reporter.report({ code: 'storage.read.exception', component: 'storage', severity: 'warn', message: 'the reader id could not be read; one for this run is used', context: { op: 'uid', error: errorName(error) } })
    const mem = memoryIds.get(storage)
    if (mem) return mem
    const id = make()
    memoryIds.set(storage, id)
    return id
  }
  const id = normalizeUid(stored) || memoryIds.get(storage) || make()
  if (id !== stored) {
    try {
      await storage.setItem(UID_KEY, id)
    } catch (error) {
      reporter.report({ code: 'storage.write.exception', component: 'storage', severity: 'warn', message: 'the reader id could not be stored; the next run makes a new one', context: { op: 'uid', error: errorName(error) } })
      memoryIds.set(storage, id)
    }
  }
  return id
}
