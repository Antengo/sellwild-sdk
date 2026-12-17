// The one way feed code reports a failure: a `clientFailure` event (the web
// widget's LOGFAILURE section 4 shape; spec/FEED-PARITY.md section 9). Never
// throws, never prints.

import { SDK_VERSION } from '../config'
import type { SdkEvent } from '../types'

/** Where feed events go: the SDK's events queue in an app, a list in tests. Must not throw; callers guard anyway. */
export type FeedEventSink = (event: SdkEvent) => void

/** The client a failure says it came from. */
export type FeedClient = 'rn' | 'ios' | 'android' | 'web' | string

export type FailureSeverity = 'info' | 'warn' | 'error' | 'fatal'

export interface FeedFailure {
  /** The failure code, e.g. `feed.slice.missing`. Sent as `action` (`attributes.code` is the partner code). */
  code: string
  /** The component, sent as `label`. */
  component: string
  severity: FailureSeverity
  message: string
  /** Sent as `ctx.<key>`; empty values are left out. */
  context?: Record<string, unknown>
  httpStatus?: number
}

export const CLIENT_FAILURE_EVENT = 'clientFailure'
/** One code is sent at most this many times per reporter (one reporter per feed load). */
export const MAX_FAILURES_PER_CODE = 3
/** At most this many failures per reporter. */
export const MAX_FAILURES = 20
const MAX_MSG = 300

/**
 * A failure's attributes: `code` (the partner code), `client`,
 * `clientVersion`, `severity`, `msg`, `httpStatus` and `ctx.<key>` per
 * context value, keys sorted. Every value is a string; empty ones are left out.
 */
export function failureAttributes (failure: FeedFailure, partnerCode: string, client: FeedClient): Record<string, string> {
  const out: Record<string, string> = {}
  const put = (k: string, v: unknown) => {
    if (v === undefined || v === null) return
    const s = String(v)
    if (s !== '') out[k] = s
  }
  put('code', partnerCode)
  put('client', client)
  put('clientVersion', SDK_VERSION)
  put('severity', failure.severity)
  put('msg', String(failure.message || '').slice(0, MAX_MSG))
  put('httpStatus', failure.httpStatus)
  const ctx = failure.context || {}
  for (const k of Object.keys(ctx).sort()) put(`ctx.${k}`, ctx[k])
  return out
}

/**
 * Reports a feed load's failures as `clientFailure` events. Each code goes
 * at most MAX_FAILURES_PER_CODE times and MAX_FAILURES in all, so a broken
 * storage or network cannot flood the queue. Never throws.
 */
export class FailureReporter {
  private readonly byCode = new Map<string, number>()
  private sent = 0

  constructor (
    private readonly sink: FeedEventSink | null | undefined,
    private readonly partnerCode: string,
    private readonly client: FeedClient = 'rn',
  ) {}

  report (failure: FeedFailure): void {
    try {
      if (!this.sink) return
      const n = this.byCode.get(failure.code) || 0
      if (n >= MAX_FAILURES_PER_CODE || this.sent >= MAX_FAILURES) return
      this.byCode.set(failure.code, n + 1)
      this.sent++
      this.sink({
        event: CLIENT_FAILURE_EVENT,
        action: failure.code,
        label: failure.component,
        attributes: failureAttributes(failure, this.partnerCode, this.client),
      })
    } catch {
      // Reporting must never take the feed down.
    }
  }
}

/** A thrown value's name, for failure context (never its message: it can quote data). */
export function errorName (error: unknown): string {
  if (error && typeof error === 'object') {
    const name = (error as { name?: unknown }).name
    if (typeof name === 'string' && name) return name
    const ctor = (error as { constructor?: { name?: unknown } }).constructor
    if (ctor && typeof ctor.name === 'string' && ctor.name) return ctor.name
  }
  return typeof error
}
