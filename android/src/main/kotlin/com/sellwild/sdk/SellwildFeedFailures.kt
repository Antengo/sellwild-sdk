package com.sellwild.sdk

/** Where feed events go: the SDK's events queue in the app, a list in tests. Must not throw; callers guard anyway. */
internal fun interface SellwildEventSink {
    fun send(event: String, action: String?, label: String?, attributes: Map<String, String>)
}

/**
 * The one way feed code reports a failure: a `clientFailure` event (the web
 * widget's docs/LOGFAILURE.md section 4 shape; spec/FEED-PARITY.md section 9).
 * Never throws, never prints. Per reporter (one per feed load): each code is
 * sent at most [MAX_PER_CODE] times and at most [MAX_EVENTS] in all, so a
 * broken storage or network cannot flood the queue.
 */
internal class SellwildFailureReporter(
    private val sink: SellwildEventSink?,
    private val partnerCode: String?,
) {
    private val sentByCode = HashMap<String, Int>()
    private var sent = 0

    fun report(
        code: String,
        component: String,
        severity: String,
        message: String,
        context: Map<String, Any?> = emptyMap(),
        httpStatus: Int? = null,
    ) {
        try {
            val sink = sink ?: return
            synchronized(this) {
                val n = sentByCode[code] ?: 0
                if (n >= MAX_PER_CODE || sent >= MAX_EVENTS) return
                sentByCode[code] = n + 1
                sent++
            }
            sink.send(EVENT, code, component, attributes(partnerCode, severity, message, context, httpStatus))
        } catch (_: Throwable) {
            // Reporting must never take the feed down.
        }
    }

    companion object {
        const val EVENT = "clientFailure"
        const val CLIENT = "android"
        const val MAX_PER_CODE = 3
        const val MAX_EVENTS = 20
        private const val MAX_MSG = 300
        private const val CTX = "ctx."

        /**
         * The event's attributes: `code`, `client`, `clientVersion`,
         * `severity`, `msg`, `httpStatus`, and `ctx.<key>` per context value.
         * Every value is a string; empty ones are left out.
         */
        fun attributes(
            partnerCode: String?,
            severity: String,
            message: String,
            context: Map<String, Any?> = emptyMap(),
            httpStatus: Int? = null,
        ): Map<String, String> {
            val out = LinkedHashMap<String, String>()
            fun put(k: String, v: String?) { if (!v.isNullOrEmpty()) out[k] = v }
            put("code", partnerCode)
            put("client", CLIENT)
            put("clientVersion", SellwildSDK.SDK_VERSION)
            put("severity", severity)
            put("msg", message.take(MAX_MSG))
            put("httpStatus", httpStatus?.toString())
            for ((k, v) in context.toSortedMap()) put(CTX + k, v?.toString())
            return out
        }
    }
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
    private val reporter: SellwildFailureReporter,
) {
    /** The key whose count each picked slice (or numbered file) moves on. */
    private val picked = HashMap<String, String>()

    /** Slices whose view this load has counted already. */
    private val counted = HashSet<String>()

    /** The slices the reader has seen under [key]: a whole number above 0, else 0. */
    fun readStep(key: String): Long = try {
        val n = SellwildJs.number(store?.getString(PREFIX + key))
        if (n.isFinite() && n > 0 && n == Math.floor(n)) n.toLong() else 0L
    } catch (t: Throwable) {
        reporter.report(
            "storage.read.exception", "storage", "warn",
            "the reader's place in a list of slices could not be read; they start where their id puts them",
            mapOf("op" to "slice_step", "error" to t.javaClass.simpleName),
        )
        0L
    }

    private fun addStep(key: String) {
        try {
            store?.putString(PREFIX + key, ((readStep(key) + 1) % WRAP).toString())
        } catch (t: Throwable) {
            reporter.report(
                "storage.write.exception", "storage", "warn",
                "the reader's place in a list of slices could not be stored; their next load starts on the same slice",
                mapOf("op" to "slice_step", "error" to t.javaClass.simpleName),
            )
        }
    }

    /**
     * This load's [n] slices of [ids] under [key], from the reader's place
     * on. No reader id: a random start, no step read or kept.
     */
    fun pickSlices(key: String, ids: List<String>, readerId: String?, n: Int, rng: () -> Double): List<String> {
        if (readerId.isNullOrEmpty()) return SellwildFeedSlices.stepSlices(ids, SellwildFeedSlices.sliceStart(ids.size, null, rng), 0, n)
        val out = SellwildFeedSlices.stepSlices(ids, SellwildFeedSlices.sliceStart(ids.size, readerId, rng), readStep(key), n)
        synchronized(this) { for (id in out) picked.putIfAbsent(id, key) }
        return out
    }

    /**
     * The numbered file (1..[files]) a load reads when its slice is not
     * shown: `1 + (sliceStart(files, uid) + step) % files`; [fileId] names it
     * so its cards move the reader on too. No reader id: a random file.
     */
    fun pickNumberedFile(key: String, files: Int, readerId: String?, fileId: (Int) -> String?, rng: () -> Double): Int {
        if (files <= 0) return 1
        if (readerId.isNullOrEmpty()) return 1 + SellwildFeedSlices.sliceStart(files, null, rng)
        val n = 1 + ((SellwildFeedSlices.sliceStart(files, readerId, rng) + readStep(key)) % files).toInt()
        fileId(n)?.let { id -> synchronized(this) { picked.putIfAbsent(id, key) } }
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
