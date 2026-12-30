package com.sellwild.sdk.guards

import android.app.ApplicationExitInfo
import com.sellwild.sdk.failures.SellwildFailureCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Which earlier process exits are reported (FAILURES.md 18.2), on recorded ApplicationExitInfo shapes. */
class ExitReasonsTest {

    // The head of a real ANR dump (traces.txt format): the main thread first, then others.
    private val anr = """
        ----- pid 4321 at 2026-10-30 10:00:00 -----
        Cmd line: com.example.acme

        "main" prio=5 tid=1 Blocked
          | group="main" sCount=1 ucsCount=0 flags=1 obj=0x72a3f6d8 self=0xb400007a1c210be0
          at com.sellwild.sdk.SellwildFeedView.load(SellwildFeedView.kt:262)
          - waiting to lock <0x0a1b2c3d> (a java.lang.Object) held by thread 12
          at com.sellwild.sdk.SellwildFeedView.refresh(SellwildFeedView.kt:318)
          at android.os.Handler.dispatchMessage(Handler.java:106)

        "OkHttp Dispatcher" prio=5 tid=12 Native
          at java.net.SocketInputStream.socketRead0(Native method)
    """.trimIndent()

    private fun record(reason: Int, at: Long, description: String? = null, trace: String? = null) =
        ExitRecord(reason, at, description, trace)

    private fun decide(records: List<ExitRecord>, lastSeen: Long?, now: Long = 1_000, sdkInt: Int = 34) =
        ExitReasons.decide(records, lastSeen, now, sdkInt)

    @Test
    fun `with no last exit kept, those of the last 24 hours are reported`() {
        val day = 24 * 60 * 60 * 1000L
        val now = 10 * day

        val decision = decide(
            listOf(
                record(ExitReasons.REASON_ANR, now - day, "a day ago", anr),
                record(ExitReasons.REASON_ANR, now - day + 1, "just inside", anr),
                record(ExitReasons.REASON_ANR, now - 1, "now", anr),
            ),
            lastSeen = null,
            now = now,
        )

        assertEquals(listOf("ANR: just inside", "ANR: now"), decision.reports.map { it.message })
        assertEquals(now - 1, decision.lastSeen)
        assertEquals(ExitReasons.Decision(emptyList(), null), decide(emptyList(), null))
    }

    @Test
    fun `only exits newer than the last one seen are reported, oldest first`() {
        val decision = decide(
            listOf(
                record(ExitReasons.REASON_ANR, 300, "user request after error: Input dispatching timed out", anr),
                record(ExitReasons.REASON_CRASH_NATIVE, 200, "signal 11", "libart.so com.sellwild.sdk.SellwildAdView"),
                record(ExitReasons.REASON_CRASH_NATIVE, 150, "signal 6", "libart.so com.sellwild.sdk.SellwildAdView"),
            ),
            lastSeen = 150,
        )

        val codes = decision.reports.map { it.code }
        assertEquals(listOf(SellwildFailureCode.SDK_CRASH_EXCEPTION, SellwildFailureCode.SDK_HANG_TIMEOUT), codes)
        assertEquals(300L, decision.lastSeen)
        val crash = decision.reports[0]
        assertEquals("fatal", crash.severity)
        assertEquals("native crash: signal 11", crash.message)
        assertNull("a native trace has no Java frames to send", crash.stack)
        val hang = decision.reports[1]
        assertEquals("error", hang.severity)
        assertEquals("ANR: user request after error: Input dispatching timed out", hang.message)
        assertEquals(
            "com.sellwild.sdk.SellwildFeedView.load(SellwildFeedView.kt:262)\n" +
                "com.sellwild.sdk.SellwildFeedView.refresh(SellwildFeedView.kt:318)\n" +
                "android.os.Handler.dispatchMessage(Handler.java:106)",
            hang.stack,
        )
    }

