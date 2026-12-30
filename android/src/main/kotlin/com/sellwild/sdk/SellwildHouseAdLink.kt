package com.sellwild.sdk

import android.content.Context
import androidx.browser.customtabs.CustomTabsIntent
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures

/** Opens a house ad's click URL in Custom Tabs. */
internal object SellwildHouseAdLink {

    /**
     * http/https only: the click URL is remote CMS config; never hand an
     * arbitrary scheme (intent:/market:/deep link) to an ACTION_VIEW intent.
     */
    fun open(context: Context, zoneId: String?, url: String?) {
        val uri = SellwildSafeUrl.external(url)
        if (uri == null) {
            // No click URL configured is not a failure; one that is not http(s) is.
            if (!url.isNullOrEmpty()) {
                log(SellwildFailureCode.HOUSE_OPEN_URL_INVALID, zoneId, "the house ad click URL is not http(s)")
            }
            return
        }
        try {
            CustomTabsIntent.Builder().build().launchUrl(context, uri)
        } catch (e: Throwable) {
            // No browser, or the context cannot start an activity: the tap does nothing.
            // Throwable, as before this was reported: an Error here must not crash the host.
            log(SellwildFailureCode.HOUSE_OPEN_URL_EXCEPTION, zoneId, error = e, url = url)
        }
    }

    private fun log(
        code: String,
        zoneId: String?,
        message: String? = null,
        error: Throwable? = null,
        url: String? = null,
    ) {
        SellwildFailures.log(
            code = code,
            component = SellwildFailureComponent.HOUSE,
            severity = SellwildFailureSeverity.WARN,
            error = error,
            message = message,
            url = url,
            zoneId = zoneId,
        )
    }
}
