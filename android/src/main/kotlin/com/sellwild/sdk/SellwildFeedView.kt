package com.sellwild.sdk

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.ColorDrawable
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.SystemClock
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.util.AttributeSet
import android.util.Base64
import android.util.LruCache
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.browser.customtabs.CustomTabsIntent
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout
import com.sellwild.sdk.core.AdFlags
import com.sellwild.sdk.core.FeedColors
import com.sellwild.sdk.core.FeedRow
import com.sellwild.sdk.core.FeedSchedule
import com.sellwild.sdk.core.FeedTheme
import com.sellwild.sdk.core.Format
import com.sellwild.sdk.core.HouseImages
import com.sellwild.sdk.core.Resolved
import com.sellwild.sdk.failures.SellwildFailureCode
import com.sellwild.sdk.failures.SellwildFailureComponent
import com.sellwild.sdk.failures.SellwildFailureSeverity
import com.sellwild.sdk.failures.SellwildFailures
import com.sellwild.sdk.guards.SellwildViews
import com.sellwild.sdk.timing.SellwildTiming
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.URL

/**
 * All-in-one native feed surface. As of 1.4.0 this view renders a
 * single-column scroll of native listing cards interleaved with native
 * Prebid + GAM ads, according to the CDN-published `COL1` token string.
 *
 * COL1 grammar (one token = one row):
 *   - `L` = listing card
 *   - `G` = GAM 300x250 ad (zone ID drawn from `config.mobileZids` in order)
 *   - `D` = direct ad unit (300x250, currently identical to `G` until a
 *           direct-served path lands)
 *   - `B` = 320x50 banner (zone ID = `config.mobileBannerZid`)
 *
 * The renderer iterates the string left-to-right, emitting one row per
 * token, and stops when the string is exhausted. There is **no WebView**
 * anywhere in this surface — every row is native.
 *
 * Usage:
 * ```kotlin
 * val config = SellwildSDK.configure(context, "acme", "acme-acme")
 * val feed = SellwildFeedView(context).apply { setup(config) }
 * parent.addView(feed)
 * feed.load()
 * ```
 */
open class SellwildFeedView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : LinearLayout(context, attrs, defStyleAttr) {

    interface Listener {
        /**
         * Called when a listing card is tapped. Return `true` to consume the
         * event; return `false` to let the SDK open `listing.url` in
         * Custom Tabs.
         */
        fun onListingTap(listing: SellwildListing): Boolean = false
        fun onAdImpression(zoneId: String) {}

        /**
         * A house ad backfilled an empty ad slot in the feed (a no-fill). NOT a
         * paid impression — report it separately. See [SellwildHouseAd].
         */
        fun onHouseAdImpression(zoneId: String) {}
        fun onAdClicked(zoneId: String) {}
        fun onLoad() {}

        /**
         * Fires after a successful fetch with the number of listings bound to the
         * feed adapter. `count == 0` means an empty / header-only render — the
         * fetch succeeded but returned no listings (e.g. a config that resolved to
         * the wrong/empty listings source). Unlike [onLoad] (a "fetch completed"
         * signal that also fires on empty), this reliably reflects whether listings
         * were attached. Once per load: local listings (sports, cars) that answer later are
         * mixed in below what the reader has seen and are not in the count. RecyclerView
         * lays the item views out on the next frame;
         * this fires when the rows are bound to the adapter.
         */
        fun onFeedReady(listingCount: Int) {}
        fun onError(message: String) {}

        /**
         * Called whenever the feed's rendered content height changes (deduped
         * against the last reported value). Use this to size the feed's
         * container when embedding it inside a parent scroll view with
         * `scrollEnabled = false`. [heightDp] is in density-independent pixels.
         */
        fun onContentHeightChanged(feedView: SellwildFeedView, heightDp: Int) {}
    }

    var listener: Listener? = null

    /**
     * Opt in to defensive layout self-healing for hosts that don't lay out this
     * view's children — React Native (esp. New Architecture / Fabric interop) and
     * custom native wrappers. Those hosts size the view they manage but skip the
     * measure pass on natively-added children, so the feed (and its ad rows) can
     * end up 0-sized and fail the ad viewability check — no viewable impression,
     * no burl. When enabled, if this view is 0-sized while its parent has real
     * bounds, it re-measures + lays itself out to fill the parent. Guarded to that
     * broken case. Also enabled remotely via `MOBILE_LAYOUT_SELF_HEAL`.
     */
    var layoutSelfHeal: Boolean = false

    /**
     * Disable the feed's own scrolling so it can be embedded inside a parent
     * scroll view (single-scroll pages, e.g. alongside another content feed). When
     * `false` the recycler switches to `WRAP_CONTENT` and renders every row
     * (no virtualization), and pull-to-refresh is disabled (it needs the
     * scroll gesture), so the host must drive refresh. Defaults to `true` —
     * existing full-screen integrations are unaffected.
     */
    var scrollEnabled: Boolean = true
        set(value) {
            field = value
            recycler.isNestedScrollingEnabled = value
            refreshLayout.isEnabled = value
            // A MATCH_PARENT recycler clips to the viewport and virtualizes
            // rows; when embedded we want it to wrap its content so the parent
            // can scroll it fully. A LinearLayoutManager recycler with
            // WRAP_CONTENT height measures and lays out all items.
            val h = if (value) {
                ViewGroup.LayoutParams.MATCH_PARENT
            } else {
                ViewGroup.LayoutParams.WRAP_CONTENT
            }
            recycler.layoutParams = recycler.layoutParams.also { it.height = h }
            refreshLayout.layoutParams = refreshLayout.layoutParams.also { it.height = h }
            recycler.requestLayout()
        }

    /**
     * Keep the header text readable on light and dark screens. Off by default:
     * the configured header colors are used as they are.
     *
     * Use [SellwildColorMode.SYSTEM] if your app follows the device's dark mode.
     * If it has its own theme setting, use [SellwildColorMode.LIGHT] or
     * [SellwildColorMode.DARK], and set it again when the theme changes. A
     * configured color that is already readable is kept.
     */
    var colorMode: SellwildColorMode = SellwildColorMode.UNSPECIFIED
        set(value) {
            field = value
            applyHeaderColors()
        }

    /** The header row on screen, so a background or [colorMode] change can recolor it. */
    private var boundHeader: HeaderView? = null

    /**
     * The feed's current rendered content height in dp, for imperative reads.
     * Also surfaced push-style via [Listener.onContentHeightChanged].
     */
    val contentHeightDp: Int
        get() = (recycler.measuredHeight / context.resources.displayMetrics.density).toInt()

    /** Last height reported to the listener, so we dedupe repeated values. */
    private var lastReportedHeightDp: Int = -1

    private var config: SellwildConfig? = null
    private var schedule: String = FeedSchedule.DEFAULT
    private var colors = FeedColors(FeedTheme.BACKGROUND, FeedTheme.TITLE, FeedTheme.POWERED_BY, FeedTheme.PRICE)
    private var listings: List<SellwildListing> = emptyList()

    // True once a fetch has succeeded (even with zero listings). Gates the
    // auto-reload on re-attach: a load cancelled by a detach (fast scroll) is
    // retried, but a legitimately-empty successful feed is not re-fetched on
    // every scroll-back.
    private var loadSucceeded = false

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var loadJob: Job? = null

    /**
     * The current feed load's counting, links and events (web parity; see
     * spec/FEED-PARITY.md). Null until a load succeeds.
     */
    private var session: SellwildFeedSession? = null
    private val viewability = SellwildViewability()
    private var ticking = false
    private val visibleRect = Rect()

    /** The extra car files for house cards: loaded once per load, on the first house card. */
    private var extraCars: List<SellwildListing>? = null
    private var extraCarsLoading = false

    /** Where the last load ran its fetches; the house cards' extra cars load there too. */
    @Suppress("InjectDispatcher") // until the first load sets the listings client's own
    private var feedDispatcher: CoroutineDispatcher = Dispatchers.IO
    private val extraCarsWaiters = mutableListOf<() -> Unit>()
    private val houseShownIds = HashSet<String>()

    private val refreshLayout: SwipeRefreshLayout
    private val recycler: RecyclerView
    private val rowAds = RowAds()
    private val adapter = RowAdapter()

