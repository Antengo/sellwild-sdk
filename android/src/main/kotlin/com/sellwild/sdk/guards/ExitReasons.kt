package com.sellwild.sdk.guards

import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureSeverity

/** One ApplicationExitInfo, as the pure decision reads it. */
internal data class ExitRecord(
    val reason: Int,
    val timestamp: Long,
    val description: String?,
    val trace: String?,
)

/** One clientFailure the exits produce. */
internal data class ExitReport(
    val code: String,
    val severity: String,
    val message: String,
    val stack: String?,
)

/**
 * Which past process exits to report (contracts/FAILURES.md 18.2). Pure: the shell
 * ([SellwildGuards]) reads ApplicationExitInfo and the last timestamp seen, and stores
 * [Decision.lastSeen].
 */
internal object ExitReasons {
    // ApplicationExitInfo.REASON_* (API 30), copied so this stays pure and testable. Not
    // REASON_CRASH: Android keeps no trace of a Java crash, and its description does not say
    // whose code it was. Not REASON_LOW_MEMORY: Android ends background apps to free memory
    // all the time, so it is a normal exit.
    const val REASON_CRASH_NATIVE = 5
    const val REASON_ANR = 6

    /** The first Android that keeps a trace of a native crash (12). */
    private const val NATIVE_TRACE_SDK = 31

    /** How far back the first run after an install or update looks, in ms: 24 hours. */
    private const val FIRST_LOOK_BACK_MS = 24 * 60 * 60 * 1000L

    private const val SDK_PACKAGE = "com.sellwild"
    private const val MAIN_THREAD = "\"main\""
    private const val MAX_FRAMES = 30

    data class Decision(val reports: List<ExitReport>, val lastSeen: Long?)

    /**
     * The reports for [records] newer than [lastSeen], oldest first, and the newest timestamp
     * seen. With no [lastSeen] (the first run with this SDK) it looks back 24 hours from [now],
     * so the first exit is not lost and older ones are not blamed on the SDK. [sdkInt] is the
     * device's API level.
     */
    fun decide(records: List<ExitRecord>, lastSeen: Long?, now: Long, sdkInt: Int): Decision {
        val newest = (records.map { it.timestamp } + listOfNotNull(lastSeen)).maxOrNull()
        val since = lastSeen ?: (now - FIRST_LOOK_BACK_MS)
        val reports = records.filter { it.timestamp > since }
            .sortedBy { it.timestamp }
            .mapNotNull { report(it, sdkInt) }
        return Decision(reports, newest)
    }

    private fun report(record: ExitRecord, sdkInt: Int): ExitReport? {
        val detail = record.description?.takeIf { it.isNotBlank() }
        fun message(what: String) = listOfNotNull(what, detail).joinToString(": ")
        return when (record.reason) {
            REASON_ANR -> mainFrames(record.trace)?.let { frames ->
                ExitReport(SellwildFailureCode.SDK_HANG_TIMEOUT, SellwildFailureSeverity.ERROR, message("ANR"), frames)
            }
            REASON_CRASH_NATIVE -> if (sdkInt >= NATIVE_TRACE_SDK && record.trace.orEmpty().contains(SDK_PACKAGE)) {
                ExitReport(
                    SellwildFailureCode.SDK_CRASH_EXCEPTION,
                    SellwildFailureSeverity.FATAL,
                    message("native crash"),
                    null
                )
            } else {
                null
            }
            else -> null
        }
    }

    /**
     * The frames of the `main` thread in an ANR [trace] when one of them is a Sellwild frame,
     * `at ` dropped, at most 30. Null otherwise: a Sellwild thread that only slept while the
     * app hung is not at fault.
     */
    fun mainFrames(trace: String?): String? {
        val frames = trace.orEmpty().lineSequence()
            .dropWhile { !it.startsWith(MAIN_THREAD) }
            .takeWhile { it.isNotBlank() }
            .map { it.trim() }
            .filter { it.startsWith("at ") }
            .map { it.removePrefix("at ") }
            .toList()
        if (frames.none { it.startsWith("$SDK_PACKAGE.") }) return null
        return frames.take(MAX_FRAMES).joinToString("\n")
    }
}
