// The step store and one feed load's picks (spec/FEED-PARITY.md words 4,
// sections 2.3, 2.6, 3.4, 4.1): where the reader is in each list of slices.
// A small count per key at `_sw_slice_step:<key>`, read when a load picks
// its slices and moved one on when a picked slice's first card is viewable,
// once per slice per load. Storage errors read as 0 and are reported, never
// thrown.

import { sliceStart, stepSlices } from './slices'
import { logFailure } from '../failures'
import type { FeedStorage } from './storage'
import { HOST_WAIT_MS, within } from './wait'

export const SLICE_STEP_PREFIX = '_sw_slice_step:'
const WRAP = 1e9

/** Each storage's step writes, in order: two slices seen at once, also by two lists, each add one. */
const writes = new WeakMap<object, Promise<void>>()

export class SliceSteps {
  /** The key whose count each picked slice (or numbered file) moves on. */
  private readonly picked = new Map<string, string>()
  /** Slices whose view this load has counted already. */
  private readonly counted = new Set<string>()

  constructor (private readonly storage: FeedStorage | null | undefined) {}

  /** The slices the reader has seen under `key`: a whole number above 0, else 0. */
  readStep (key: string): Promise<number> {
    return this.stepOf(key, { late: false })
  }

  /** readStep for a pick, which a load waits on: 0 when storage takes too long. */
  private place (key: string): Promise<number> {
    const read = { late: false }
    return within(this.stepOf(key, read), HOST_WAIT_MS, () => {
      read.late = true
      logFailure({
        code: 'storage.read.exception',
        component: 'storage',
        severity: 'warn',
        message: "storage did not give the reader's place in a list of slices in time; they start where their id puts them",
        context: { op: 'slice_step' },
      })
      return 0
    })
  }

  private async stepOf (key: string, read: { late: boolean }): Promise<number> {
    try {
      const n = this.storage ? Number(await this.storage.getItem(SLICE_STEP_PREFIX + key)) : 0
      return Number.isInteger(n) && n > 0 ? n : 0
    } catch (error) {
      // Reported already when the load gave up on it.
      if (!read.late) {
        logFailure({
          code: 'storage.read.exception',
          component: 'storage',
          severity: 'warn',
          message: "the reader's place in a list of slices could not be read; they start where their id puts them",
          error,
          context: { op: 'slice_step' },
        })
      }
      return 0
    }
  }

  private async addStep (storage: FeedStorage, key: string): Promise<void> {
    try {
      const next = String((await this.readStep(key) + 1) % WRAP)
      await storage.setItem(SLICE_STEP_PREFIX + key, next)
    } catch (error) {
      logFailure({
        code: 'storage.write.exception',
        component: 'storage',
        severity: 'warn',
        message: "the reader's place in a list of slices could not be stored; their next load starts on the same slice",
        error,
        context: { op: 'slice_step' },
      })
    }
  }

  /** This load's `n` slices of `ids` under `key`, from the reader's place on. No reader id: a random start, no step read or kept. */
  async pickSlices (key: string, ids: readonly string[], readerId: string | null | undefined, n: number, rng: () => number): Promise<string[]> {
    if (!readerId) return stepSlices(ids, sliceStart(ids.length, null, rng), 0, n)
    const out = stepSlices(ids, sliceStart(ids.length, readerId, rng), await this.place(key), n)
    for (const id of out) if (!this.picked.has(id)) this.picked.set(id, key)
    return out
  }

  /**
   * The numbered file (1..files) a load reads when its slice is not shown:
   * `1 + (sliceStart(files, uid) + step) % files`; `fileId` names it so its
   * cards move the reader on too. No reader id: a random file.
   */
  async pickNumberedFile (key: string, files: number, readerId: string | null | undefined, fileId: (n: number) => string | null, rng: () => number): Promise<number> {
    if (!(files > 0)) return 1
    if (!readerId) return 1 + sliceStart(files, null, rng)
    const n = 1 + (sliceStart(files, readerId, rng) + await this.place(key)) % files
    const id = fileId(n)
    if (id && !this.picked.has(id)) this.picked.set(id, key)
    return n
  }

  /** A card of slice (or file) `file` was viewable: a picked one's first moves the reader one on. Resolves once stored; never rejects (a storage failure is reported). */
  noteSeen (file: string): Promise<void> {
    const key = this.picked.get(file)
    if (key === undefined || this.counted.has(file)) return Promise.resolve()
    this.counted.add(file)
    const storage = this.storage
    if (!storage) return Promise.resolve()
    const written = (writes.get(storage) || Promise.resolve()).then(() => this.addStep(storage, key))
    writes.set(storage, written)
    return written
  }
}