    /**
     * One guard for the whole feed surface — the feed is one "page", so every ad
     * row shares it: one `view`, and one `firstAdViewed` when the feed's first
     * auction starts (web parity). A new feed instance (screen mount) gets
     * a fresh guard and fires again. See [SellwildFirstAdViewedGuard].
     */
    private val firstAdViewedGuard = SellwildFirstAdViewedGuard(SellwildFirstAdViewedGuard.Surface.FEED)
    private val selfHeal = SellwildLayoutSelfHeal(this)
    private val viewSeenWatch = SellwildSeenWatch(this)
    private var watchesSeen = false

    init {
        orientation = VERTICAL
        // A view has no layout params while it is being constructed (a parent sets them
        // when it adds the view), so this is the default until then.
        layoutParams = LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )

        refreshLayout = SwipeRefreshLayout(context).apply {
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setOnRefreshListener { refresh() }
        }

        recycler = RecyclerView(context).apply {
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            layoutManager = LinearLayoutManager(context)
            this.adapter = this@SellwildFeedView.adapter
            clipToPadding = false
        }

        // Report content-height changes to the host so it can size the feed's
        // container when embedded (scrollEnabled = false). Fires on any layout
        // pass where the measured height differs; the report itself dedupes.
        recycler.addOnLayoutChangeListener { _, _, top, _, bottom, _, oldTop, _, oldBottom ->
            if (bottom - top != oldBottom - oldTop) reportContentHeight()
        }

