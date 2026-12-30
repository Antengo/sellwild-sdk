package com.sellwild.sdk

import android.os.SystemClock
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import java.io.File

/**
 * Decides whether [SellwildSDK.configure] downloads the config or reuses the
 * one it already has. The same rules apply on iOS
 * (`SellwildConfigLoader.swift`) and in the JavaScript core
 * (`remote-config.ts`):
 *
 *  1. A config downloaded less than [REUSE_MS] ago is returned from memory. An
 *     app that calls `configure` on every screen downloads once.
 *  2. After that the next call downloads again and waits for it, so a change
 *     made by Sellwild reaches an open app within [REUSE_MS] plus one call.
 *  3. Calls made while a download is running share it.
 *  4. Only a good download is kept in memory. After a failed one the call gets
 *     the copy saved on disk, and the next call tries the download again.
 *
 * The parameters are for tests.
 */
internal class SellwildConfigLoader(
    // elapsedRealtime counts time asleep, so an hours-old config never looks
    // recent, and the user cannot change it.
    private val nowMs: () -> Long = { SystemClock.elapsedRealtime() },
    dispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val fetch: (partnerCode: String, slug: String, timeoutMs: Int, platform: String) -> SellwildSDK.Fetched,
) {
    companion object {
        /** How long a downloaded config is reused. Matches the CDN's `max-age`. */
        const val REUSE_MS = 300_000L
    }

    private data class Key(val partnerCode: String, val slug: String)

    /**
     * The timeout is part of the key: a caller never waits longer than it asked
     * to because it joined a more patient download.
     */
    private data class DownloadKey(val key: Key, val timeoutMs: Int)

    /** [fetchMs] is how long its download took, until [takeFetchMs] hands it out. */
    private class Recent(val config: SellwildConfig, val atMs: Long, var fetchMs: Long?)

    private val lock = Any()
    private val recent = HashMap<Key, Recent>()
    private val running = HashMap<DownloadKey, Deferred<SellwildConfig>>()

    /** Changes on [clear]: a download started before it is not kept. */
    private var generation = 0

    // Not the caller's scope: one screen going away must not cancel a download
    // that another one is waiting for.
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)

    @Suppress("LongParameterList") // configure()'s own parameters, and where the copy is saved
    suspend fun load(
        partnerCode: String,
        slug: String,
        timeoutMs: Int,
        useCachedConfigFirst: Boolean,
        cacheDir: File?,
        platform: String,
    ): SellwildConfig {
        val key = Key(partnerCode, slug)
        recentConfig(key)?.let { return it }

        val saved =
            if (useCachedConfigFirst) SellwildSDK.savedConfig(partnerCode, slug, cacheDir) else null
        val download = startOrJoinDownload(DownloadKey(key, timeoutMs), cacheDir, platform)
        // With a saved copy, the download goes on by itself for the next call.
        return saved ?: download.await()
    }

    /**
     * Forget what is in memory, so the next call downloads. A download already
     * running still answers its callers but is not kept. The copy on disk stays.
     */
    fun clear() = synchronized(lock) {
        generation++
        recent.clear()
        running.clear()
    }

    /**
     * How long the download of the config now in memory took, once: null when nothing was
     * downloaded since the last call, so a reused config is not timed again.
     */
    fun takeFetchMs(partnerCode: String, slug: String): Long? = synchronized(lock) {
        recent[Key(partnerCode, slug)]?.let { last -> last.fetchMs.also { last.fetchMs = null } }
    }

    private fun recentConfig(key: Key): SellwildConfig? = synchronized(lock) {
        recent[key]?.takeIf { nowMs() - it.atMs < REUSE_MS }?.config
    }

    private fun startOrJoinDownload(
        key: DownloadKey,
        cacheDir: File?,
        platform: String,
    ): Deferred<SellwildConfig> = synchronized(lock) {
        running[key]?.let { return it }
        download(key, startedIn = generation, cacheDir, platform).also { running[key] = it }
    }

    private fun download(
        key: DownloadKey,
        startedIn: Int,
        cacheDir: File?,
        platform: String,
    ): Deferred<SellwildConfig> = scope.async {
        val (partnerCode, slug) = key.key
        val fetched = fetch(partnerCode, slug, key.timeoutMs, platform)
        val config = SellwildSDK.resolveConfig(
            partnerCode,
            slug,
            fetched.body,
            cacheDir,
            fetched.gone,
            fetched.denied,
        )
        finish(key, startedIn, config, fetched)
        config
    }

    private fun finish(
        key: DownloadKey,
        startedIn: Int,
        config: SellwildConfig,
        fetched: SellwildSDK.Fetched,
    ) {
        // The body was a JSON object, so this config is the download itself
        // and not the saved copy.
        val good = fetched.body != null && config.remoteJson == fetched.body
        synchronized(lock) {
            // Cleared while it ran: not ours to keep.
            if (startedIn != generation) return
            running.remove(key)
            if (good) {
                recent[key.key] = Recent(config, nowMs(), fetched.fetchMs)
            } else if (fetched.gone) {
                recent.remove(key.key)
            }
        }
    }
}
