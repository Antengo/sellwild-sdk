import type { SdkEvent } from './types'
import { EVENTS_URL, SDK_VERSION } from './config'

// Event analytics queue: batches SdkEvents and POSTs them to EVENTS_URL.
//
// Transport never reports itself (contracts/FAILURES.md 8.4, amendment A7):
// nothing in this file may call logFailure. A failure event would be queued
// for the same endpoint that just failed. test/event-queue.test.ts checks it.
//
// Import cycle: config → remote-config → failures → event-queue → config. So
// this module reads EVENTS_URL and SDK_VERSION when a method runs, never while
// it loads.

/**
 * What the queue needs from its host. createEventQueue fills every field left
 * out with the global of the same name, looked up on each call (so test
 * stubs and fake timers still apply), and `url` with EVENTS_URL.
 */
export interface EventQueueDeps {
  fetch: (url: string, init: RequestInit) => Promise<unknown>
  now: () => number
  setTimeout: (callback: () => void, ms: number) => unknown
  clearTimeout: (handle: unknown) => void
  randomUUID: () => string
  random: () => number
  url: string
}

type QueuedEvent = SdkEvent & { uid: string; createdTime: number }

export class EventQueue {
  private events: QueuedEvent[] = []
  private timer: unknown = null
  private readonly interval = 10000
  private readonly maxBatch = 100
  // Hard cap so a persistently-failing endpoint can't grow the queue unbounded.
  private readonly maxQueue = 1000
  private uid: string = ''
  // Two switches, both on by default, and events go only while both are: the
  // app's own (setEnabled, e.g. a reader who said no) and the CMS
  // EVENTS_ENABLED kill switch (setRemoteEnabled, called by configure()). One
  // switch for both would let the next config fetch undo the app's opt-out.
  // While off, events are neither queued nor sent (and any pending batch is
  // dropped on flush).
  private appEnabled = true
  private remoteEnabled = true
  // Host platform, stamped into every event's `attributes` bag for an
  // installed-base census. Empty until the host calls setPlatform(); when unset
  // the platform key is omitted (only sdkVersion is added).
  private platform = ''
  // Partner code, stamped as `attributes.code` when the event has none: the
  // events pipeline keys partners on it. Set by configure() before its fetch.
  private partnerCode = ''

  constructor(private readonly deps: Omit<EventQueueDeps, 'url'> & { url?: string }) {}

  /**
   * The app's own switch. `setEnabled(false)` stops events until the app calls
   * `setEnabled(true)`: no config fetch turns them back on. It does not lift a
   * remote EVENTS_ENABLED=false.
   */
  setEnabled(enabled: boolean): void {
    this.appEnabled = enabled
  }

  /** The CMS EVENTS_ENABLED switch, set by configure(). Not for apps: use setEnabled. */
  setRemoteEnabled(enabled: boolean): void {
    this.remoteEnabled = enabled
  }

  private get enabled(): boolean {
    return this.appEnabled && this.remoteEnabled
  }

  /**
   * Set the host platform stamped into every event's `attributes` bag (e.g.
   * `'web'` or `'react-native'`). Call once at host startup — the web host
   * passes `'web'`, the RN host passes `'react-native'`.
   */
  setPlatform(platform: string): void {
    this.platform = platform
  }

  /** Set the partner code stamped as `attributes.code`. `''` stops stamping. */
  setPartnerCode(partnerCode: string): void {
    this.partnerCode = partnerCode
  }

  getUid(): string {
    if (!this.uid) this.uid = resolveUid(this.deps.randomUUID, this.deps.random)
    return this.uid
  }

  /**
   * Use the reader's stored id (`_sw_uid`, spec/FEED-PARITY.md words 1) for
   * every event from now on, so clicks and views match the id on
   * sellwild.com links. The feed loader sets it. Cleaned with normalizeUid;
   * ignored when empty.
   */
  setUid(uid: string): void {
    const id = normalizeUid(uid)
    if (id) this.uid = id
  }

  push(event: SdkEvent): void {
    if (!this.enabled) return
    const attributes = stampEventAttributes(event.attributes, { partnerCode: this.partnerCode, platform: this.platform, sdkVersion: SDK_VERSION })
    this.events = capQueue([...this.events, { ...event, attributes, uid: this.getUid(), createdTime: this.deps.now() }], this.maxQueue)
    this.schedule()
  }

  pushNow(event: SdkEvent): void {
    this.push(event)
    this.flush()
  }

  private schedule(): void {
    if (this.timer !== null) return
    this.timer = this.deps.setTimeout(() => this.flush(), this.interval)
  }

  flush(): void {
    if (this.timer !== null) {
      this.deps.clearTimeout(this.timer)
      this.timer = null
    }
    if (!this.enabled) {
      this.events = []
      return
    }
    const { batch, rest } = takeBatch(this.events, this.maxBatch)
    if (!batch.length) return
    this.events = rest

    this.deps.fetch(this.deps.url ?? EVENTS_URL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(batch),
    })
      // eslint-disable-next-line sellwild/catch-reports-failure -- FAILURES.md 8.4: transport never reports itself
      .catch(() => {
        // Re-queue on failure, capped, and reschedule so a transient outage
        // recovers without waiting for the next push() — and can't grow unbounded.
        // Not reported: see the note at the top of this file.
        this.events = requeueFailedBatch(this.events, batch, this.maxQueue)
        this.schedule()
      })
  }
}