    @Test
    fun `an exit that is not ours to report only moves the last one seen`() {
        val named = "com.sellwild.sdk.SellwildAdView"
        val decision = decide(
            listOf(
                record(ApplicationExitInfo.REASON_LOW_MEMORY, 200),
                record(ApplicationExitInfo.REASON_LOW_MEMORY, 300, named, anr),
                // Android keeps no trace of a Java crash, and its description names nobody for sure.
                record(ApplicationExitInfo.REASON_CRASH, 400, "crash at $named", anr),
                record(13, 500, named, anr),
            ),
            lastSeen = 150,
        )

        assertEquals(ExitReasons.Decision(emptyList(), 500L), decision)
    }

    @Test
    fun `a native crash counts when its trace names Sellwild, on Android 12 and up`() {
        val ours = record(ExitReasons.REASON_CRASH_NATIVE, 2, " ", "\u0001\u0002 com.sellwild.prebid.mobile")
        val theirs = record(ExitReasons.REASON_CRASH_NATIVE, 3, "signal 11 in com.sellwild.sdk", "libother.so")
        val noTrace = record(ExitReasons.REASON_CRASH_NATIVE, 4, "signal 11 in com.sellwild.sdk")

        val exits = listOf(ours, theirs, noTrace)
        assertEquals(listOf("native crash"), decide(exits, 1, sdkInt = 31).reports.map { it.message })
        assertEquals(ExitReasons.Decision(emptyList(), 4L), decide(exits, 1, sdkInt = 30))
    }

    @Test
    fun `an ANR counts only when the main thread holds a Sellwild frame`() {
        val asleep = """
            DALVIK THREADS (2):
            "main" prio=5 tid=1 Native
              at com.example.Main.run(Main.kt:1)

            "sellwild-guards" prio=5 tid=12 Waiting
              at com.sellwild.sdk.SellwildEventQueue.run(SellwildEventQueue.kt:9)
        """.trimIndent()
        val mentioned = "\"main\" prio=5 tid=1 Blocked\n" +
            "  - waiting to lock <0x1> (a com.sellwild.sdk.SellwildFeedView)\n  at com.example.Main.run(Main.kt:1)"
        val otherMain = "\"main-pool\" tid=2\n  at com.sellwild.sdk.F.f(F.kt:1)"

        val decision = decide(
            listOf(asleep, mentioned, otherMain).mapIndexed { i, t ->
                record(ExitReasons.REASON_ANR, i + 2L, "in com.sellwild.sdk.F", t)
            } + record(ExitReasons.REASON_ANR, 9, "com.sellwild.sdk.F and no trace"),
            lastSeen = 1,
        )

        assertEquals(ExitReasons.Decision(emptyList(), 9L), decision)
    }

    @Test
    fun `mainFrames reads the main thread wherever it stands, at most 30 frames`() {
        assertNull(ExitReasons.mainFrames(null))
        assertNull(ExitReasons.mainFrames("com.sellwild only"))
        assertNull(ExitReasons.mainFrames("\"main\"\n  at com.example.A.b(A.kt:1)"))
        val listed = "\"other\"\n  at com.example.A.b(A.kt:1)\n\nDALVIK THREADS (2):\n\"main\" tid=1\r\n" +
            "  at com.sellwild.sdk.F.f(F.kt:1)\r\n\r\n\"last\"\n  at com.example.C.d(C.kt:1)"
        assertEquals("com.sellwild.sdk.F.f(F.kt:1)", ExitReasons.mainFrames(listed))
        val deep = "\"main\"\n" + (1..40).joinToString("\n") { "  at com.sellwild.sdk.F.f$it(F.kt:$it)" }
        assertEquals(30, checkNotNull(ExitReasons.mainFrames(deep)).lines().size)
        val late = "\"main\"\n" + (1..40).joinToString("\n") { "  at com.example.F.f$it(F.kt:$it)" } +
            "\n  at com.sellwild.sdk.F.f(F.kt:1)"
        val sent = checkNotNull(ExitReasons.mainFrames(late))
        assertEquals("ours is past the 30 sent, and still at fault", 30, sent.lines().size)
    }
}
