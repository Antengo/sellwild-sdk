export { SellwildBanner } from './SellwildBanner'
export type { SellwildBannerProps } from './SellwildBanner'

export { SellwildFeed } from './SellwildFeed'
export type { SellwildFeedProps } from './SellwildFeed'

export { SellwildListingCard } from './SellwildListingCard'
export type { SellwildListingCardProps } from './SellwildListingCard'

export { useSellwildListings } from './useSellwildListings'
export type { UseSellwildListingsResult, UseSellwildListingsOptions } from './useSellwildListings'

// Imperative native setters (runtime, session-scoped).
export { setGeo, setExternalUserIds, prewarm, configure } from './commands'

// Re-export core types for convenience
export type {
  SellwildConfig,
  PartialSellwildConfig,
  SellwildListing,
  SellwildListingsResponse,
  SellwildPhoto,
  SellwildUser,
  PrebidServerConfig,
  SellwildGeo,
  SellwildEid,
  SellwildEidUid,
  AdSize,
  AdPlacement,
  AdPlacementType,
  FeedSession,
  FeedStorage,
  FeedCardLook,
  SellwildFeedOptions,
  SellwildFeedResult,
} from '@sellwild/sdk-core'

export {
  buildConfig,
  buildConfigWithRemote,
  currencyToSymbol,
  fetchRemoteConfig,
  clearRemoteConfigCache,
  loadSellwildFeed,
  memoryStorage,
} from '@sellwild/sdk-core'

export type { ConfigureOptions } from '@sellwild/sdk-core'

// Stamp every analytics event with the host platform. Runs once on module load
// so any code path that reaches the shared core `eventQueue` is attributed to
// react-native (merged into `attributes.platform` alongside `sdkVersion`).
import { eventQueue } from '@sellwild/sdk-core'
eventQueue.setPlatform('react-native')
// Likewise every clientFailure event with client `react-native`: ./failures
// sets it in core's failure context when it loads.
import './failures'
