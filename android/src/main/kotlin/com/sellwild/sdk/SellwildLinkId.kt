package com.sellwild.sdk

import android.content.Context
import android.content.SharedPreferences

/**
 * Whether sellwild.com links may carry the install ID, `sw_wuid` (spec/FEED-PARITY.md section 5,
 * rule 6): not for a person who refused tracking in the phone's settings or the app's consent
 * form. Until the phone has answered, links go without it.
 */
internal object SellwildLinkId {

    /** What the phone's advertising ID setting says. */
    enum class AdTracking { OK, REFUSED, UNKNOWN }

    private val playServices: (Context) -> AdTracking = { SellwildGrowthCode.adTracking(it) }

    @Volatile private var app: Context? = null

    @Volatile private var adTracking = AdTracking.UNKNOWN

    /** Asks Play Services, off the main thread. Tests replace it. */
    @Volatile
    internal var adTrackingSource: (Context) -> AdTracking = playServices

    /** Asks the phone again: at the SDK's start, and each time the reader comes back to the app. Blocks. */
    fun ask(context: Context? = app): Boolean {
        val asked = context?.applicationContext ?: return false
        app = asked
        adTracking = adTrackingSource(asked)
        return isAllowed()
    }

    /** [uid] for a link, or null when links may not carry it. */
    fun of(uid: String?): String? = uid.takeIf { isAllowed() }

    private fun isAllowed(): Boolean {
        val context = app ?: return false
        // The default preferences, where the IAB says a consent form keeps its answers.
        val form = context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE)
        return isAllowed(adTracking, read(form, "IABTCF_gdprApplies"), read(form, "IABTCF_PurposeConsents"))
    }

    /** As text: the IAB says a number for one and text for the other, and not every form keeps to it. */
    private fun read(prefs: SharedPreferences, key: String): String? = prefs.all[key]?.toString()

    /**
     * The rule for the advertising ID in ad requests: purpose 1 (keep and read data on the device)
     * allowed, or not answered where GDPR does not apply.
     */
    fun isAllowed(adTracking: AdTracking, gdprApplies: String?, purposeConsents: String?): Boolean =
        adTracking == AdTracking.OK && when (purposeConsents?.firstOrNull()) {
            '1' -> true
            null -> gdprApplies != "1"
            else -> false
        }

    /** Forgets the phone's answer. Tests only. */
    internal fun resetForTests() {
        app = null
        adTracking = AdTracking.UNKNOWN
        adTrackingSource = playServices
    }
}
