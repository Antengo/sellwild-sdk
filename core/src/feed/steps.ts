// The step store and one feed load's picks (spec/FEED-PARITY.md words 4,
// sections 2.3, 2.6, 3.4, 4.1): where the reader is in each list of slices.
// A small count per key at `_sw_slice_step:<key>`, read when a load picks
// its slices and moved one on when a picked slice's first card is viewable,
// once per slice per load. Storage errors read as 0 and are reported, never
// thrown.

import { sliceStart, stepSlices } from './slices'
import { errorName, type FailureReporter } from './failures'
import type { FeedStorage } from './storage'

export const SLICE_STEP_PREFIX = '_sw_slice_step:'
const WRAP = 1e9

export class SliceSteps {
  /** The key whose count each picked slice (or numbered file) moves on. */
  private readonly picked = new Map<string, string>()
  /** Slices whose view this load has counted already. */
  private readonly counted = new Set<string>()
  /** Writes in order, so two slices seen at once each add one. */
  private writes: Promise<void> = Promise.resolve()

  constructor (
    private readonly storage: FeedStorage | null | undefined,
    private readonly reporter: FailureReporter,
  ) {}

  /** The slices the reader has seen under `key`: a whole number above 0, else 0. */
  async readStep (key: string): Promise<number> {
    try {
      const n = this.storage ? Number(await this.storage.getItem(SLICE_STEP_PREFIX + key)) : 0
      return Number.isInteger(n) && n > 0 ? n : 0
    } catch (error) {
      this.reporter.report({
        code: 'storage.read.exception',
        component: 'storage',
        severity: 'warn',
        message: "the reader's place in a list of slices could not be read; they start where their id puts them",
        context: { op: 'slice_step', error: errorName(error) },
      })
      return 0
    }
  }

  private async addStep (key: string): Promise<void> {
    try {
      const next = String((await this.readStep(key) + 1) % WRAP)
      if (this.storage) await this.storage.setItem(SLICE_STEP_PREFIX + key, next)
    } catch (error) {
      this.reporter.report({
        code: 'storage.write.exception',
        component: 'storage',
        severity: 'warn',
        message: "the reader's place in a list of slices could not be stored; their next load starts on the same slice",
        context: { op: 'slice_step', error: errorName(error) },
      })
    }
  }

  /** This load's `n` slices of `ids` under `key`, from the reader's place on. No reader id: a random start, no step read or kept. */
  async pickSlices (key: string, ids: readonly string[], readerId: string | null | undefined, n: number, rng: () => number): Promise<string[]> {
    if (!readerId) return stepSlices(ids, sliceStart(ids.length, null, rng), 0, n)
    const out = stepSlices(ids, sliceStart(ids.length, readerId, rng), await this.readStep(key), n)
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
    const n = 1 + (sliceStart(files, readerId, rng) + await this.readStep(key)) % files
    const id = fileId(n)
    if (id && !this.picked.has(id)) this.picked.set(id, key)
    return n
  }

  /** A card of slice (or file) `file` was viewable: a picked one's first moves the reader one on. Resolves once stored. */
  noteSeen (file: string): Promise<void> {
    const key = this.picked.get(file)
    if (key === undefined || this.counted.has(file)) return Promise.resolve()
    this.counted.add(file)
    this.writes = this.writes.then(() => this.addStep(key))
    return this.writes
  }
}
