package com.sellwild.sdk

import android.app.Activity
import android.app.Application
import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import java.util.Collections
import java.util.WeakHashMap

/**
 * Whether the app is in the background: none of its activities is started.
 *
 * "Background" is declared [BACKGROUND_DELAY_MS] after the last activity stops,
 * so a rotation or a move between two activities doesn't count. Until an activity
 * has been seen stopping, the app counts as in the foreground. Main thread only.
 */
internal class SellwildAppState(
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
) {
    interface Listener {
        fun onAppBackgrounded()
        fun onAppForegrounded()
    }

    var isBackground = false
        private set

    // Weak: a host that never destroys its ad views must not leak them here.
    private val listeners: MutableSet<Listener> = Collections.newSetFromMap(WeakHashMap())
    private val started = mutableSetOf<Int>()
    private val goBackground = Runnable {
        isBackground = true
        listeners.toList().forEach { it.onAppBackgrounded() }
    }

    fun add(listener: Listener) {
        listeners.add(listener)
    }

    fun remove(listener: Listener) {
        listeners.remove(listener)
    }

    fun onStarted(activityId: Int) {
        started.add(activityId)
        cancel(goBackground)
        if (!isBackground) return
        isBackground = false
        listeners.toList().forEach { it.onAppForegrounded() }
    }

    fun onStopped(activityId: Int) {
        started.remove(activityId)
        if (started.isNotEmpty() || isBackground) return
        cancel(goBackground)
        schedule(goBackground, BACKGROUND_DELAY_MS)
    }

    companion object {
        const val BACKGROUND_DELAY_MS = 700L

        val shared: SellwildAppState by lazy {
            val handler = Handler(Looper.getMainLooper())
            SellwildAppState({ r, ms -> handler.postDelayed(r, ms) }, { r -> handler.removeCallbacks(r) })
        }

        private var isInstalled = false

        /** Start watching activities. The first call wins; [SellwildInitProvider] makes it at process start. */
        @Synchronized
        fun install(context: Context) {
            if (isInstalled) return
            val app = context.applicationContext as? Application ?: return
            isInstalled = true
            app.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
                override fun onActivityStarted(activity: Activity) =
                    shared.onStarted(System.identityHashCode(activity))
                override fun onActivityStopped(activity: Activity) =
                    shared.onStopped(System.identityHashCode(activity))
                override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
                override fun onActivityResumed(activity: Activity) {}
                override fun onActivityPaused(activity: Activity) {}
                override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
                override fun onActivityDestroyed(activity: Activity) {}
            })
        }
    }
}
