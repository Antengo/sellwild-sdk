// The viewable rule for feed cards (spec/FEED-PARITY.md section 6): at least
// half of a card on screen for one continuous second while the app is in the
// foreground, each card once per feed load. Pure: the host (a list's
// visibility callback, a scroll handler) reports each card's visible share,
// and calls tick() on a timer while pending() so a card that stops moving
// still turns viewable.

export const VIEWABLE_RATIO = 0.5
export const VIEWABLE_MS = 1000

export class ViewabilityTracker {
  /** When each card in view now came into view. */
  private readonly since = new Map<string, number>()
  private readonly fired = new Set<string>()
  private foreground = true

  constructor (private readonly ratio: number = VIEWABLE_RATIO, private readonly ms: number = VIEWABLE_MS) {}

  /**
   * Card `cardId` shows `visibleFraction` (0..1) of itself at `now` (ms).
   * True when this call makes it viewable (once per card per load).
   */
  report (cardId: string, visibleFraction: number, now: number): boolean {
    if (!this.foreground || this.fired.has(cardId)) return false
    if (!(visibleFraction >= this.ratio)) {
      this.since.delete(cardId)
      return false
    }
    const start = this.since.get(cardId)
    if (start === undefined) {
      this.since.set(cardId, now)
      return this.ms <= 0 ? this.fire(cardId) : false
    }
    return now - start >= this.ms ? this.fire(cardId) : false
  }

  /** The cards still in view (as last reported) that have now been in view for the full second. */
  tick (now: number): string[] {
    if (!this.foreground) return []
    const out: string[] = []
    this.since.forEach((start, id) => {
      if (now - start >= this.ms) out.push(id)
    })
    for (const id of out) this.fire(id)
    return out
  }

  /** The app went to the background (every timer stops) or came back. */
  setForeground (foreground: boolean): void {
    this.foreground = foreground
    if (!foreground) this.since.clear()
  }

  /** Whether a card is waiting out its second (the host keeps ticking while one is). */
  pending (): boolean {
    return this.since.size > 0
  }

  /** Whether a card has been viewable this load. */
  isViewable (cardId: string): boolean {
    return this.fired.has(cardId)
  }

  /** A new feed load: every card may count again. */
  reset (): void {
    this.since.clear()
    this.fired.clear()
    this.foreground = true
  }

  private fire (cardId: string): boolean {
    this.since.delete(cardId)
    this.fired.add(cardId)
    return true
  }
}

/** The visible share of a `width` x `height` card of which `visibleWidth` x `visibleHeight` is on screen. */
export function visibleShare (width: number, height: number, visibleWidth: number, visibleHeight: number): number {
  if (!(width > 0) || !(height > 0)) return 0
  const w = Math.min(Math.max(visibleWidth, 0), width)
  const h = Math.min(Math.max(visibleHeight, 0), height)
  return (w * h) / (width * height)
}