        refreshLayout.addView(recycler)
        addView(refreshLayout)
    }

    private fun reportContentHeight() {
        val heightDp = contentHeightDp
        if (heightDp == lastReportedHeightDp) return
        lastReportedHeightDp = heightDp
        listener?.onContentHeightChanged(this, heightDp)
    }

    /**
     * Attach a [SellwildConfig] without kicking off a fetch. A CMS color that is not a color
     * falls back and is reported once (config.color.invalid).
     */
    fun setup(config: SellwildConfig) {
        this.config = config
        config.claimFailurePartner()
        schedule = FeedSchedule.normalize(config.col1)
        // Honor the CMS analytics kill switch and stamp the partner before any
        // feed event, as SellwildAdView does for the ads.
        SellwildEventQueue.shared(context).applySettings(config)
        colors = FeedTheme.resolve(config.priceColor, config.titleColor, config.linkColor, Color::parseColor)
            .reportedOncePer(config.remoteJson)
        setBackgroundColor(colors.background)
        refreshLayout.setProgressBackgroundColorSchemeColor(colors.background)
        sendsBannerPos = SellwildAdRules.flag(config.remoteJson, SellwildAdRules.KEY_BANNER_POS)
        // MOBILE_FEED_ADS_BEFORE_LISTINGS: show the first ad rows now, among
        // stand-ins for the listings, so their auctions don't wait for the
        // listings fetch. Off (default): the header alone, as before.
        if (adsBeforeListings && !loadSucceeded) {
            sendView(config) // these ad rows can load before the host calls load()
            adapter.showPlaceholders()
        }
        adapter.notifyDataSetChanged()
    }

    /** The feed's one `view` event, then `viewSeen` once it has been on screen. */
    private fun sendView(config: SellwildConfig) {
        val queue = SellwildEventQueue.shared(context)
        queue.applySettings(config)
        queue.track(firstAdViewedGuard.viewEvent(SellwildFirstAdViewedGuard.Surface.FEED))
        // Not tied to `view`: an ad row's request may have sent that one.
        if (watchesSeen) return
        watchesSeen = true
        viewSeenWatch.start { queue.track(firstAdViewedGuard.seenEvent()) }
    }

    // MOBILE_BANNER_POS, read once per config rather than on every row bind.
    private var sendsBannerPos = false

    private val adsBeforeListings: Boolean
        get() = SellwildAdRules.flag(config?.remoteJson, SellwildAdRules.KEY_FEED_ADS_BEFORE_LISTINGS)

    /**
     * The URL a tap on [listing] opens: the web widget's listing link for this
     * feed load (partner tags, the feed's `sw=` tag, the reader id on
     * sellwild.com links). Use it to open a listing yourself from
     * [Listener.onListingTap]. Null for a listing with no id and no link.
     */
    fun urlFor(listing: SellwildListing): String? {
        val cfg = config
        if (cfg == null || !listing.canOpen(SellwildLinkRules.of(cfg.remoteJson))) return null
        val s = session
        return if (s != null) s.urlFor(listing) else fallbackUrl(listing, cfg)
    }

    /** A listing's URL before a load has made the session: the same link rules, no feed tag. */
    private fun fallbackUrl(listing: SellwildListing, cfg: SellwildConfig): String? =
        listing.tapUrl(cfg.partnerCode, cfg.bhTag, SellwildEventQueue.shared(context).uid, cfg.remoteJson)

    /**
     * Fetch listings and render the feed, in steps, so that no slow host holds the ads back
     * (spec/FEED-PARITY.md 8.3): the listing cards and ad rows as soon as the main feed
     * answers, its local files (slices, sports, cars) mixed in below what the reader has seen
     * when they answer, and the schedule's ad rows alone when the main feed's first try misses.
     *
     * If the fetch fails before any load has succeeded, [Listener.onError] fires and those ad
     * rows stay (no listings); a later [load] / [refresh] that succeeds adds the listing cards.
     * A failed fetch was reported where it failed, so it only reaches [Listener.onError] here
     * (FAILURES.md 9); a feed with no listings to show is reported (listings.result.missing).
     */
    fun load() {
        val cfg = config ?: run {
            SellwildFailures.log(
                code = SellwildFailureCode.FEED_SETUP_MISSING,
                component = SellwildFailureComponent.FEED,
                severity = SellwildFailureSeverity.ERROR,
                message = "load() called before setup()",
            )
            listener?.onError("SellwildFeedView.load() called before setup()")
            return
        }
        sendView(cfg)
        loadJob?.cancel()
        awaitingLocalFiles = false
        // feed.firstListing: from this load to the first listing bound, once per process.
        if (firstListingTimer == null) firstListingTimer = SellwildTiming.start("feed.firstListing")
        loadJob = scope.launch {
            refreshLayout.isRefreshing = true
            val client = apiClient(context)
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val drawn = LoadOnScreen(cfg, SellwildSliceSteps(SellwildPrefsStore(prefs)))
            feedDispatcher = client.dispatcher
            val result = withContext(client.dispatcher) {
                // A feed-only app may never build an ad view: attach logFailure here.
                client.attachFailures(cfg)
                val loader = SellwildFeedLoader(
                    fetcher = client.fetcher,
                    steps = drawn.steps,
                    // Reading the reader id reads SharedPreferences: off the main thread.
                    readerId = drawn.queue.storedUid,
                    geoState = { SellwildGeoStore.current?.state },
                    delayMs = client.delayMs,
                    onPrimaryHeaders = client::seedGeo,
                )
                loader.load(cfg, drawn)
            }
            result.onSuccess(drawn::whole).onFailure(::loadFailed)
        }
    }

    /** One load as it goes on screen, step by step. */
    private inner class LoadOnScreen(
        private val cfg: SellwildConfig,
        val steps: SellwildSliceSteps,
    ) : SellwildFeedDraws {
        val queue = SellwildEventQueue.shared(context)
        private val startedAt = SystemClock.elapsedRealtime()

        /** Set when this load's first cards go up. */
        private var session: SellwildFeedSession? = null

        override suspend fun adsAlone() = withContext(Dispatchers.Main) {
            // Ad rows that are up already stay as they are: the ones of an earlier try, or among
            // the stand-ins of MOBILE_FEED_ADS_BEFORE_LISTINGS, which hold the cards' places
            // while there is still a retry to come.
            if (!hasAdRows()) drawAdsAlone()
        }

        override suspend fun feed(feed: SellwildFeedLoad) = withContext(Dispatchers.Main) {
            first(feed)
            awaitingLocalFiles = true
        }

        /** All of the load is in. */
        fun whole(feed: SellwildFeedLoad) {
            awaitingLocalFiles = false
            val shown = session
            if (shown == null) first(feed) else mixIn(shown, feed)
            if (listings.isEmpty()) {
                SellwildFailures.log(
                    code = SellwildFailureCode.LISTINGS_RESULT_MISSING,
                    component = SellwildFailureComponent.FEED,
                    severity = SellwildFailureSeverity.WARN,
                    message = "the feed got no listings",
                    url = cfg.effectiveListingsUrl,
                )
            }
        }

        private fun first(feed: SellwildFeedLoad) {
            // The last load's feedView goes before this one replaces it.
            this@SellwildFeedView.session?.finish()
            val sink = SellwildEventSink { e, a, l, attrs ->
                queue.track(e, action = a, label = l, attributes = attrs.filterValues { it.isNotEmpty() })
            }
            session = SellwildFeedSession(feed, cfg, steps, sink, queue.storedUid)
            this@SellwildFeedView.session = session
            resetLoadState()
            listings = feed.listings
            refreshLayout.isRefreshing = false
            queue.trackDetail {
                val ms = SystemClock.elapsedRealtime() - startedAt
                SellwildEventFields(
                    "listingsLoaded",
                    attributes = firstAdViewedGuard.attributes() +
                        mapOf("count" to "${listings.size}", "ms" to "$ms"),
                )
            }
            // Ad rows that went up before the listings keep their ads.
            val keepAds = !loadSucceeded && hasAdRows()
            loadSucceeded = true
            adapter.rebuild(keepAds)
            startTicking()
            listener?.onLoad()
            // Reliable "listings bound" signal (count == 0 ⇒ empty/header-only).
            listener?.onFeedReady(listings.size)
        }

        /** The local files answered after the first cards: everything the reader has seen stays. */
        private fun mixIn(shown: SellwildFeedSession, feed: SellwildFeedLoad) {
            noteRowsOnScreen()
            val kept = adapter.currentRows().take(lastRowSeen + 1)
            val old = adapter.currentRows()
            val inRows = old.filterIsInstance<FeedRow.Listing>().mapTo(HashSet()) { it.listing.id }
            val whole = feed.keeping(
                kept.filterIsInstance<FeedRow.Listing>().map { it.listing },
                rowAds.houseListings().filter { it.id !in inRows },
            )
            shown.mixIn(whole)
            listings = whole.listings
            val next = buildRows(kept)
            if (next != old) adapter.show(next, changes(old, next, kept.size), kept.size)
        }
    }

    /** Whether an ad row is up. */
    private fun hasAdRows(): Boolean = adapter.currentRows().any { it is FeedRow.Ad }

    /** What turns [old] rows into [next] with every ad row and the first [kept] rows left in place. */
    private fun changes(old: List<FeedRow>, next: List<FeedRow>, kept: Int): SellwildFeedDiff.Changes? =
        SellwildFeedDiff.changesBelow(
            FeedSchedule.keys(old),
            FeedSchedule.keys(next),
            kept,
            FeedSchedule::isListingKey,
        )

    private fun loadFailed(t: Throwable) {
        // A cancelled load (detach, reload) is not a failure.
        if (t !is kotlinx.coroutines.CancellationException) {
            SellwildEventQueue.shared(context).track(firstAdViewedGuard.listingsErrorEvent(t.message))
        }
        refreshLayout.isRefreshing = false
        // `loadSucceeded` deliberately stays false (re-attach and pull-to-refresh keep
        // retrying the fetch) and onLoad / onFeedReady don't fire.
        drawAdsAlone()
        listener?.onError(t.message ?: "Failed to load listings")
    }

    /**
     * No listings: the schedule's ad rows (G/D/B) alone, instead of a bare header. A listings
     * failure must not take the ads down with it. After a success the rendered feed is left
     * alone: a failed refresh keeps the last good rows. Rows that would come out the same (every
     * re-attach retries) are not rebound, which would churn the live ad rows.
     */
    private fun drawAdsAlone() {
        if (!loadSucceeded) adapter.rebuild(skipIfUnchanged = true)
    }

    /** The first cards are up and the load's local files are still on their way. */
    private var awaitingLocalFiles = false

    /** The last row the reader has had on screen since the first cards went up; -1 for none. */
    private var lastRowSeen = -1

    /** Before each frame while the local files are awaited: the rows on it keep their places. */
    private val seenRows = ViewTreeObserver.OnPreDrawListener {
        if (awaitingLocalFiles) noteRowsOnScreen()
        true
    }

    private fun noteRowsOnScreen() {
        // Rows put in but not laid out yet were on no frame.
        if (recycler.hasPendingAdapterUpdates()) return
        for (i in 0 until recycler.childCount) {
            val row = recycler.getChildAt(i)
            if (row.isShown && row.getGlobalVisibleRect(visibleRect)) {
                lastRowSeen = maxOf(lastRowSeen, recycler.getChildAdapterPosition(row))
            }
        }
    }

    private var firstListingTimer: (() -> Long)? = null

    // The first listing on screen: records feed.firstListing once per process.
    private fun firstListingBound() {
        val timer = firstListingTimer ?: return
        firstListingTimer = null
        if (SellwildTiming.claimOnce("feed.firstListing")) timer()
    }

    /** A new feed load: every card may count again, and the extra cars are its own. */
    private fun resetLoadState() {
        viewability.reset()
        extraCars = null
        extraCarsLoading = false
        extraCarsWaiters.clear()
        houseShownIds.clear()
        lastRowSeen = -1
    }

    /** Force a re-fetch. Wired to SwipeRefreshLayout. */
    fun refresh() = load()

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        SellwildViews.feedViews.incrementAndGet()
        viewSeenWatch.attachChanged(true)
        selfHeal.start(layoutSelfHeal || AdFlags.layoutSelfHeal(remoteObject(config?.remoteJson)))
        // Self-heal the "config arrived late / detached mid-load during a fast
        // scroll" race: if we have a config but no successful load yet (and none
        // in flight), (re)start the load on re-attach. Deduped by load()'s own
        // loadJob cancel, so a normal setup()+load() isn't double-fetched.
        if (config != null && !loadSucceeded && loadJob?.isActive != true) {
            load()
        }
        startTicking()
        viewTreeObserver.addOnPreDrawListener(seenRows)
    }

    /**
     * The app went to the background (or came back): viewable timers stop,
     * and the load's `feedView` goes out once it has something seen to say.
     */
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == VISIBLE) startTicking() else session?.leave()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        SellwildViews.feedViews.decrementAndGet()
        viewSeenWatch.attachChanged(false)
        selfHeal.stop()
        // Cancel only the in-flight fetch — NOT the whole scope. `scope.cancel()`
        // is terminal (the scope is a val, never recreated), so cancelling it on a
        // transient detach during fast scroll permanently killed the loader: the
        // in-flight load was dropped with no onLoad/onError, and every later
        // load()/refresh() no-op'd on the dead scope. onAttachedToWindow re-drives
        // an incomplete load instead. A load whose cards are up is not loaded again, so it
        // goes on waiting for its local files (each fetch has its own short deadline).
        if (!awaitingLocalFiles) loadJob?.cancel()
        viewTreeObserver.removeOnPreDrawListener(seenRows)
        stopTicking()
        // The feed left the screen: send the load's feedView (once).
        session?.leave()
    }

    /**
     * Tear the feed down: destroy every child [SellwildAdView] — including rows
     * parked in the RecyclerView cache / pool, not just attached ones — so their
     * refresh loops stop and stop holding the Activity, then cancel loading and
     * drop references. Call from the host's `onDestroy` / `onDestroyView`. With
     * `MOBILE_PAUSE_REFRESH_DETACHED=false`, detaching alone does NOT stop the
     * ad rows' refresh. Terminal: the feed can't be reused afterwards.
     */
    fun destroy() {
        selfHeal.stop()
        viewSeenWatch.stop()
        stopTicking()
        session?.finish()
        session = null
        loadJob?.cancel()
        loadJob = null
        scope.cancel()
        rowAds.destroyAll()
        recycler.adapter = null
        listener = null
        config = null
        listings = emptyList()
    }

    // ── Viewable cards (spec/FEED-PARITY.md section 6) ───────────────────────

    private val tick = object : Runnable {
        // Runs only while posted: stopTicking() removes it on this same thread.
        override fun run() {
            checkViewable()
            postDelayed(this, TICK_MS)
        }
    }

    private fun startTicking() {
        if (ticking || session == null || !isAttachedToWindow) return
        ticking = true
        postDelayed(tick, TICK_MS)
    }

    private fun stopTicking() {
        ticking = false
        removeCallbacks(tick)
    }

    /**
     * Feed each drawn card's visible share to the viewable rule; a card that
     * turns viewable counts once per load (exposure, local files, slice steps).
     */
    private fun checkViewable() {
        val s = session ?: return
        val visible = HashMap<String, Double>()
        val byKey = HashMap<String, SellwildListing>()
        for (i in 0 until recycler.childCount) {
            val card = drawnCard(recycler.getChildAt(i)) ?: continue
            visible[card.key] = card.share
            byKey[card.key] = card.listing
        }
        val foreground = windowVisibility == VISIBLE
        for (key in viewability.update(SystemClock.uptimeMillis(), visible, foreground)) {
            // update() returns only keys of [visible], which byKey holds too.
            s.cardViewable(byKey.getValue(key))
        }
    }

    /** One row's card on screen: its key (L: listing row, H: house card), listing and visible share. */
    private class DrawnCard(val key: String, val listing: SellwildListing, val share: Double)

    /** [child]'s card, or null for a row with no listing card (header, ad, not bound). */
    private fun drawnCard(child: View): DrawnCard? {
        val pos = recycler.getChildAdapterPosition(child)
        val (key, listing) = when {
            pos == RecyclerView.NO_POSITION -> null
            child is ListingCardView -> child.boundListing?.let { "L:$pos" to it }
            child is AdRowView -> child.shownHouseListing?.let { "H:$pos" to it }
            else -> null
        } ?: return null
        val share = if (child.isShown && child.getGlobalVisibleRect(visibleRect)) {
            SellwildViewability.share(child.width, child.height, visibleRect.width(), visibleRect.height())
        } else {
            0.0
        }
        return DrawnCard(key, listing, share)
    }

    /** A card drew [listing]: count its file. */
    private fun onCardDrawn(listing: SellwildListing) {
        session?.cardDrawn(listing)
    }

    private fun lookOf(listing: SellwildListing): SellwildCardLook {
        val s = session
        return if (s != null) s.look(listing) else PLAIN_LOOK
    }

    // ── House cards from the extra car files (spec section 3.4) ───────────────

    /**
     * The listing an empty ad slot shows as a house card: with a car lane on,
     * a car from the lane's extra files (fetched on the first house card,
     * waited for at most 1.5 s), else the feed's own pick. That one is made when the card goes
     * up, from the rows of that moment: the local files can change them after the slot was
     * bound (spec 8.3). Null while there are no listings.
     */
    @Suppress("ReturnCount") // no car lane or no listings, cars already here, a fetch already running
    private fun resolveHouseListing(position: Int, done: (SellwildListing?) -> Unit) {
        val fallback = { FeedSchedule.houseListing(listings, adapter.currentRows(), position) }
        val more = session?.let { it.load.moreCars }
        if (more == null || listings.isEmpty()) {
            done(fallback())
            return
        }
        val io = feedDispatcher
        extraCars?.let { cars ->
            done(pickExtraCar(cars, position) ?: fallback())
            return
        }
        var settled = false
        val finish = {
            if (!settled) {
                settled = true
                done(pickExtraCar(extraCars.orEmpty(), position) ?: fallback())
            }
        }
        extraCarsWaiters += finish
        postDelayed({ finish() }, SellwildLocalFeeds.EXTRA_CARS_WAIT_MS)
        if (extraCarsLoading) return
        extraCarsLoading = true
        val forSession = session
        scope.launch {
            // more() never throws: a file that cannot be read is left out and reported.
            val cars = withContext(io) { more() }
            if (session !== forSession) return@launch
            extraCars = cars
            val waiting = extraCarsWaiters.toList()
            extraCarsWaiters.clear()
            waiting.forEach { it() }
        }
    }

    /** An extra car no card shows, unlike the cards beside the slot; null for the feed's own pick. */
    private fun pickExtraCar(cars: List<SellwildListing>, position: Int): SellwildListing? {
        if (cars.isEmpty()) return null
        val rows = adapter.currentRows()
        val shown = rows.mapNotNull { (it as? FeedRow.Listing)?.listing }
        val ids = shown.mapTo(HashSet()) { it.id }.apply { addAll(houseShownIds) }
        val titles = shown.mapTo(HashSet()) { SellwildLocalFeeds.titleKey(it.title) }
        val kinds = shown.mapTo(HashSet()) { SellwildLocalFeeds.carKind(it.title) }
        val beside = listOf(position - 1, position + 1).mapNotNull { (rows.getOrNull(it) as? FeedRow.Listing)?.listing }
            .mapTo(HashSet()) { SellwildLocalFeeds.carKind(it.title) }
        return SellwildLocalFeeds.pickExtraCar(cars, SellwildLocalFeeds.PageCars(ids, titles, kinds, beside))
    }

    // Hosts change the background after setup() too, so recolor the header each
    // time. Both overrides are needed: View.setBackgroundColor() edits an
    // existing ColorDrawable in place without calling setBackground().
    override fun setBackground(background: Drawable?) {
        super.setBackground(background)
        applyHeaderColors()
    }

    override fun setBackgroundColor(color: Int) {
        super.setBackgroundColor(color)
        applyHeaderColors()
    }

    /** No-op until a header is bound, which covers calls from View's constructor. */
    private fun applyHeaderColors() {
        val header = boundHeader ?: return
        val dark = colorMode.isDark(resources.configuration.uiMode)
        header.applyColors(colors, SellwildTextContrast.backdrop((background as? ColorDrawable)?.color, dark))
    }

    /** Dark mode switched while on screen, in an activity that handles `uiMode` itself. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        applyHeaderColors()
    }

    // -----------------------------------------------------------------
    // Row scheduler (FeedSchedule)
    // -----------------------------------------------------------------

    /**
     * The rows for the loaded listings (none yet: the schedule's ad rows alone), under the
     * [kept] ones the reader has seen. COL1 ad tokens with no zone are dropped and reported
     * once per schedule and zones (feed.ad_zone.missing), not again on every refresh.
     */
    private fun buildRows(kept: List<FeedRow> = emptyList()): List<FeedRow> = scheduled { zones, bannerZone, gpidBase ->
        FeedSchedule.build(schedule, listings, zones, bannerZone, kept, gpidBase)
    }

    /** The first ad rows among listing stand-ins; see [FeedSchedule.placeholderRows]. */
    private fun buildPlaceholderRows(): List<FeedRow> = scheduled { zones, bannerZone, gpidBase ->
        FeedSchedule.placeholderRows(schedule, zones, bannerZone, gpidBase = gpidBase)
    }

    private fun scheduled(
        build: (zones: List<String>, bannerZone: String?, gpidBase: (String) -> String?) -> Resolved<List<FeedRow>>,
    ): List<FeedRow> {
        val cfg = config ?: return listOf(FeedRow.Header)
        val bannerZone = FeedSchedule.bannerZone(cfg.mobileBannerZid, cfg.bannerZid, cfg.bottomBannerZid)
        return build(cfg.mobileZids, bannerZone) { SellwildGpid.resolveBase(cfg.remoteJson, it) }
            .reportedOncePer("feed|$schedule|${cfg.mobileZids.joinToString(",")}|$bannerZone")
    }

    // -----------------------------------------------------------------
    // Adapter
    // -----------------------------------------------------------------

    private inner class RowAdapter : RecyclerView.Adapter<RecyclerView.ViewHolder>() {
        private var rows: List<FeedRow> = listOf(FeedRow.Header)
            set(value) {
                field = value
                keys = FeedSchedule.keys(value)
            }

        /** [rows]' names. */
        private var keys: List<String> = FeedSchedule.keys(rows)

        /**
         * Recompute the rows from the schedule + current listings and rebind. [keepAds], and
         * always with MOBILE_FEED_ADS_BEFORE_LISTINGS: only the rows that changed, so the ad
         * rows already up keep their views and their ads. [skipIfUnchanged] leaves the adapter
         * untouched when the rows come out identical.
         */
        fun rebuild(keepAds: Boolean = false, skipIfUnchanged: Boolean = false) {
            val next = buildRows()
            if (skipIfUnchanged && next == rows) return
            val inPlace = keepAds || adsBeforeListings
            // The header is the one row that is kept whatever the listings do.
            show(next, if (inPlace) changes(rows, next, kept = 1) else null)
        }

        /**
         * Puts [next] up with [changes], or all of it anew when there are none to go by. The
         * first [kept] rows are not touched.
         */
        fun show(next: List<FeedRow>, changes: SellwildFeedDiff.Changes?, kept: Int = 0) {
            rows = next
            // Changed in place, every ad row keeps its ad, also one the new rows push off screen.
            rowAds.keep(if (changes == null) emptySet() else keys.toSet())
            if (changes == null) {
                notifyDataSetChanged()
                return
            }
            // Highest index first for removals, lowest first for insertions.
            changes.removed.asReversed().forEach { notifyItemRemoved(it) }
            changes.inserted.forEach { notifyItemInserted(it) }
            // Rows that stay: rebind in place (a payload reuses the holder). An ad row
            // picks up its new row and a listing to fall back on. A card picks up
            // this load's listing object, which its local file's counts go by.
            val inserted = changes.inserted.toSet()
            next.forEachIndexed { index, row ->
                val rebinds = row is FeedRow.Ad || row is FeedRow.Listing
                if (rebinds && index >= kept && index !in inserted) notifyItemChanged(index, REBIND)
            }
        }

        /** [buildPlaceholderRows], until the listings arrive. The caller tells the adapter. */
        fun showPlaceholders() {
            rows = buildPlaceholderRows()
        }

        override fun getItemCount(): Int = rows.size

        override fun getItemViewType(position: Int): Int = when (rows[position]) {
            is FeedRow.Header -> TYPE_HEADER
            is FeedRow.Listing -> TYPE_LISTING
            is FeedRow.Placeholder -> TYPE_PLACEHOLDER
            is FeedRow.GamAd -> TYPE_GAM
            is FeedRow.DirectAd -> TYPE_DIRECT
            is FeedRow.Banner -> TYPE_BANNER
        }

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder {
            return when (viewType) {
                TYPE_HEADER -> HeaderHolder(HeaderView(parent.context))
                TYPE_LISTING -> ListingHolder(ListingCardView(parent.context, SellwildE2EIds.LISTING_CARD))
                TYPE_PLACEHOLDER -> PlaceholderHolder(
                    View(parent.context).apply {
                        layoutParams = RecyclerView.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            dp(parent.context, PLACEHOLDER_HEIGHT_DP),
                        )
                    },
                )
                TYPE_GAM, TYPE_DIRECT -> AdHolder(AdRowView(parent.context, AdSize.MREC_300x250, rowHooks, rowAds))
                TYPE_BANNER -> AdHolder(AdRowView(parent.context, AdSize.BANNER_320x50, rowHooks, rowAds))
                else -> {
                    // Unreachable by construction (getItemViewType maps every row). It used to
                    // throw and crash the host; an empty row is reported instead.
                    SellwildFailures.log(
                        code = SellwildFailureCode.FEED_VIEW_TYPE_INVALID,
                        component = SellwildFailureComponent.FEED,
                        severity = SellwildFailureSeverity.ERROR,
                        message = "unknown view type $viewType",
                    )
                    EmptyHolder(View(parent.context))
                }
            }
        }

        fun currentRows(): List<FeedRow> = rows

        override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
            val cfg = config ?: return
            bindRow(holder, rows[position], position, cfg)
        }

        private fun bindRow(holder: RecyclerView.ViewHolder, row: FeedRow, position: Int, cfg: SellwildConfig) = when (row) {
            is FeedRow.Header -> {
                boundHeader = (holder as HeaderHolder).view.also { it.bind(cfg, ::openUrl) }
                applyHeaderColors()
            }
            is FeedRow.Listing -> {
                firstListingBound()
                (holder as ListingHolder).view.bind(row.listing, colors.price, cardHooks)
            }
            is FeedRow.Placeholder -> Unit
            // MREC can house-backfill with a full-width listing card (same as
            // organic listings) when no CMS image is set; a 320x50 banner is
            // too small for a card, so it gets none.
            is FeedRow.Ad -> {
                val view = (holder as AdHolder).view
                rowAds.place(view, keys[position])
                view.bind(
                    AdRowView.Binding(
                        config = cfg,
                        key = keys[position],
                        zoneId = row.zoneId,
                        gpid = row.gpid,
                        row = position,
                        bannerPos = SellwildAdRules.bannerPosition(sendsBannerPos, position),
                        priceColor = colors.price,
                        pickHouse = if (row is FeedRow.Banner) null else houseResolverFor(position),
                    ),
                )
            }
        }
    }

    private class HeaderHolder(val view: HeaderView) : RecyclerView.ViewHolder(view)
    private class ListingHolder(val view: ListingCardView) : RecyclerView.ViewHolder(view)
    private class PlaceholderHolder(view: View) : RecyclerView.ViewHolder(view)
    private class AdHolder(val view: AdRowView) : RecyclerView.ViewHolder(view)
    private class EmptyHolder(view: View) : RecyclerView.ViewHolder(view)

    private fun onAdImpression(zoneId: String) {
        listener?.onAdImpression(zoneId)
    }

    private fun onHouseAdImpression(zoneId: String) {
        listener?.onHouseAdImpression(zoneId)
    }

    private fun onAdClick(zoneId: String) {
        listener?.onAdClicked(zoneId)
    }

    /**
     * Route a listing tap (organic card OR an ad-row full-width fallback card)
     * through the host hook, falling back to opening the listing URL. Every
     * tap is counted and sends `click` or the dealer rule's click event (spec section 7.1).
     */
    private fun handleFeedListingTap(listing: SellwildListing) {
        // Every card is bound by a load, which made the session; a destroyed feed has none.
        val s = session ?: return
        // A listing with nothing to open: the host still hears the tap, and nothing opens.
        val url = if (listing.canOpen(s.linkRules)) s.tap(listing) else null
        val handled = listener?.onListingTap(listing) ?: false
        if (!handled) openUrl(url)
    }

    /** What a card asks of the feed: its tap, its draw, and its look. */
    private interface CardHooks {
        fun onTap(listing: SellwildListing)
        fun onDrawn(listing: SellwildListing)
        fun look(listing: SellwildListing): SellwildCardLook
        fun onHouseShown(listing: SellwildListing)
    }

    private val cardHooks = object : CardHooks {
        override fun onTap(listing: SellwildListing) = handleFeedListingTap(listing)
        override fun onDrawn(listing: SellwildListing) = onCardDrawn(listing)
        override fun look(listing: SellwildListing): SellwildCardLook = lookOf(listing)
        override fun onHouseShown(listing: SellwildListing) {
            if (listing.id.length > 0) houseShownIds += listing.id
        }
    }

    private fun houseResolverFor(position: Int): ((SellwildListing?) -> Unit) -> Unit =
        { done -> resolveHouseListing(position, done) }

    /** What an ad row asks of the feed: its ad callbacks, its house card's hooks, its resize. */
    private class RowHooks(
        val card: CardHooks,
        val onImpression: (String) -> Unit,
        val onHouseImpression: (String) -> Unit,
        val onClick: (String) -> Unit,
        val onRowResize: () -> Unit,
        val surfaceGuard: SellwildFirstAdViewedGuard,
    )

    private val rowHooks = RowHooks(
        card = cardHooks,
        onImpression = ::onAdImpression,
        onHouseImpression = ::onHouseAdImpression,
        onClick = ::onAdClick,
        onRowResize = ::onAdRowResize,
        surfaceGuard = firstAdViewedGuard,
    )

    /**
     * An ad row settled to a new height after the initial layout — a paid fill,
     * a no-fill, or the no-fill full-width fallback card morph. A child's own
     * requestLayout() doesn't make a WRAP_CONTENT RecyclerView re-measure its
     * total height, so in embedded mode (scrollEnabled = false) the height we
     * emitted at first layout goes stale and the host under-sizes the container
     * (last item clipped) until a full re-layout — e.g. detach/re-attach when the
     * user opens a listing and returns. Force the recycler to re-measure, then
     * re-emit the settled height on the next frame (reportContentHeight dedupes).
     */
    private fun onAdRowResize() {
        recycler.requestLayout()
        recycler.post { reportContentHeight() }
    }

    private fun openUrl(url: String?) {
        // http/https only — listing/CMS URLs are untrusted; don't launch an
        // arbitrary scheme via ACTION_VIEW.
        val uri = SellwildSafeUrl.external(url)
        if (uri == null) {
            if (!url.isNullOrEmpty()) {
                logOpenUrl(
                    SellwildFailureCode.FEED_OPEN_URL_INVALID,
                    message = "the listing or partner URL is not http(s)"
                )
                listener?.onError("Refused to open non-http(s) URL")
            }
            return
        }
        try {
            CustomTabsIntent.Builder().build().launchUrl(context, uri)
        } catch (t: Throwable) {
            logOpenUrl(SellwildFailureCode.FEED_OPEN_URL_EXCEPTION, error = t, url = url)
            listener?.onError("Failed to open URL: ${t.message}")
        }
    }

    private fun logOpenUrl(code: String, message: String? = null, error: Throwable? = null, url: String? = null) {
        SellwildFailures.log(
            code = code,
            component = SellwildFailureComponent.FEED,
            severity = SellwildFailureSeverity.WARN,
            error = error,
            message = message,
            url = url,
        )
    }

    // -----------------------------------------------------------------
    // Header (title + Powered by Sellwild)
    // -----------------------------------------------------------------

    private class HeaderView(context: Context) : LinearLayout(context) {
        private val titleView: TextView
        private val poweredByView: TextView

        init {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            val pad = dp(context, 16)
            setPadding(pad, pad, pad, pad)
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )

            titleView = TextView(context).apply {
                layoutParams = LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
                textSize = 18f
                setTypeface(typeface, Typeface.BOLD)
                isSingleLine = true
            }
            poweredByView = TextView(context).apply {
                layoutParams = LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
                textSize = 11f
                isSingleLine = true
                text = "Powered by Sellwild"
            }
            addView(titleView)
            addView(poweredByView)
        }

        fun bind(config: SellwildConfig, openUrl: (String?) -> Unit) {
            titleView.text = config.title ?: "Marketplace"
            val partnerUrl = config.partnerUrl
            titleView.setOnClickListener(
                if (!partnerUrl.isNullOrEmpty()) View.OnClickListener { openUrl(partnerUrl) } else null
            )
            poweredByView.setOnClickListener { openUrl("https://sellwild.com") }
        }

        /** Configured colors, swapped for light or dark text where they can't be read on [backdrop]. */
        fun applyColors(colors: FeedColors, backdrop: Int?) {
            titleView.setTextColor(SellwildTextContrast.readable(colors.title, backdrop))
            poweredByView.setTextColor(SellwildTextContrast.readable(colors.poweredBy, backdrop))
        }
    }

    // -----------------------------------------------------------------
    // Listing card (full-bleed photo, title, price, seller line)
    // -----------------------------------------------------------------

    /** A listing card. [e2eId]: its resource-id for UI tests ([SellwildE2EIds]); none in an ad row. */
    private class ListingCardView(context: Context, private val e2eId: String? = null) : LinearLayout(context) {
        private val photoView: ImageView
        private val titleView: TextView
        private val priceView: TextView
        private val sellerView: TextView
        private var imageJob: Job? = null

        /** The listing this card draws, for the viewable check. */
        var boundListing: SellwildListing? = null
            private set

        init {
            orientation = VERTICAL
            val sidePad = dp(context, 16)
            val vertPad = dp(context, 8)
            setPadding(sidePad, vertPad, sidePad, vertPad)
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )

            val cardContainer = LinearLayout(context).apply {
                orientation = VERTICAL
                background = GradientDrawable().apply {
                    cornerRadius = dp(context, 12).toFloat()
                    setColor(Color.WHITE)
                }
                // Clip children (the full-bleed photo) to the rounded background
                // outline so the top corners round too — matches the iOS card
                // (cornerRadius + clipsToBounds). Without this the photo overpaints
                // the top corners and only the bottom (white bg) looks rounded.
                clipToOutline = true
                layoutParams = LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            }

            photoView = ImageView(context).apply {
                layoutParams = LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    dp(context, 200),
                )
                scaleType = ImageView.ScaleType.CENTER_CROP
                setBackgroundColor(Color.parseColor("#EEEEEE"))
            }

            val textPad = dp(context, 12)
            val textContainer = LinearLayout(context).apply {
                orientation = VERTICAL
                setPadding(textPad, textPad, textPad, textPad)
                layoutParams = LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                )
            }

            titleView = TextView(context).apply {
                textSize = 15f
                maxLines = 2
                ellipsize = android.text.TextUtils.TruncateAt.END
                setTypeface(typeface, Typeface.BOLD)
                setTextColor(Color.parseColor("#111827"))
            }
            priceView = TextView(context).apply {
                textSize = 18f
                setTypeface(typeface, Typeface.BOLD)
                setPadding(0, dp(context, 4), 0, 0)
            }
            sellerView = TextView(context).apply {
                textSize = 11f
                setTextColor(Color.parseColor("#6B7280"))
                setPadding(0, dp(context, 6), 0, 0)
            }

            textContainer.addView(titleView)
            textContainer.addView(priceView)
            textContainer.addView(sellerView)

            cardContainer.addView(photoView)
            cardContainer.addView(textContainer)

            addView(cardContainer)
        }

        fun bind(listing: SellwildListing, priceColor: Int, hooks: CardHooks) {
            boundListing = listing
            // A local car (and a slice card beside the cars) shows its place on
            // the price line, no seller line and a one-line title (spec 3.7).
            val look = hooks.look(listing)
            val carLook = look.carLook
            titleView.text = listing.title
            titleView.maxLines = if (carLook) 1 else 2
            priceView.text = priceLine(Format.price(listing.currency, listing.price), look.place)
            priceView.setTextColor(priceColor)
            sellerView.text = Format.seller(listing.user)
            sellerView.visibility = if (carLook) GONE else VISIBLE
            setOnClickListener { hooks.onTap(listing) }
            isClickable = true
            isFocusable = true
            loadImage(listing.photos.firstOrNull()?.url)
            hooks.onDrawn(listing)
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            SellwildE2EIds.apply(info, e2eId)
        }

        /** The price, then the place in smaller grey text, on one line. */
        private fun priceLine(price: String, place: String?): CharSequence {
            // A look's place is trimmed text or null, never empty.
            if (place == null) return price
            val out = SpannableStringBuilder(price)
            if (price.isNotEmpty()) out.append("  ")
            val start = out.length
            out.append(place)
            val end = out.length
            out.setSpan(StyleSpan(Typeface.NORMAL), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            out.setSpan(AbsoluteSizeSpan(PLACE_TEXT_SP, true), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            out.setSpan(ForegroundColorSpan(Color.parseColor("#6B7280")), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            return out
        }

        private fun loadImage(url: String?) {
            imageJob?.cancel()
            photoView.setImageDrawable(null)
            photoView.setBackgroundColor(Color.parseColor("#EEEEEE"))
            if (url.isNullOrEmpty()) return
            val cached = FeedImages.cached(url)
            if (cached != null) {
                photoView.setImageBitmap(cached)
                return
            }
            imageJob = imageScope.launch {
                val bmp = withContext(FeedImages.io) { FeedImages.load(url) }
                if (bmp != null) {
                    FeedImages.remember(url, bmp)
                    photoView.setImageBitmap(bmp)
                }
            }
        }
    }

    // -----------------------------------------------------------------
    // Ad row (wraps SellwildAdView)
    // -----------------------------------------------------------------

    /** One ad row's ad and what its slot shows. It can move to another row view ([RowAds]). */
    private class RowAd(val view: SellwildAdView, val zoneId: String) {
        /** The feed row it is for: its name ([FeedSchedule.keys]) and its place. */
        var key = ""
        var row = 0

        /** The row view it is in; null while it is kept for a row that is off screen. */
        var host: AdRowView? = null

        /** The listing the house card shows now, or null while the ad slot shows. */
        var shownHouse: SellwildListing? = null

        /** The last answer was a no-fill and no house card has gone up for it. */
        var needsHouse = false

        /**
         * Bumped when the slot moves on (a fill, another no-fill, another row view), so a house
         * pick still waiting for the extra cars is dropped.
         */
        var houseToken = 0
    }

    /**
     * The feed's live ads, on screen or not (RecyclerView's cache and pool hold the row views
     * of ones that are off it).
     *
     * RecyclerView hands a row any row view that was recycled, and an ad in a view that goes to
     * another zone is torn down. That is right while the reader scrolls. But when the cards come
     * in between ads that are up already (spec 8.3), the ads they push off screen must neither
     * be lost nor asked for again: [keep] holds each for its row, and [place] gives it back,
     * whatever row view the row gets.
     */
    private class RowAds {
        private val all = LinkedHashSet<RowAd>()
        private val kept = HashMap<String, RowAd>()

        fun add(ad: RowAd) {
            all += ad
        }

        /** Holds the ads of the rows named [keys] for them; an ad in no row view that is not needed goes. */
        fun keep(keys: Set<String>) {
            kept.clear()
            // Two row views can have had the same row: the one on screen has its ad.
            for (ad in all.sortedByDescending { it.view.isAttachedToWindow }) {
                if (ad.key in keys) kept.getOrPut(ad.key) { ad }
            }
            all.filter { it.host == null && kept[it.key] !== it }.forEach(::destroy)
        }

        /**
         * Before [view] is bound to the row named [key]: puts in the ad kept for that row, and
         * saves the one kept for another.
         */
        fun place(view: AdRowView, key: String) {
            val own = kept.remove(key)
            val current = view.ad
            if (current != null && current !== own) {
                val forAnother = kept[current.key] === current
                if (forAnother) view.release() else if (own != null) destroy(current)
            }
            if (own != null && own !== current) view.adopt(own)
        }

        /** The listings the house cards show. */
        fun houseListings(): List<SellwildListing> = all.mapNotNull { it.shownHouse }

        /** Without destroy() its refresh keeps auctioning on a detached view (a leak + invalid traffic). */
        fun destroy(ad: RowAd) {
            all -= ad
            ad.view.listener = null
            ad.view.destroy()
            ad.host?.release()
        }

        fun destroyAll() {
            kept.clear()
            all.toList().forEach(::destroy)
        }
    }

    private class AdRowView(
        context: Context,
        private val size: AdSize,
        private val hooks: RowHooks,
        private val ads: RowAds,
    ) : FrameLayout(context) {
        /** What one bind shows: the zone and its slot, and the house card to fall back to. */
        @Suppress("LongParameterList") // a plain holder, one field per thing the row reads
        class Binding(
            val config: SellwildConfig,
            /** The row's name, the same wherever the row moves. */
            val key: String,
            val zoneId: String,
            val gpid: String?,
            /** The feed row, for the detailed events and to tell a new row from a rebind. */
            val row: Int,
            /** `banner.pos` for this row, or null to send none (MOBILE_BANNER_POS). */
            val bannerPos: Int?,
            val priceColor: Int,
            /**
             * Picks the house card's listing, an extra car or one of the feed's (null: there is
             * none yet). Null for a banner, which is too small for a card.
             */
            val pickHouse: (((SellwildListing?) -> Unit) -> Unit)?,
        )

        /** The ad in this row view. */
        var ad: RowAd? = null
            private set

        // Full-width listing fallback shown when the ad no-fills and no CMS house
        // IMAGE is configured — the SAME card as organic listings, so it's
        // pixel-identical, and it grows the row to its natural height.
        private val fallbackCard = ListingCardView(context)

        // A CMS house IMAGE renders in-slot via the ad view (MREC), so when one is
        // configured we keep the fixed slot instead of the full-width card.
        private var hasHouseImage = false

        // Set by every bind() before the row's ad view exists, so it is always set
        // when an ad callback fires.
        private lateinit var binding: Binding

        /** The listing the house card shows now, or null while the ad slot shows. */
        val shownHouseListing: SellwildListing? get() = ad?.shownHouse
        private val slotPad = dp(context, 8)

        init {
            layoutParams = LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            setPadding(slotPad, slotPad, slotPad, slotPad)
            fallbackCard.visibility = GONE
            addView(
                fallbackCard,
                LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT),
            )
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            SellwildE2EIds.apply(info, SellwildE2EIds.FEED_AD)
        }

        fun bind(binding: Binding) {
            this.binding = binding
            this.hasHouseImage =
                SellwildHouseAd.resolve(binding.config.remoteJson, binding.zoneId, size.width, size.height) != null

            val current = ad
            if (current != null && current.zoneId == binding.zoneId) {
                rebind(current)
                return
            }
            // This row view goes to a DIFFERENT zone, so its old ad is finished.
            current?.let(ads::destroy)
            val next = newAd(binding).also(ads::add)
            adopt(next)
            next.view.load()
        }

        /**
         * Reused for the same zone: keep the ad view (and its refresh cadence). For another row
         * of that zone, the row gets its own refresh cap and GPID; the same row again (a rebind)
         * changes nothing. Its house card is redrawn, or goes up now if there was no listing for
         * it before.
         */
        private fun rebind(current: RowAd) {
            current.key = binding.key
            if (current.row != binding.row) {
                current.row = binding.row
                current.view.feedRow = binding.row
                current.view.bannerPosition = binding.bannerPos
                current.view.beginNewPlacement(binding.gpid)
            } else {
                current.view.gpidOverride = binding.gpid
            }
            val shown = current.shownHouse
            if (shown != null) {
                fallbackCard.bind(shown, binding.priceColor, hooks.card)
            } else if (current.needsHouse) {
                onNoFill(current)
            }
        }

        /** Takes [next] in, out of the row view it is in. The next [bind] is for its row. */
        fun adopt(next: RowAd) {
            next.host?.release()
            next.host = this
            ad = next
            addView(next.view)
            layOut(next)
        }

        /** Lets the ad go, as it is. */
        fun release() {
            val old = ad ?: return
            ad = null
            old.host = null
            old.houseToken++
            removeView(old.view)
        }

        private fun newAd(binding: Binding): RowAd {
            val view = SellwildAdView(context)
            val zoneId = binding.zoneId
            val rowAd = RowAd(view, zoneId)
            rowAd.key = binding.key
            rowAd.row = binding.row
            // Share the feed's surface guard so firstAdViewed fires once for
            // the whole feed, not once per ad row (web parity).
            view.firstAdViewedGuard = hooks.surfaceGuard
            view.feedRow = binding.row
            view.layoutParams = LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER_HORIZONTAL,
            )
            // The feed owns the LISTING fallback (rendered full-width below);
            // the ad view only handles a house IMAGE backdrop in-slot.
            view.houseFallbackListing = null
            // Inherit ad-stack from CDN config so feed ads respect AD_STACK / AD_STACK_BY_ZONE
            view.adStackOverride = SellwildAdStack.resolve(binding.config.remoteJson, zoneId, null)
            // Inject the feed-computed GPID (base, or base#n for a shared
            // base) before setup() so the prebidOnly imp-ext picks it up.
            view.gpidOverride = binding.gpid
            view.bannerPosition = binding.bannerPos
            view.listener = listenerOf(rowAd, hooks)
            view.setup(binding.config, size, zoneId)
            return rowAd
        }

        /** No-fill. A CMS house image (if any) renders in-slot via the ad view; else a listing card. */
        private fun onNoFill(ad: RowAd) {
            val pick = binding.pickHouse
            if (hasHouseImage || pick == null) {
                ad.needsHouse = false
                showAdSlot(ad)
                return
            }
            val token = ++ad.houseToken
            pick { chosen ->
                if (token == ad.houseToken) {
                    if (chosen == null) showAdSlot(ad) else showFallbackCard(ad, chosen)
                }
            }
        }

        /** The slot as [ad] has it: the fixed slot, or the full-width card the ad makes way for. */
        private fun layOut(ad: RowAd) {
            val card = ad.shownHouse != null
            // The card carries its own 16dp/8dp insets, so zero the slot padding to match
            // the organic listing rows exactly.
            val pad = if (card) 0 else slotPad
            setPadding(pad, pad, pad, pad)
            fallbackCard.visibility = if (card) VISIBLE else GONE
            ad.view.visibility = if (card) GONE else VISIBLE
            requestLayout()
            hooks.onRowResize()
        }

        /** Show the fixed MREC ad slot (paid creative or in-slot house image). */
        private fun showAdSlot(ad: RowAd) {
            ad.shownHouse = null
            layOut(ad)
        }

        /** Swap to the full-width listing fallback and grow the row to fit it. */
        private fun showFallbackCard(ad: RowAd, listing: SellwildListing) {
            ad.shownHouse = listing
            ad.needsHouse = false
            fallbackCard.bind(listing, binding.priceColor, hooks.card)
            hooks.card.onHouseShown(listing)
            hooks.onHouseImpression(ad.zoneId)
            SellwildEventQueue.shared(context).trackDetail {
                hooks.surfaceGuard.houseAdImpression(binding.row, ad.zoneId, size.width, size.height, listing.id)
            }
            layOut(ad)
        }

        private companion object {
            /** An ad's callbacks: they go to the row view it is in at the time, if any. */
            fun listenerOf(ad: RowAd, hooks: RowHooks) = object : SellwildAdView.Listener {
                override fun onAdLoaded(adView: SellwildAdView) {
                    // Paid creative filled — show the ad slot (shrink the row
                    // back if a fallback card had grown it). A render retry can fill
                    // while a house pick is still waiting: that pick is dropped.
                    ad.houseToken++
                    ad.needsHouse = false
                    ad.shownHouse = null
                    ad.host?.showAdSlot(ad)
                }
                override fun onAdResize(adView: SellwildAdView, width: Int, height: Int) {
                    // The creative resized the slot (multi-size shrink to the
                    // won size, outstream video, or the capped native template).
                    // Re-measure the row so the feed height tracks the actual
                    // ad height instead of the reserved bounding box.
                    hooks.onRowResize()
                }
                override fun onAdImpression(adView: SellwildAdView, zoneId: String) {
                    hooks.onImpression(zoneId)
                }
                override fun onHouseAdImpression(adView: SellwildAdView, zoneId: String) {
                    // Fired when the ad view's own house IMAGE backdrop shows.
                    hooks.onHouseImpression(zoneId)
                }
                override fun onAdClicked(adView: SellwildAdView) {
                    hooks.onClick(ad.zoneId)
                }
                override fun onAdFailed(adView: SellwildAdView, message: String) {
                    ad.needsHouse = true
                    // Off screen, in no row view: the house card goes up when its row is back.
                    ad.host?.onNoFill(ad)
                }
            }
        }
    }

    companion object {
        /** A card's look with no load behind it: a plain card. */
        private val PLAIN_LOOK = SellwildCardLook(false, null)
        private const val TYPE_HEADER = 0
        private const val TYPE_LISTING = 1
        private const val TYPE_GAM = 2
        private const val TYPE_DIRECT = 3
        private const val TYPE_BANNER = 4
        private const val TYPE_PLACEHOLDER = 5

        // About the height of a listing card, so the feed barely moves when
        // the listings replace their stand-ins.
        private const val PLACEHOLDER_HEIGHT_DP = 280

        // notifyItemChanged payload: rebind the same holder, no change animation.
        private val REBIND = Any()

        /** The SDK's SharedPreferences (the events queue's too): the step store lives here. */
        private const val PREFS_NAME = "sellwild_sdk"

        /** How often the viewable check runs while a feed is on screen. */
        private const val TICK_MS = 250L

        /** The place on a local car's price line, in sp. */
        private const val PLACE_TEXT_SP = 13

        private val imageScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

        /** Builds the listings client for each load. Tests install one that answers in-process. */
        @Volatile
        internal var apiClient: (Context) -> SellwildAPIClient = ::SellwildAPIClient

        private fun dp(context: Context, value: Int): Int = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            context.resources.displayMetrics,
        ).toInt()
    }
}

