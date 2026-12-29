import { NativeModules } from 'react-native'
import { configure as coreConfigure, setRemoteConfigLoader } from '@sellwild/sdk-core'
import type { SellwildConfig, SellwildEid, SellwildGeo } from '@sellwild/sdk-core'
import { toNativeConfig } from './nativeConfig'

// Imperative bridge to the native Sellwild method module. The ad surface is
// otherwise view-manager-only (config flows as a prop on <SellwildBanner> /
// <SellwildFeed>); this file exposes the session-scoped native setters.
const SellwildRNModule = NativeModules.SellwildRNModule as
  | {
      setGeo?: (geo: Record<string, unknown>) => void
      setExternalUserIds?: (eids: SellwildEid[]) => void
      prewarm?: (config: Record<string, unknown>) => void
      remoteConfigJson?: (
        partnerCode: string,
        slug: string,
        timeoutMs: number,
        useCachedConfigFirst: boolean,
      ) => Promise<string | null>
      clearRemoteConfigCache?: () => void
    }
  | undefined

// Let the native SDK find the config, so React Native apps reuse, refresh and
// save it exactly as native apps do. Without the native module, the core falls
// back to its own download.
const remoteConfigJson = SellwildRNModule?.remoteConfigJson
if (remoteConfigJson) {
  setRemoteConfigLoader({
    load: (partnerCode, slug, { timeout, useCachedConfigFirst }) =>
      remoteConfigJson(partnerCode, slug, timeout, useCachedConfigFirst),
    clear: () => SellwildRNModule?.clearRemoteConfigCache?.(),
  })
}

/**
 * Set or update partner-supplied geo at runtime (OpenRTB `device.geo`) for
 * native Prebid auctions, and seed the shared native geo store read by other
 * surfaces (e.g. the listings feed). Pass `null` to clear.
 *
 * Prefer `config.geo` for the value known at configure time; use `setGeo` when
 * location resolves or changes mid-session. No-op if the native module isn't
 * linked (e.g. before autolinking, or on an unsupported platform).
 */
export function setGeo(geo: SellwildGeo | null): void {
  // Native maps an empty object to "clear", so send {} for null.
  SellwildRNModule?.setGeo?.((geo ?? {}) as Record<string, unknown>)
}

/**
 * Set partner-supplied external/extended user IDs, emitted as OpenRTB
 * `user.ext.eids` on every native Prebid auction. Pass `[]` to clear.
 *
 * Re-set on each launch (Prebid Mobile does not persist eids across restarts).
 * No-op if the native module isn't linked.
 */
export function setExternalUserIds(eids: SellwildEid[]): void {
  SellwildRNModule?.setExternalUserIds?.(eids ?? [])
}

/**
 * Pre-initialize the native ad stack (Prebid + ad server SDK) before the first
 * `<SellwildBanner>`/`<SellwildFeed>` mounts, so the first impression doesn't
 * incur cold-start init latency and fall back to server-only demand.
 *
 * Since 1.8.0 `configure()` calls this automatically, so it's only needed for
 * configs built another way (e.g. `buildConfig`). Idempotent, and a no-op if the
 * native module isn't linked.
 */
export function prewarm(config: SellwildConfig): void {
  SellwildRNModule?.prewarm?.(toNativeConfig(config))
}

/**
 * Fetch the partner's CDN config (see core `configure`) and pre-warm the native
 * ad stack with it, so the first ad view doesn't pay SDK init latency. Matches
 * native iOS / Android `configure()`, which pre-warm too.
 */
export async function configure(
  ...args: Parameters<typeof coreConfigure>
): Promise<SellwildConfig> {
  const config = await coreConfigure(...args)
  prewarm(config)
  return config
}
