import { describe, expect, it, vi } from 'vitest'
import { Platform } from 'react-native'
import type { FeedFetcher } from '@sellwild/sdk-core'
import { drawsAvif, photoFetcher } from '../src/photoFormat'

const FEED = 'https://cache.sellwild.com/listings-img-data-sm-avif-example'
const WEBP = 'https://cache.sellwild.com/listings-img-data-sm-example'

describe('drawsAvif', () => {
  it.each([
    ['ios', '17.4', true],
    ['ios', '16.0', true],
    ['ios', '15.8.3', false],
    ['android', 36, false],
    ['android', 30, false],
    ['ios', undefined, false],
  ])('%s %s: %s', (os, version, out) => expect(drawsAvif(os, version)).toBe(out))
})

describe('photoFetcher', () => {
  const asked = async (os: 'ios' | 'android', version: string | number): Promise<string> => {
    Platform.OS = os
    ;(Platform as { Version: string | number }).Version = version
    const inner = vi.fn<FeedFetcher>(() => Promise.resolve({ kind: 'timeout' }))
    await photoFetcher(inner)(FEED, 1000, false)
    return inner.mock.calls[0][0]
  }

  it('asks for the WebP feed on every Android and on iOS 15, and the AVIF one from iOS 16 on', async () => {
    expect(await asked('android', 36)).toBe(WEBP)
    expect(await asked('ios', '15.8')).toBe(WEBP)
    expect(await asked('ios', '16.4')).toBe(FEED)
  })
})
