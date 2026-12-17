// Small string storage for the feed: the reader id and the slice steps.
// Injected, so core stays platform-free: AsyncStorage, localStorage, an MMKV
// wrapper or anything with getItem / setItem fits. Calls may be sync or async
// and may throw; the callers catch and report.

export interface FeedStorage {
  getItem (key: string): string | null | undefined | Promise<string | null | undefined>
  setItem (key: string, value: string): void | Promise<void>
}

/** A storage that lives as long as the JS runtime: the fallback when the host gives none. */
export function memoryStorage (): FeedStorage {
  const items = new Map<string, string>()
  return {
    getItem: (key) => (items.has(key) ? items.get(key) as string : null),
    setItem: (key, value) => { items.set(key, value) },
  }
}

/** One memory storage per runtime, so a host with no storage still keeps one reader id and its steps until the app restarts. */
export const sharedMemoryStorage: FeedStorage = memoryStorage()