/**
 * Listing photos for the feed's cards: a memory cache, and a loader that runs off the main
 * thread. A photo that cannot be had leaves the grey placeholder and is reported once per
 * load: feed.image.network when the download fails, feed.image.invalid when the URL is refused
 * (not http(s), or a data: URI without a payload), too large, or not an image. An Error from
 * the decoder (OutOfMemoryError on a huge photo) is feed.image.invalid too: the loads run in a
 * coroutine on the main thread, where an uncaught Error would kill the host app.
 */
internal object FeedImages {
    private val memory = LruCache<String, Bitmap>(32)

    private val streamDecoder: (URL) -> Bitmap? = { url -> url.openStream().use { BitmapFactory.decodeStream(it) } }
    private val bytesDecoder: (ByteArray) -> Bitmap? = { bytes -> BitmapFactory.decodeByteArray(bytes, 0, bytes.size) }

    /** Where loads run. Tests run them in place. */
    @Volatile
    internal var io: CoroutineDispatcher = Dispatchers.IO

    /** Downloads and decodes a remote photo; null when the bytes are not an image. Tests replace it. */
    @Volatile
    internal var fetch: (URL) -> Bitmap? = streamDecoder

    /** Decodes inline (data: URI) bytes; null when they are not an image. Tests replace it. */
    @Volatile
    internal var decode: (ByteArray) -> Bitmap? = bytesDecoder

