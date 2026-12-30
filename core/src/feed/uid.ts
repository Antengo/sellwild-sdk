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
import { within } from './wait'

export { newUid, normalizeUid }

export const UID_KEY = '_sw_uid'

/** One read of a storage's id, shared by every load that asks while it runs. */
interface Reading {
  id: Promise<string>
  /** A load stopped waiting for it, and said so. */
  late: boolean
}

interface Reader {
  /** The id made for this storage in this run, kept until storage holds it, so one run has one id. */
  made: string | null
  /** The read to share. None once it settled or was late, so the next load asks again. */
  reading: Reading | null
  /** Reads with no answer yet: each may still ask for a new id, and must get `made`. */
  open: number
}

const readers = new WeakMap<object, Reader>()
let noStorageId: string | null = null

function readerOf (storage: FeedStorage): Reader {
  let reader = readers.get(storage)
  if (!reader) readers.set(storage, reader = { made: null, reading: null, open: 0 })
  return reader
}

async function readOnce (storage: FeedStorage, reader: Reader, reading: Reading, make: () => string): Promise<string> {
  let stored: unknown = null
  reader.open++
  try {
    stored = await storage.getItem(UID_KEY)
  } catch (error) {
    // Reported already when a load gave up on it.
    if (!reading.late) logFailure({ code: 'storage.read.exception', component: 'storage', severity: 'warn', message: 'the reader id could not be read; one for this run is used', error, context: { op: 'uid' } })
    return reader.made || (reader.made = make())
  } finally {
    reader.open--
  }
  const id = normalizeUid(stored) || reader.made || (reader.made = make())
  if (id === stored) return id
  try {
    await storage.setItem(UID_KEY, id)
    if (!reader.open) reader.made = null
  } catch (error) {
    logFailure({ code: 'storage.write.exception', component: 'storage', severity: 'warn', message: 'the reader id could not be stored; the next run makes a new one', error, context: { op: 'uid' } })
    reader.made = id
  }
  return id
}

function readingOf (storage: FeedStorage, make: () => string): Reading {
  const reader = readerOf(storage)
  if (reader.reading) return reader.reading
  const reading = { late: false } as Reading
  reading.id = readOnce(storage, reader, reading, make).then((id) => {
    if (reader.reading === reading) reader.reading = null
    return id
  })
  reader.reading = reading
  return reading
}

/**
 * The reader id from `storage`: the stored one (cleaned and written back if
 * it changed), else a new one, stored. Calls made while a read runs share it,
 * so two lists mounted together have one id. Never rejects.
 */
export function readReaderId (storage: FeedStorage | null | undefined, make: () => string = newUid): Promise<string> {
  if (!storage) return Promise.resolve(noStorageId || (noStorageId = make()))
  return readingOf(storage, make).id
}

/**
 * readReaderId for a load, which waits for the app's storage `ms` at most:
 * null after that, and `onLate` gets the id if it still comes. Nothing is made
 * or stored in its place: that would overwrite the reader's own id.
 */
export function readReaderIdWithin (storage: FeedStorage, ms: number, onLate: (id: string) => void): Promise<string | null> {
  const reading = readingOf(storage, newUid)
  return within<string | null>(reading.id, ms, () => {
    if (!reading.late) logFailure({ code: 'storage.read.exception', component: 'storage', severity: 'warn', message: 'storage did not give the reader id in time; this load goes on without one', context: { op: 'uid' } })
    reading.late = true
    const reader = readerOf(storage)
    if (reader.reading === reading) reader.reading = null
    void reading.id.then(onLate)
    return null
  })
}
