// The reader id (`_sw_uid`, spec/FEED-PARITY.md words 1): a lower-case UUID
// v4 kept for good in the host's storage. An id stored upper-case (or with
// spaces) by an older SDK is cleaned on read and written back. Storage that
// fails is reported; the id then lives in memory for this run.
//
// newUid and normalizeUid live with the events queue (../event-queue), which
// uses them for its own uid and setUid; they are re-exported here.

import { newUid, normalizeUid } from '../event-queue'
import { logFailure } from '../failures'
import type { FeedStorage } from './storage'

export { newUid, normalizeUid }

export const UID_KEY = '_sw_uid'

/** Ids made when storage failed, per storage, so one run keeps one id. */
const memoryIds = new WeakMap<object, string>()
let noStorageId: string | null = null

/**
 * The reader id from `storage`: the stored one (cleaned and written back if
 * it changed), else a new one, stored. Never rejects.
 */
export async function readReaderId (storage: FeedStorage | null | undefined, make: () => string = newUid): Promise<string> {
  if (!storage) return noStorageId || (noStorageId = make())
  let stored: unknown = null
  try {
    stored = await storage.getItem(UID_KEY)
  } catch (error) {
    logFailure({ code: 'storage.read.exception', component: 'storage', severity: 'warn', message: 'the reader id could not be read; one for this run is used', error, context: { op: 'uid' } })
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
      logFailure({ code: 'storage.write.exception', component: 'storage', severity: 'warn', message: 'the reader id could not be stored; the next run makes a new one', error, context: { op: 'uid' } })
      memoryIds.set(storage, id)
    }
  }
  return id
}
