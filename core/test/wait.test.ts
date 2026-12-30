// Waiting with an end (src/feed/wait.ts): the signal a dropped load listens
// to, and promises with a time limit.

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { FeedDrop, untilDropped, within } from '../src'

const pending = () => new Promise<string>(() => {})
const settled = async (p: Promise<unknown>) => {
  let out: unknown = 'pending'
  void p.then((v) => { out = v }, (e: unknown) => { out = e })
  await vi.advanceTimersByTimeAsync(0)
  return out
}

beforeEach(() => { vi.useFakeTimers() })
afterEach(() => { expect(vi.getTimerCount()).toBe(0) })

describe('FeedDrop', () => {
  it('tells each listener once, and not one that was taken off', () => {
    const drop = new FeedDrop()
    const kept = vi.fn()
    const removed = vi.fn()
    drop.addEventListener('abort', kept)
    drop.addEventListener('abort', removed)
    drop.removeEventListener('abort', removed)
    expect(drop.aborted).toBe(false)
    drop.abort()
    drop.abort()
    expect(drop.aborted).toBe(true)
    expect(kept).toHaveBeenCalledTimes(1)
    expect(removed).not.toHaveBeenCalled()
  })

  it('goes off with its parent, a real AbortSignal too, and leaves nothing on it', () => {
    const controller = new AbortController()
    const off = vi.spyOn(controller.signal, 'removeEventListener')
    const child = new FeedDrop(controller.signal)
    const released = new FeedDrop(controller.signal)
    released.release()
    controller.abort()
    expect(child.aborted).toBe(true)
    expect(released.aborted).toBe(false)
    expect(off).toHaveBeenCalledTimes(2)
    expect(new FeedDrop(controller.signal).aborted).toBe(true)
  })

  it('does not take its parent down with it', () => {
    const parent = new FeedDrop()
    new FeedDrop(parent).abort()
    expect(parent.aborted).toBe(false)
  })
})

describe('within', () => {
  it('gives the value in time, and late() at the limit', async () => {
    expect(await settled(within(Promise.resolve('v'), 100, () => 'late'))).toBe('v')
    const slow = within(pending(), 100, () => 'late')
    await vi.advanceTimersByTimeAsync(99)
    expect(await settled(slow)).toBe('pending')
    await vi.advanceTimersByTimeAsync(1)
    expect(await settled(slow)).toBe('late')
  })

  it('a value that comes after the limit changes nothing', async () => {
    let give!: (v: string) => void
    const late = vi.fn(() => 'late')
    const p = within(new Promise<string>((resolve) => { give = resolve }), 100, late)
    await vi.advanceTimersByTimeAsync(100)
    give('v')
    expect(await settled(p)).toBe('late')
    expect(late).toHaveBeenCalledTimes(1)
  })

  it('a signal clears the timer', async () => {
    const drop = new FeedDrop()
    const late = vi.fn(() => 'late')
    const p = within(pending(), 100, late, drop)
    drop.abort()
    expect(vi.getTimerCount()).toBe(0)
    await vi.advanceTimersByTimeAsync(200)
    expect(await settled(p)).toBe('pending')
    expect(late).not.toHaveBeenCalled()
    expect(await settled(within(Promise.resolve('v'), 100, late, new FeedDrop()))).toBe('v')
  })
})

describe('untilDropped', () => {
  it('gives the value or the rejection, or what it was told once dropped', async () => {
    const drop = new FeedDrop()
    expect(await settled(untilDropped(Promise.resolve('v'), drop, 'dropped'))).toBe('v')
    const boom = new Error('boom')
    expect(await settled(untilDropped(Promise.reject(boom), drop, 'dropped'))).toBe(boom)
    const waiting = untilDropped(pending(), drop, 'dropped')
    expect(await settled(waiting)).toBe('pending')
    drop.abort()
    expect(await settled(waiting)).toBe('dropped')
    expect(await settled(untilDropped(Promise.resolve('v'), drop, 'dropped'))).toBe('dropped')
  })
})
