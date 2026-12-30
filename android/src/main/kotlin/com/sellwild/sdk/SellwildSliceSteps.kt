package com.sellwild.sdk

import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures

/** Where feed events go: the SDK's events queue in the app, a list in tests. Must not throw. */
internal fun interface SellwildEventSink {
    fun send(event: String, action: String?, label: String?, attributes: Map<String, String>)
}

/**
 * Reports a feed failure (spec/FEED-PARITY.md section 9) through logFailure as a warning
 * (FAILURES.md 3): [context] goes as `ctx.<key>` with its null values left out, so it must
 * hold only key names, file names, counts and reasons, never listing text.
 */
@Suppress("LongParameterList") // logFailure's own parameters, passed through
internal fun logFeedWarning(
    code: String,
    component: String,
    message: String,
    context: Map<String, Any?> = emptyMap(),
    httpStatus: Int? = null,
    error: Throwable? = null,
) {
    val ctx = HashMap<String, Any>()
    for ((k, v) in context) if (v != null) ctx[k] = v
    SellwildFailures.log(
        code = code,
        component = component,
        severity = SellwildFailureSeverity.WARN,
        error = error,
        message = message,
        httpStatus = httpStatus,
        context = ctx.ifEmpty { null },
    )
}

/** Small string storage: SharedPreferences in the app, a map in tests. May throw; [SellwildSliceSteps] catches. */
internal interface SellwildKeyValueStore {
    fun getString(key: String): String?
    fun putString(key: String, value: String)
}

/** [SellwildKeyValueStore] over SharedPreferences. */
internal class SellwildPrefsStore(private val prefs: android.content.SharedPreferences) : SellwildKeyValueStore {
    override fun getString(key: String): String? = prefs.getString(key, null)
    override fun putString(key: String, value: String) {
        prefs.edit().putString(key, value).apply()
    }
}

/**
 * The step store and this feed load's picks (spec/FEED-PARITY.md words 4,
 * sections 2.3, 2.6, 3.4, 4.1): where the reader is in each list of slices.
 * A small count per key at `_sw_slice_step:<key>`, read when a load picks
 * its slices and moved one on when a picked slice's first card is viewable,
 * once per slice per load. Mirrors the web widget's `src/utils/sliceSteps.ts`.
 * Storage errors read as 0 and are reported, never thrown.
 */
internal class SellwildSliceSteps(
    private val store: SellwildKeyValueStore?,
) {
    /** The key whose count each picked slice (or numbered file) moves on. */
    private val picked = HashMap<String, String>()

    /** Notes [id] under [key] unless already picked (HashMap.putIfAbsent needs API 24; min is 23). */
    private fun pick(id: String, key: String) {
        if (id !in picked) picked[id] = key
    }

    /** Slices whose view this load has counted already. */
    private val counted = HashSet<String>()

    /** The slices the reader has seen under [key]: a whole number above 0 (what [addStep] writes), else 0. */
    fun readStep(key: String): Long = try {
        val n = SellwildJs.number(store?.getString(PREFIX + key))
        if (n.isFinite() && n > 0 && n == Math.floor(n)) (n % WRAP).toLong() else 0L
    } catch (e: RuntimeException) {
        logFeedWarning(
            SellwildFailureCode.STORAGE_READ_EXCEPTION,
            SellwildFailureComponent.STORAGE,
            "the reader's place in a list of slices could not be read; they start where their id puts them",
            mapOf("op" to "slice_step"),
            error = e,
        )
        0L
    }

    private fun addStep(key: String) {
        try {
            store?.putString(PREFIX + key, ((readStep(key) + 1) % WRAP).toString())
        } catch (e: RuntimeException) {
            logFeedWarning(
                SellwildFailureCode.STORAGE_WRITE_EXCEPTION,
                SellwildFailureComponent.STORAGE,
                "the reader's place in a list of slices could not be stored; their next load starts on the same slice",
                mapOf("op" to "slice_step"),
                error = e,
            )
        }
    }

    /**
     * This load's [n] slices of [ids] under [key], from the reader's place
     * on. No reader id: a random start, no step read or kept.
     */
    fun pickSlices(key: String, ids: List<String>, readerId: String?, n: Int, rng: () -> Double): List<String> {
        if (readerId.isNullOrEmpty()) {
            return SellwildFeedSlices.stepSlices(ids, SellwildFeedSlices.sliceStart(ids.size, null, rng), 0, n)
        }
        val start = SellwildFeedSlices.sliceStart(ids.size, readerId, rng)
        val out = SellwildFeedSlices.stepSlices(ids, start, readStep(key), n)
        synchronized(this) { for (id in out) pick(id, key) }
        return out
    }

    /**
     * The numbered file (1..[files]) a load reads when its slice is not
     * shown: `1 + (sliceStart(files, uid) + step) % files`; [fileId] names it
     * so its cards move the reader on too. No reader id: a random file.
     */
    @Suppress("ReturnCount") // no files, no reader id, then the reader's place
    fun pickNumberedFile(key: String, files: Int, readerId: String?, fileId: (Int) -> String?, rng: () -> Double): Int {
        if (files <= 0) return 1
        if (readerId.isNullOrEmpty()) return 1 + SellwildFeedSlices.sliceStart(files, null, rng)
        val n = 1 + ((SellwildFeedSlices.sliceStart(files, readerId, rng) + readStep(key)) % files).toInt()
        fileId(n)?.let { id -> synchronized(this) { pick(id, key) } }
        return n
    }

    /** A card of slice (or file) [file] was viewable: a picked one's first moves the reader one on. */
    fun noteSeen(file: String) {
        val key = synchronized(this) {
            val key = picked[file]
            if (key == null || !counted.add(file)) return
            key
        }
        addStep(key)
    }

    companion object {
        const val PREFIX = "_sw_slice_step:"
        private const val WRAP = 1_000_000_000L
    }
}
