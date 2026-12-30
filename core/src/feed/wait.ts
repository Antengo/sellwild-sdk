// Waiting with an end: a promise that may take only so long, and the signal a
// dropped load listens to. No global AbortController is needed: not every
// JavaScript runtime an app embeds has one.

/** Nothing of the app's own (storage, a location callback) holds a load back longer than this. */
export const HOST_WAIT_MS = 1000

/** What a load listens to, to know it was dropped. An AbortSignal fits. */
export interface FeedSignal {
  readonly aborted: boolean
  addEventListener (type: 'abort', listener: () => void): void
  removeEventListener (type: 'abort', listener: () => void): void
}

/**
 * A FeedSignal with its own `abort()`; it also goes off with `parent`. A
 * host that draws its own list passes one as `signal` and calls `abort()`
 * when a newer load takes this one's place, or the list is gone.
 */
export class FeedDrop implements FeedSignal {
  aborted: boolean
  private listeners: Array<() => void> = []
  private readonly onParent = (): void => this.abort()

  constructor (private readonly parent?: FeedSignal) {
    this.aborted = !!parent && parent.aborted
    if (parent && !this.aborted) parent.addEventListener('abort', this.onParent)
  }

  abort (): void {
    if (this.aborted) return
    this.aborted = true
    this.release()
    for (const listener of this.listeners.splice(0)) listener()
  }

  /** Stop listening to the parent: what this was for is over. */
  release (): void {
    if (this.parent) this.parent.removeEventListener('abort', this.onParent)
  }

  addEventListener (_type: 'abort', listener: () => void): void {
    this.listeners.push(listener)
  }

  removeEventListener (_type: 'abort', listener: () => void): void {
    this.listeners = this.listeners.filter((l) => l !== listener)
  }
}

/**
 * `p`'s value, or `late()`'s once `ms` have passed without one. `p` must not
 * reject. `signal` clears the timer; the promise then waits for `p` alone.
 */
export function within<T> (p: Promise<T>, ms: number, late: () => T, signal?: FeedSignal): Promise<T> {
  return new Promise<T>((resolve) => {
    const timer = setTimeout(() => resolve(late()), ms)
    const stop = (): void => clearTimeout(timer)
    if (signal) signal.addEventListener('abort', stop)
    void p.then((value) => {
      stop()
      if (signal) signal.removeEventListener('abort', stop)
      resolve(value)
    })
  })
}

/** `p`'s value (or its rejection), or `dropped` as soon as `signal` goes off. */
export function untilDropped<T> (p: Promise<T>, signal: FeedSignal, dropped: T): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const drop = (): void => resolve(dropped)
    if (signal.aborted) drop()
    signal.addEventListener('abort', drop)
    void p.then(resolve, reject).then(() => signal.removeEventListener('abort', drop))
  })
}