    fun cached(url: String): Bitmap? = memory.get(url)

    fun remember(url: String, bitmap: Bitmap) {
        memory.put(url, bitmap)
    }

    /** One photo, on [io]: a data: URI decodes inline (size-capped), an http(s) URL downloads. */
    fun load(url: String): Bitmap? = when (val source = HouseImages.source(url)) {
        is HouseImages.Source.Refused -> invalid(source.reason, url = source.url)
        is HouseImages.Source.Inline -> decodeInline(source.base64)
        is HouseImages.Source.Remote -> loadRemote(source.url, url)
    }

    private fun decodeInline(base64: String): Bitmap? {
        val bytes = try {
            Base64.decode(base64, Base64.DEFAULT)
        } catch (e: IllegalArgumentException) {
            return invalid("data URI is not base64", error = e)
        }
        if (bytes.size > SellwildSafeUrl.MAX_IMAGE_BYTES) return invalid("image over 8 MiB")
        val bitmap = try {
            decode(bytes)
        } catch (e: Throwable) {
            // Bytes under 8 MiB can still decode to a bitmap too big for memory (OutOfMemoryError).
            return invalid(NOT_DECODED, error = e)
        }
        return bitmap ?: invalid(NOT_DECODED)
    }

    private fun loadRemote(url: URL, text: String): Bitmap? {
        val bitmap = try {
            fetch(url)
        } catch (e: Exception) {
            SellwildFailures.log(
                code = SellwildFailureCode.FEED_IMAGE_NETWORK,
                component = SellwildFailureComponent.FEED,
                severity = SellwildFailureSeverity.WARN,
                error = e,
                url = text,
            )
            return null
        } catch (e: Error) {
            // The download finished but the photo decodes to a bitmap too big for memory
            // (OutOfMemoryError): the photo is the problem, not the network.
            return invalid(NOT_DECODED, url = text, error = e)
        }
        return bitmap ?: invalid(NOT_DECODED, url = text)
    }

