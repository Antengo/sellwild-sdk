package com.sellwild.sdk

import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import java.io.File

/**
 * Last-known-good remote config, persisted so a failed config fetch (offline,
 * timeout, non-2xx, bad JSON) can fall back to the previous payload instead of
 * bare defaults — defaults carry no ad zones, so the feed would show no ads.
 *
 * One file per `partnerCode` + `slug` holding the raw CDN body verbatim. There
 * is no TTL: a stale config beats none. Every function takes the cache
 * directory as a parameter (production passes [directory] of the app's private
 * files dir; JVM tests pass a temp dir) and never throws: an I/O error is
 * reported as storage.read.exception / storage.write.exception (warn) and reads
 * as no cache. A missing file is not an error.
 */
internal object SellwildConfigCache {

    private const val DIR_NAME = "sellwild"
    private const val MAX_PART_LENGTH = 64

    /** The cache directory under the app's private files dir. Not created here. */
    fun directory(filesDir: File): File = File(filesDir, DIR_NAME)

    /**
     * Make [value] safe as a filename component: anything outside
     * `[A-Za-z0-9_-]` becomes `_` (so no path separators or dots survive), and
     * the result is length-capped.
     */
    fun sanitize(value: String): String =
        value.replace(Regex("[^A-Za-z0-9_-]"), "_").take(MAX_PART_LENGTH)

    /**
     * `config-<partner>-<slug>-<hash>.json`. The readable parts are sanitized;
     * the trailing hash of the RAW key keeps two keys that sanitize to the same
     * text (`a-b` + `c` vs `a` + `b-c`, or `a/b` vs `a_b`) in separate files, so
     * one partner's config is never served for another.
     */
    fun fileName(partnerCode: String, slug: String): String {
        // String.hashCode is specified by the language, so it is stable across
        // launches and devices.
        val hash = Integer.toHexString("$partnerCode/$slug".hashCode())
        return "config-${sanitize(partnerCode)}-${sanitize(slug)}-$hash.json"
    }

    /** The cached body for this key, or null when absent, blank or unreadable. */
    fun read(dir: File, partnerCode: String, slug: String): String? =
        runCatching {
            val file = File(dir, fileName(partnerCode, slug))
            if (file.isFile) file.readText().takeIf { it.isNotBlank() } else null
        }.onFailure { report(SellwildFailureCode.STORAGE_READ_EXCEPTION, it) }.getOrNull()

    /**
     * Persist [body] for this key, creating [dir] on demand. Written to a temp
     * file and renamed into place so a reader never sees a half-written file.
     * Returns true when the body was stored.
     */
    fun write(dir: File, partnerCode: String, slug: String, body: String): Boolean {
        var tmp: File? = null
        val stored = runCatching {
            if (!dir.isDirectory) dir.mkdirs()
            val target = File(dir, fileName(partnerCode, slug))
            // Throws (→ false) when the directory could not be created.
            val file = File.createTempFile("config-", ".tmp", dir).also { tmp = it }
            file.writeText(body)
            // False (not an error) when the target cannot be replaced, e.g. it is a directory.
            file.renameTo(target)
        }.onFailure { report(SellwildFailureCode.STORAGE_WRITE_EXCEPTION, it) }.getOrDefault(false)
        if (!stored) tmp?.delete()
        return stored
    }

    /**
     * Delete the cached body for this partner + slug, if any, and its 403 count. Never
     * throws: File.delete reports a failure as false (it throws only under a Java
     * SecurityManager, which Android does not have).
     */
    fun delete(dir: File, partnerCode: String, slug: String): Boolean {
        clearDenied(dir, partnerCode, slug)
        return File(dir, fileName(partnerCode, slug)).delete()
    }

    // 403 answers in a row for this partner + slug, kept beside the body so the
    // count survives a relaunch. See SellwildSDK.DENIED_ANSWERS_BEFORE_GONE.

    private fun deniedFile(dir: File, partnerCode: String, slug: String) =
        File(dir, fileName(partnerCode, slug) + ".denied")

    /**
     * Count one more 403 and return the new total. Returns 1 when the count
     * cannot be read or saved (reported as storage.write.exception), so a broken
     * disk never deletes a saved config.
     */
    fun recordDenied(dir: File, partnerCode: String, slug: String): Int =
        runCatching {
            if (!dir.isDirectory) dir.mkdirs()
            val file = deniedFile(dir, partnerCode, slug)
            val previous = if (file.isFile) file.readText().trim().toIntOrNull() ?: 0 else 0
            val count = if (previous == Int.MAX_VALUE) previous else previous.coerceAtLeast(0) + 1
            file.writeText(count.toString())
            count
        }.onFailure { report(SellwildFailureCode.STORAGE_WRITE_EXCEPTION, it) }.getOrDefault(1)

    /** Start the 403 count over. Never throws, for the reason [delete] gives. */
    fun clearDenied(dir: File, partnerCode: String, slug: String) {
        deniedFile(dir, partnerCode, slug).delete()
    }

    private fun report(code: String, error: Throwable) = SellwildFailures.log(
        code = code,
        component = SellwildFailureComponent.STORAGE,
        severity = SellwildFailureSeverity.WARN,
        error = error,
        context = mapOf("op" to "config_cache"),
    )
}