/** The newest `max` events: the oldest over the cap are dropped. Pure. */
export function capQueue<T>(events: readonly T[], max: number): T[] {
  return events.slice(Math.max(0, events.length - max))
}

/** The first `max` events to send now, and the rest to keep. Pure. */
export function takeBatch<T>(events: readonly T[], max: number): { batch: T[]; rest: T[] } {
  return { batch: events.slice(0, max), rest: events.slice(max) }
}

/**
 * A batch whose POST failed, back in front of what was queued since, capped
 * so a failing endpoint cannot grow the queue (the oldest are dropped). Pure.
 */
export function requeueFailedBatch<T>(events: readonly T[], batch: readonly T[], max: number): T[] {
  return capQueue([...batch, ...events], max)
}

/**
 * The session uid: randomUUID(), lower-cased, else a UUID v4 built from
 * random(). A throw from randomUUID is expected, not a failure: Hermes has no
 * crypto.randomUUID, and an id from random() still keys the session.
 */
export function resolveUid(randomUUID: () => string, random: () => number): string {
  try {
    return randomUUID().toLowerCase()
    // eslint-disable-next-line sellwild/catch-reports-failure -- FAILURES.md 8.4: the queue's own uid guard; a randomUUID throw is expected on Hermes
  } catch {
    return uuidFromBytes(Array.from({ length: 16 }, () => Math.floor(random() * 256)))
  }
}

/** A lower-case UUID v4 from 16 bytes (0..255), its version and variant bits set. Pure. */
export function uuidFromBytes(bytes: ArrayLike<number>): string {
  let hex = ''
  for (let i = 0; i < 16; i++) {
    let b = bytes[i] & 0xff
    if (i === 6) b = (b & 0x0f) | 0x40
    if (i === 8) b = (b & 0x3f) | 0x80
    hex += (b < 16 ? '0' : '') + b.toString(16)
  }
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

type CryptoLike = { randomUUID?: () => string; getRandomValues?: (bytes: Uint8Array) => Uint8Array }

/**
 * The default randomUUID: crypto.randomUUID read off globalThis on each call,
 * else a UUID v4 from crypto.getRandomValues (React Native with a
 * get-random-values polyfill). Not every runtime has a global `crypto`
 * (older RN/Hermes don't), so this does not assume the DOM global. It throws
 * when neither is there, and resolveUid falls back to random().
 */
export function globalRandomUUID(): string {
  const c = (globalThis as { crypto?: CryptoLike }).crypto
  if (c?.randomUUID) return c.randomUUID()
  if (c?.getRandomValues) return uuidFromBytes(c.getRandomValues(new Uint8Array(16)))
  throw new Error('crypto.randomUUID unavailable')
}

/** A new lower-case UUID v4: crypto when the runtime has it, else Math.random. */
export function newUid(): string {
  return resolveUid(globalRandomUUID, Math.random)
}

/** A stored reader id as the SDK keeps it: trimmed, lower case; null for none. Pure. */
export function normalizeUid(stored: unknown): string | null {
  if (typeof stored !== 'string') return null
  const id = stored.trim().toLowerCase()
  return id ? id : null
}

/** What push() stamps into every event. Empty text leaves that key out. */
export interface EventStamp {
  partnerCode: string
  platform: string
  sdkVersion: string
}

/**
 * The `attributes` push() sends for an event. Pure.
 *
 * Stamps platform + sdkVersion into the free-form `attributes` passthrough
 * bag (queryable in BigQuery, no server change). `type` is the platform
 * discriminator the events view reads (JSON_EXTRACT(attributes,'type') → the
 * `type` column); `sdkVersion` is an installed-base census field. Both are
 * SDK-reserved, so they are applied last and always present (`type` only
 * once a platform is set). The partner `code` goes first, so a caller's own
 * code (logFailure's cleaned one) wins.
 */
export function stampEventAttributes(attributes: SdkEvent['attributes'], stamp: EventStamp): Record<string, string | number | boolean> {
  return {
    ...(stamp.partnerCode ? { code: stamp.partnerCode } : {}),
    ...attributes,
    ...(stamp.platform ? { type: stamp.platform } : {}),
    sdkVersion: stamp.sdkVersion,
  }
}

/**
 * Build an event queue. Every dependency left out uses the global of the same
 * name; `url` defaults to EVENTS_URL.
 */
export function createEventQueue(deps: Partial<EventQueueDeps> = {}): EventQueue {
  return new EventQueue({
    fetch: deps.fetch ?? ((url, init) => fetch(url, init)),
    now: deps.now ?? (() => Date.now()),
    setTimeout: deps.setTimeout ?? ((callback, ms) => setTimeout(callback, ms)),
    clearTimeout: deps.clearTimeout ?? ((handle) => clearTimeout(handle as ReturnType<typeof setTimeout>)),
    randomUUID: deps.randomUUID ?? globalRandomUUID,
    random: deps.random ?? (() => Math.random()),
    url: deps.url,
  })
}

/** The SDK's shared queue. Hosts and logFailure push to it. */
export const eventQueue = createEventQueue()