    private fun invalid(message: String, url: String? = null, error: Throwable? = null): Bitmap? {
        SellwildFailures.log(
            code = SellwildFailureCode.FEED_IMAGE_INVALID,
            component = SellwildFailureComponent.FEED,
            severity = SellwildFailureSeverity.WARN,
            error = error,
            message = message,
            url = url,
        )
        return null
    }

    private const val NOT_DECODED = "image could not be decoded"

    /** Restores the seams and empties the cache. Tests only. */
    internal fun resetForTests() {
        io = Dispatchers.IO
        fetch = streamDecoder
        decode = bytesDecoder
        memory.evictAll()
    }
}

/**
 * Element ids on the feed's rows, so UI tests (the sample apps' Maestro flows, a partner's
 * UI Automator or Appium tests) can find them. They are listed in contracts/e2e/ids.json;
 * never rename one.
 *
 * UI Automator reads a view's id from its accessibility node (resource-id). An Android
 * resource name cannot hold a dot, so the row sets the node's id itself, as Compose's
 * testTagsAsResourceId does. Screen readers do not read it.
 */
internal object SellwildE2EIds {
    /** Each listing row of [SellwildFeedView]. */
    const val LISTING_CARD = "sw.listing.card"

    /** Each ad row of [SellwildFeedView]. */
    const val FEED_AD = "sw.feed.ad"

    /** Reports [id] as the resource-id of [info]. A null [id] leaves the node as it is. */
    fun apply(info: AccessibilityNodeInfo, id: String?) {
        if (id != null) info.viewIdResourceName = id
    }
}
