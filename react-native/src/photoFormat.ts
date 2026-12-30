import { Platform } from 'react-native'
import { createFetchFetcher, webpFetcher, type FeedFetcher } from '@sellwild/sdk-core'

/**
 * Whether React Native's `Image` draws AVIF. Not on Android: its image library
 * (Fresco) reads AVIF from 3.6.0 on, and React Native 0.74 has 3.1.3. On iOS
 * the system reads it, from iOS 16 on.
 */
export function drawsAvif(os: string, version: unknown): boolean {
  return os === 'ios' && parseInt(String(version), 10) >= 16
}

/** The feed's fetcher (`fetcher`, else the default one), for files with photos `Image` can draw here. */
export function photoFetcher(fetcher: FeedFetcher = createFetchFetcher()): FeedFetcher {
  return drawsAvif(Platform.OS, Platform.Version) ? fetcher : webpFetcher(fetcher)
}
