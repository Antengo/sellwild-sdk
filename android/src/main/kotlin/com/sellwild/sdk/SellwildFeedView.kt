package com.sellwild.sdk

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.AbsoluteSizeSpan
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.AttributeSet
import android.util.LruCache
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.browser.customtabs.CustomTabsIntent
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView
import androidx.swiperefreshlayout.widget.SwipeRefreshLayout
import com.sellwild.sdk.SellwildFeedView.Row
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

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
         * were attached. RecyclerView lays the item views out on the next frame;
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
     * scroll view (single-scroll pages, e.g. alongside a Taboola feed). When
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
     * The feed's current rendered content height in dp, for imperative reads.
     * Also surfaced push-style via [Listener.onContentHeightChanged].
     */
    val contentHeightDp: Int
        get() = (recycler.measuredHeight / context.resources.displayMetrics.density).toInt()

    /** Last height reported to the listener, so we dedupe repeated values. */
    private var lastReportedHeightDp: Int = -1

    private var config: SellwildConfig? = null
    private var schedule: String = DEFAULT_SCHEDULE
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
    private val extraCarsWaiters = mutableListOf<() -> Unit>()
    private val houseShownIds = HashSet<String>()

    private val refreshLayout: SwipeRefreshLayout
    private val recycler: RecyclerView
    private val adapter = RowAdapter()

    /**
     * One `firstAdViewed` guard for the whole feed surface — the feed is one
     * "page", so every ad row shares it and only the first render across the feed
     * fires `firstAdViewed` (web parity). A new feed instance (screen mount) gets
     * a fresh guard and fires again. See [SellwildFirstAdViewedGuard].
     */
    private val firstAdViewedGuard = SellwildFirstAdViewedGuard()

    init {
        orientation = VERTICAL
        layoutParams = layoutParams ?: LayoutParams(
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

    /** Attach a [SellwildConfig] without kicking off a fetch. */
    fun setup(config: SellwildConfig) {
        this.config = config
        this.schedule = (config.col1?.takeIf { it.isNotBlank() }
            ?: DEFAULT_SCHEDULE).uppercase()
        // Honor the CMS analytics kill switch and stamp the partner before any
        // feed event, as SellwildAdView does for the ads.
        runCatching {
            SellwildEventQueue.shared(context).apply {
                enabled = SellwildEvents.isEnabled(config.remoteJson)
                partnerCode = config.partnerCode
            }
        }
        applyBackground(config)
        adapter.notifyDataSetChanged()
    }

    /**
     * The URL a tap on [listing] opens: the web widget's listing link for this
     * feed load (partner tags, the feed's `sw=` tag, the reader id on
     * sellwild.com links). Use it to open a listing yourself from
     * [Listener.onListingTap]. Null for a listing with no id and no link.
     */
    fun urlFor(listing: SellwildListing): String? {
        val cfg = config ?: return null
        return session?.urlFor(listing) ?: listing.tapUrl(cfg.partnerCode, cfg.bhTag)
    }

    /**
     * Fetch listings and render the feed. If the fetch fails before any load
     * has succeeded, [Listener.onError] fires and the feed still renders the
     * schedule's ad rows (no listings); a later [load] / [refresh] that succeeds
     * replaces them with the full feed.
     */
    fun load() {
        val cfg = config ?: run {
            listener?.onError("SellwildFeedView.load() called before setup()")
            return
        }
        loadJob?.cancel()
        loadJob = scope.launch {
            refreshLayout.isRefreshing = true
            val queue = runCatching { SellwildEventQueue.shared(context) }.getOrNull()
            val sink = queue?.let { q -> SellwildEventSink { e, a, l, attrs -> q.track(e, a, l, attrs) } }
            val uid = queue?.let { q -> runCatching { q.uid; q.storedUid }.getOrNull() }
            val reporter = SellwildFailureReporter(sink, cfg.partnerCode)
            val store = runCatching {
                SellwildPrefsStore(context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE))
            }.getOrNull()
            val steps = SellwildSliceSteps(store, reporter)
            val loader = SellwildFeedLoader(
                fetcher = SellwildHttpFetcher,
                steps = steps,
                reporter = reporter,
                readerId = uid,
                geoState = { SellwildGeoStore.current?.state },
                onPrimaryHeaders = { SellwildAPIClient.seedGeoFromHeaders(it) },
            )
            val result = withContext(Dispatchers.IO) { loader.load(cfg) }
            result.onSuccess { feed ->
                // The last load's feedView goes before this one replaces it.
                session?.finish()
                session = SellwildFeedSession(feed, cfg, steps, reporter, sink, uid)
                resetLoadState()
                listings = feed.listings
                refreshLayout.isRefreshing = false
                loadSucceeded = true
                adapter.rebuild()
                startTicking()
                listener?.onLoad()
                // Reliable "listings bound" signal (count == 0 ⇒ empty/header-only).
                listener?.onFeedReady(listings.size)
            }.onFailure { t ->
                refreshLayout.isRefreshing = false
                // A listings failure must not take the ads down with it. Until a
                // fetch has succeeded there are no listings, and the scheduler
                // still emits the schedule's ad rows (G/D/B) with none — so
                // build those, giving an ads-only feed instead of a bare header.
                // `loadSucceeded` deliberately stays false (re-attach and
                // pull-to-refresh keep retrying the fetch) and onLoad /
                // onFeedReady don't fire; the next successful load rebuilds the
                // rows with listings as usual. After a success we leave the
                // rendered feed alone: a failed refresh keeps the last good rows.
                // skipIfUnchanged: repeated failures (every re-attach retries)
                // must not rebind — and so churn — the live ad rows.
                if (!loadSucceeded) adapter.rebuild(skipIfUnchanged = true)
                listener?.onError(t.message ?: "Failed to load listings")
            }
        }
    }

    /** A new feed load: every card may count again, and the extra cars are its own. */
    private fun resetLoadState() {
        viewability.reset()
        extraCars = null
        extraCarsLoading = false
        extraCarsWaiters.clear()
        houseShownIds.clear()
    }

    /** Force a re-fetch. Wired to SwipeRefreshLayout. */
    fun refresh() = load()

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        startLayoutSelfHealIfEnabled()
        // Self-heal the "config arrived late / detached mid-load during a fast
        // scroll" race: if we have a config but no successful load yet (and none
        // in flight), (re)start the load on re-attach. Deduped by load()'s own
        // loadJob cancel, so a normal setup()+load() isn't double-fetched.
        if (config != null && !loadSucceeded && loadJob?.isActive != true) {
            load()
        }
        startTicking()
    }

    /**
     * The app went to the background (or came back): viewable timers stop,
     * and the load's `feedView` goes out once.
     */
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == VISIBLE) startTicking() else session?.finish()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        stopLayoutSelfHeal()
        // Cancel only the in-flight fetch — NOT the whole scope. `scope.cancel()`
        // is terminal (the scope is a val, never recreated), so cancelling it on a
        // transient detach during fast scroll permanently killed the loader: the
        // in-flight load was dropped with no onLoad/onError, and every later
        // load()/refresh() no-op'd on the dead scope. onAttachedToWindow re-drives
        // an incomplete load instead.
        loadJob?.cancel()
        stopTicking()
        // The feed left the screen: send the load's feedView (once).
        session?.finish()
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
        stopLayoutSelfHeal()
        stopTicking()
        session?.finish()
        session = null
        loadJob?.cancel()
        loadJob = null
        scope.cancel()
        adapter.destroyAdRows()
        recycler.adapter = null
        listener = null
        config = null
        listings = emptyList()
    }

    // ── Viewable cards (spec/FEED-PARITY.md section 6) ───────────────────────

    private val tick = object : Runnable {
        override fun run() {
            if (!ticking) return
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
        try {
            val visible = HashMap<String, Double>()
            val byKey = HashMap<String, SellwildListing>()
            for (i in 0 until recycler.childCount) {
                val child = recycler.getChildAt(i)
                val pos = recycler.getChildAdapterPosition(child)
                if (pos == RecyclerView.NO_POSITION) continue
                val (key, listing, card) = when (child) {
                    is ListingCardView -> Triple("L:$pos", child.boundListing ?: continue, child)
                    is AdRowView -> Triple("H:$pos", child.shownHouseListing ?: continue, child)
                    else -> continue
                }
                val share = if (card.isShown && card.getGlobalVisibleRect(visibleRect)) {
                    SellwildViewability.share(card.width, card.height, visibleRect.width(), visibleRect.height())
                } else {
                    0.0
                }
                visible[key] = share
                byKey[key] = listing
            }
            val foreground = windowVisibility == VISIBLE
            for (key in viewability.update(SystemClock.uptimeMillis(), visible, foreground)) {
                byKey[key]?.let { s.cardViewable(it) }
            }
        } catch (_: Throwable) {
            // Counting never takes the feed down.
        }
    }

    /** A card drew [listing]: count its file and send the load's `view` on the first. */
    private fun onCardDrawn(listing: SellwildListing) {
        session?.cardDrawn(listing)
    }

    private fun lookOf(listing: SellwildListing): SellwildCardLook? = session?.look(listing)

    // ── House cards from the extra car files (spec section 3.4) ───────────────

    /**
     * The listing an empty ad slot shows as a house card: with a car lane on,
     * a car from the lane's extra files (fetched on the first house card,
     * waited for at most 1.5 s), else [fallback] from the feed.
     */
    private fun resolveHouseListing(position: Int, fallback: SellwildListing?, done: (SellwildListing?) -> Unit) {
        val more = session?.load?.moreCars
        if (more == null) {
            done(fallback)
            return
        }
        extraCars?.let { cars ->
            done(pickExtraCar(cars, position) ?: fallback)
            return
        }
        var settled = false
        val finish = {
            if (!settled) {
                settled = true
                done(pickExtraCar(extraCars.orEmpty(), position) ?: fallback)
            }
        }
        extraCarsWaiters += finish
        postDelayed({ finish() }, SellwildLocalFeeds.EXTRA_CARS_WAIT_MS)
        if (extraCarsLoading) return
        extraCarsLoading = true
        val forSession = session
        scope.launch {
            val cars = runCatching { withContext(Dispatchers.IO) { more() } }.getOrNull().orEmpty()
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
        val shown = rows.mapNotNull { (it as? Row.Listing)?.listing }
        val ids = shown.mapTo(HashSet()) { it.id }.apply { addAll(houseShownIds) }
        val titles = shown.mapTo(HashSet()) { SellwildLocalFeeds.titleKey(it.title) }
        val kinds = shown.mapTo(HashSet()) { SellwildLocalFeeds.carKind(it.title) }
        val beside = listOf(position - 1, position + 1).mapNotNull { (rows.getOrNull(it) as? Row.Listing)?.listing }
            .mapTo(HashSet()) { SellwildLocalFeeds.carKind(it.title) }
        return SellwildLocalFeeds.pickExtraCar(cars, SellwildLocalFeeds.PageCars(ids, titles, kinds, beside))
    }

    // ── Layout self-heal (default OFF; see [layoutSelfHeal]) ──────────────────
    private var selfHealListener: android.view.ViewTreeObserver.OnGlobalLayoutListener? = null

    private fun isLayoutSelfHealEnabled(): Boolean {
        if (layoutSelfHeal) return true
        val obj = config?.remoteJson?.let { runCatching { JSONObject(it) }.getOrNull() } ?: return false
        if (!obj.has("MOBILE_LAYOUT_SELF_HEAL") || obj.isNull("MOBILE_LAYOUT_SELF_HEAL")) return false
        return when (val v = obj.get("MOBILE_LAYOUT_SELF_HEAL")) {
            is Boolean -> v
            is Number -> v.toInt() != 0
            is String -> v.lowercase() in setOf("1", "true", "yes", "on")
            else -> false
        }
    }

    private fun startLayoutSelfHealIfEnabled() {
        if (selfHealListener != null || !isLayoutSelfHealEnabled()) return
        val l = android.view.ViewTreeObserver.OnGlobalLayoutListener { healLayoutIfCollapsed() }
        selfHealListener = l
        viewTreeObserver.addOnGlobalLayoutListener(l)
    }

    private fun stopLayoutSelfHeal() {
        selfHealListener?.let { viewTreeObserver.removeOnGlobalLayoutListener(it) }
        selfHealListener = null
    }

    /**
     * If this view is 0-sized while its parent has real bounds (the RN /
     * custom-wrapper case where the host didn't measure our children), force a
     * measure + layout to fill the parent. Converges once sized.
     */
    private fun healLayoutIfCollapsed() {
        if (width != 0 && height != 0) return
        val p = parent as? View ?: return
        val w = p.width
        val h = p.height
        if (w <= 0 || h <= 0) return
        measure(
            View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY),
        )
        layout(0, 0, w, h)
    }

    private fun applyBackground(config: SellwildConfig) {
        val bg = parseColor(config.priceColor, fallback = Color.parseColor("#0A1F3D"))
        setBackgroundColor(bg)
        refreshLayout.setProgressBackgroundColorSchemeColor(bg)
    }

    // -----------------------------------------------------------------
    // Row scheduler
    // -----------------------------------------------------------------

    // Internal (not private) only so the pure [SellwildFeedScheduler] and its
    // JVM unit tests can name the rows.
    internal sealed class Row {
        object Header : Row()
        data class Listing(val listing: SellwildListing) : Row()
        // Ad rows carry the resolved GPID value for their slot (base, or base#n
        // when the same base is shared by more than one slot on this screen).
        data class GamAd(val zoneId: String, val gpid: String? = null) : Row()
        data class DirectAd(val zoneId: String, val gpid: String? = null) : Row()
        data class Banner(val zoneId: String, val gpid: String? = null) : Row()
    }

    private fun buildRows(): List<Row> =
        SellwildFeedScheduler.buildRows(config, schedule, listings)

    /**
     * Pick a listing to house-backfill an ad slot with when no CMS house image
     * is configured. Prefers listings that actually have a photo (a photoless
     * listing renders a grey placeholder), rotating by position so adjacent ad
     * slots don't repeat. Excludes listings already rendered as a normal
     * [Row.Listing] row in [currentRows] so an ad-slot backfill never
     * duplicates a listing already shown elsewhere in the feed — falls back to
     * a duplicate only if every candidate is already shown (see
     * [SellwildHouseAd.pickListing]). Null when there are no listings to draw
     * from.
     */
    private fun houseListingFor(position: Int, currentRows: List<Row>): SellwildListing? {
        val shownIds = currentRows.mapNotNull { (it as? Row.Listing)?.listing?.id }.toSet()
        return SellwildHouseAd.pickListing(listings, position, shownIds)
    }

    // -----------------------------------------------------------------
    // Adapter
    // -----------------------------------------------------------------

    private inner class RowAdapter : RecyclerView.Adapter<RecyclerView.ViewHolder>() {
        private var rows: List<Row> = listOf(Row.Header)
        // Every ad row this adapter created, attached or not (RecyclerView's
        // cache / pool hold detached ones), so destroy() can reach them all.
        private val adRows = mutableSetOf<AdRowView>()

        /**
         * Recompute the rows from the schedule + current listings and rebind.
         * [skipIfUnchanged] leaves the adapter untouched when the rows come out
         * identical, so the live ad rows keep their ad views.
         */
        fun rebuild(skipIfUnchanged: Boolean = false) {
            val next = buildRows()
            if (skipIfUnchanged && next == rows) return
            rows = next
            notifyDataSetChanged()
        }

        override fun getItemCount(): Int = rows.size

        override fun getItemViewType(position: Int): Int = when (rows[position]) {
            is Row.Header -> TYPE_HEADER
            is Row.Listing -> TYPE_LISTING
            is Row.GamAd -> TYPE_GAM
            is Row.DirectAd -> TYPE_DIRECT
            is Row.Banner -> TYPE_BANNER
        }

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder {
            return when (viewType) {
                TYPE_HEADER -> HeaderHolder(HeaderView(parent.context))
                TYPE_LISTING -> ListingHolder(ListingCardView(parent.context))
                TYPE_GAM, TYPE_DIRECT -> AdHolder(AdRowView(parent.context, AdSize.MREC_300x250).also { adRows += it })
                TYPE_BANNER -> AdHolder(AdRowView(parent.context, AdSize.BANNER_320x50).also { adRows += it })
                else -> throw IllegalArgumentException("Unknown viewType=$viewType")
            }
        }


        fun destroyAdRows() {
            adRows.forEach { it.destroyAd() }
            adRows.clear()
        }

        fun currentRows(): List<Row> = rows

        override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {
            val cfg = config ?: return
            when (val row = rows[position]) {
                is Row.Header -> (holder as HeaderHolder).view.bind(cfg, ::openUrl)
                is Row.Listing -> (holder as ListingHolder).view.bind(cfg, row.listing, cardHooks)
                // MREC can house-backfill with a full-width listing card (same as
                // organic listings) when no CMS image is set; a 320x50 banner is
                // too small for a card, so it gets none.
                is Row.GamAd -> (holder as AdHolder).view.bind(cfg, row.zoneId, row.gpid, ::onAdImpression, ::onHouseAdImpression, ::onAdClick, houseListingFor(position, rows), cardHooks, houseResolverFor(position), ::onAdRowResize, firstAdViewedGuard)
                is Row.DirectAd -> (holder as AdHolder).view.bind(cfg, row.zoneId, row.gpid, ::onAdImpression, ::onHouseAdImpression, ::onAdClick, houseListingFor(position, rows), cardHooks, houseResolverFor(position), ::onAdRowResize, firstAdViewedGuard)
                is Row.Banner -> (holder as AdHolder).view.bind(cfg, row.zoneId, row.gpid, ::onAdImpression, ::onHouseAdImpression, ::onAdClick, null, cardHooks, null, ::onAdRowResize, firstAdViewedGuard)
            }
        }
    }

    private class HeaderHolder(val view: HeaderView) : RecyclerView.ViewHolder(view)
    private class ListingHolder(val view: ListingCardView) : RecyclerView.ViewHolder(view)
    private class AdHolder(val view: AdRowView) : RecyclerView.ViewHolder(view)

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
     * tap is counted and sends `click` / `clickLotlinx` (spec section 7.1).
     */
    private fun handleFeedListingTap(listing: SellwildListing) {
        val cfg = config ?: return
        val url = session?.tap(listing) ?: listing.tapUrl(cfg.partnerCode, cfg.bhTag)
        val handled = listener?.onListingTap(listing) ?: false
        if (!handled) openUrl(url)
    }

    /** What a card asks of the feed: its tap, its draw, and its look. */
    private interface CardHooks {
        fun onTap(listing: SellwildListing)
        fun onDrawn(listing: SellwildListing)
        fun look(listing: SellwildListing): SellwildCardLook?
        fun onHouseShown(listing: SellwildListing)
    }

    private val cardHooks = object : CardHooks {
        override fun onTap(listing: SellwildListing) = handleFeedListingTap(listing)
        override fun onDrawn(listing: SellwildListing) = onCardDrawn(listing)
        override fun look(listing: SellwildListing): SellwildCardLook? = lookOf(listing)
        override fun onHouseShown(listing: SellwildListing) {
            listing.id.takeIf { it.isNotEmpty() }?.let { houseShownIds += it }
        }
    }

    private fun houseResolverFor(position: Int): (SellwildListing?, (SellwildListing?) -> Unit) -> Unit =
        { fallback, done -> resolveHouseListing(position, fallback, done) }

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
            if (!url.isNullOrEmpty()) listener?.onError("Refused to open non-http(s) URL")
            return
        }
        try {
            CustomTabsIntent.Builder().build().launchUrl(context, uri)
        } catch (t: Throwable) {
            listener?.onError("Failed to open URL: ${t.message}")
        }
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
            titleView.setTextColor(parseColor(config.titleColor, fallback = Color.WHITE))
            poweredByView.setTextColor(
                parseColor(config.linkColor, fallback = Color.parseColor("#9CA3AF"))
            )
            val partnerUrl = config.partnerUrl
            titleView.setOnClickListener(
                if (!partnerUrl.isNullOrEmpty()) View.OnClickListener { openUrl(partnerUrl) } else null
            )
            poweredByView.setOnClickListener { openUrl("https://sellwild.com") }
        }
    }

    // -----------------------------------------------------------------
    // Listing card (full-bleed photo, title, price, seller line)
    // -----------------------------------------------------------------

    private class ListingCardView(context: Context) : LinearLayout(context) {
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

        fun bind(config: SellwildConfig, listing: SellwildListing, hooks: CardHooks) {
            boundListing = listing
            // A local car (and a slice card beside the cars) shows its place on
            // the price line, no seller line and a one-line title (spec 3.7).
            val look = hooks.look(listing)
            val carLook = look?.carLook == true
            titleView.text = listing.title
            titleView.maxLines = if (carLook) 1 else 2
            priceView.text = priceLine(formatPrice(listing.currency, listing.price), look?.place)
            priceView.setTextColor(parseColor(config.linkColor, fallback = Color.parseColor("#2563EB")))
            sellerView.text = formatSeller(listing.user)
            sellerView.visibility = if (carLook) GONE else VISIBLE
            setOnClickListener { hooks.onTap(listing) }
            isClickable = true
            isFocusable = true
            loadImage(listing.photos.firstOrNull()?.url)
            hooks.onDrawn(listing)
        }

        /** The price, then the place in smaller grey text, on one line. */
        private fun priceLine(price: String, place: String?): CharSequence {
            if (place.isNullOrEmpty()) return price
            val out = SpannableStringBuilder(price)
            if (price.isNotEmpty()) out.append("  ")
            val start = out.length
            out.append(place)
            val end = out.length
            out.setSpan(StyleSpan(Typeface.NORMAL), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            out.setSpan(AbsoluteSizeSpan(13, true), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            out.setSpan(ForegroundColorSpan(Color.parseColor("#6B7280")), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            return out
        }

        private fun loadImage(url: String?) {
            imageJob?.cancel()
            photoView.setImageDrawable(null)
            photoView.setBackgroundColor(Color.parseColor("#EEEEEE"))
            if (url.isNullOrEmpty()) return
            val cached = imageCache.get(url)
            if (cached != null) {
                photoView.setImageBitmap(cached)
                return
            }
            imageJob = imageScope.launch {
                val bmp = withContext(Dispatchers.IO) {
                    runCatching { decodeImage(url) }.getOrNull()
                }
                if (bmp != null) {
                    imageCache.put(url, bmp)
                    photoView.setImageBitmap(bmp)
                }
            }
        }

        private fun decodeImage(url: String): Bitmap? {
            if (url.startsWith("data:")) {
                val comma = url.indexOf(',')
                if (comma < 0) return null
                val payload = url.substring(comma + 1)
                val bytes = android.util.Base64.decode(payload, android.util.Base64.DEFAULT)
                if (bytes.size > SellwildSafeUrl.MAX_IMAGE_BYTES) return null
                return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            }
            // http/https only — reject file:// (listing photo URLs are remote data).
            val safe = SellwildSafeUrl.imageUrl(url) ?: return null
            return safe.openStream().use { BitmapFactory.decodeStream(it) }
        }

        private fun formatPrice(currency: String?, price: String?): String {
            val value = price?.toDoubleOrNull() ?: return ""
            val sym = when (currency?.uppercase()) {
                "USD", null -> "$"
                "EUR" -> "€"
                "GBP" -> "£"
                else -> "$"
            }
            return if (value % 1.0 == 0.0) "$sym${value.toInt()}" else "$sym${"%.2f".format(value)}"
        }

        private fun formatSeller(user: SellwildUser?): String {
            if (user == null) return "sellwild.com"
            val first = user.firstName.takeIf { it.isNotBlank() }?.uppercase() ?: "SELLER"
            val lastInit = user.lastName.takeIf { it.isNotBlank() }?.uppercase()?.firstOrNull()
            val name = if (lastInit != null) "$first $lastInit." else first
            return "$name  |  sellwild.com"
        }
    }

    // -----------------------------------------------------------------
    // Ad row (wraps SellwildAdView)
    // -----------------------------------------------------------------

    private class AdRowView(context: Context, private val size: AdSize) : FrameLayout(context) {
        private var adView: SellwildAdView? = null
        // Full-width listing fallback shown when the ad no-fills and no CMS house
        // IMAGE is configured — the SAME card as organic listings, so it's
        // pixel-identical, and it grows the row to its natural height.
        private val fallbackCard = ListingCardView(context)
        private var boundZoneId: String? = null
        private var config: SellwildConfig? = null
        private var houseListing: SellwildListing? = null
        // A CMS house IMAGE renders in-slot via the ad view (MREC), so when one is
        // configured we keep the fixed slot instead of the full-width card.
        private var hasHouseImage = false
        private var onHouseImpression: ((String) -> Unit)? = null
        private var hooks: CardHooks? = null

        /** Picks the house card's listing (an extra car, else [houseListing]); null: [houseListing] as is. */
        private var resolveHouse: ((SellwildListing?, (SellwildListing?) -> Unit) -> Unit)? = null

        /** Bumped on each new zone, so a late house pick for an old binding is dropped. */
        private var bindGen = 0

        /** The listing the house card shows now, or null while the ad slot shows. */
        var shownHouseListing: SellwildListing? = null
            private set
        // Notifies the feed that this row's height changed so it can force the
        // recycler to re-measure and re-emit content height (embedded mode).
        private var onRowResize: (() -> Unit)? = null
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

        fun bind(
            config: SellwildConfig,
            zoneId: String,
            gpid: String?,
            onImpression: (String) -> Unit,
            onHouseImpression: (String) -> Unit,
            onClick: (String) -> Unit,
            houseListing: SellwildListing?,
            hooks: CardHooks,
            resolveHouse: ((SellwildListing?, (SellwildListing?) -> Unit) -> Unit)?,
            onRowResize: () -> Unit,
            surfaceGuard: SellwildFirstAdViewedGuard,
        ) {
            this.config = config
            this.houseListing = houseListing
            this.onHouseImpression = onHouseImpression
            this.hooks = hooks
            this.resolveHouse = resolveHouse
            this.onRowResize = onRowResize
            this.hasHouseImage =
                SellwildHouseAd.resolve(config.remoteJson, zoneId, size.width, size.height) != null

            if (boundZoneId == zoneId && adView != null) {
                // Reused for the same zone: keep the ad view (and its refresh
                // cadence). Keep gpidOverride current — the same zone can carry a
                // different occurrence suffix at a different feed position (the
                // in-flight creative's imp-ext is not rebuilt on reuse). Refresh
                // the fallback content if it's currently showing.
                adView?.gpidOverride = gpid
                if (fallbackCard.visibility == VISIBLE) {
                    (shownHouseListing ?: houseListing)?.let { fallbackCard.bind(config, it, hooks) }
                }
                return
            }
            boundZoneId = zoneId
            bindGen++
            // Destroy the outgoing ad view before replacing it. This holder is
            // being rebound to a DIFFERENT zone, so the old view is finished —
            // without destroy() its refresh Handler keeps auctioning/impressing
            // for the old zone on a detached view (a leak + invalid traffic).
            adView?.destroy()
            adView?.let { removeView(it) }
            val ad = SellwildAdView(context).apply {
                // Share the feed's surface guard so firstAdViewed fires once for
                // the whole feed, not once per ad row (web parity).
                firstAdViewedGuard = surfaceGuard
                layoutParams = LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    Gravity.CENTER_HORIZONTAL,
                )
                // The feed owns the LISTING fallback (rendered full-width below);
                // the ad view only handles a house IMAGE backdrop in-slot.
                houseFallbackListing = null
                // Inherit ad-stack from CDN config so feed ads respect AD_STACK / AD_STACK_BY_ZONE
                adStackOverride = SellwildAdStack.resolve(config.remoteJson, zoneId, null)
                // Inject the feed-computed GPID (base, or base#n for a shared
                // base) before setup() so the prebidOnly imp-ext picks it up.
                gpidOverride = gpid
                listener = object : SellwildAdView.Listener {
                    override fun onAdLoaded(adView: SellwildAdView) {
                        // Paid creative filled — show the ad slot (shrink the row
                        // back if a fallback card had grown it).
                        showAdSlot()
                    }
                    override fun onAdResize(adView: SellwildAdView, width: Int, height: Int) {
                        // The creative resized the slot (multi-size shrink to the
                        // won size, outstream video, or the capped native template).
                        // Re-measure the row so the feed height tracks the actual
                        // ad height instead of the reserved bounding box.
                        onRowResize?.invoke()
                    }
                    override fun onAdImpression(adView: SellwildAdView, zoneId: String) {
                        onImpression(zoneId)
                    }
                    override fun onHouseAdImpression(adView: SellwildAdView, zoneId: String) {
                        // Fired when the ad view's own house IMAGE backdrop shows.
                        onHouseImpression(zoneId)
                    }
                    override fun onAdClicked(adView: SellwildAdView) { onClick(zoneId) }
                    override fun onAdFailed(adView: SellwildAdView, message: String) {
                        // No-fill. A CMS house image (if any) renders in-slot via the
                        // ad view; otherwise show the full-width listing fallback.
                        val row = this@AdRowView
                        if (row.hasHouseImage || row.houseListing == null) {
                            showAdSlot()
                        } else {
                            val gen = row.bindGen
                            val resolve = row.resolveHouse
                            if (resolve == null) {
                                showFallbackCard(row.houseListing)
                            } else {
                                resolve(row.houseListing) { chosen -> if (gen == row.bindGen) showFallbackCard(chosen ?: row.houseListing) }
                            }
                        }
                    }
                }
                setup(config, size, zoneId)
            }
            adView = ad
            addView(ad)
            showAdSlot()   // start on the fixed ad slot; swap to the card only on no-fill
            ad.load()
        }

        /** Destroy + detach the ad view; the next [bind] builds a fresh one. */
        fun destroyAd() {
            adView?.let {
                it.listener = null
                it.destroy()
                removeView(it)
            }
            adView = null
            boundZoneId = null
            bindGen++
        }

        /** Show the fixed MREC ad slot (paid creative or in-slot house image). */
        private fun showAdSlot() {
            setPadding(slotPad, slotPad, slotPad, slotPad)
            shownHouseListing = null
            fallbackCard.visibility = GONE
            adView?.visibility = VISIBLE
            requestLayout()
            onRowResize?.invoke()
        }

        /** Swap to the full-width listing fallback and grow the row to fit it. The
         *  card carries its own 16dp/8dp insets, so zero the slot padding to match
         *  the organic listing rows exactly. */
        private fun showFallbackCard(chosen: SellwildListing?) {
            val listing = chosen ?: return showAdSlot()
            val cfg = config ?: return showAdSlot()
            val hooks = hooks ?: return showAdSlot()
            setPadding(0, 0, 0, 0)
            adView?.visibility = GONE
            shownHouseListing = listing
            fallbackCard.bind(cfg, listing, hooks)
            hooks.onHouseShown(listing)
            fallbackCard.visibility = VISIBLE
            onHouseImpression?.invoke(boundZoneId ?: "")
            requestLayout()
            onRowResize?.invoke()
        }
    }

    companion object {
        private const val TYPE_HEADER = 0
        private const val TYPE_LISTING = 1
        private const val TYPE_GAM = 2
        private const val TYPE_DIRECT = 3
        private const val TYPE_BANNER = 4

        private const val DEFAULT_SCHEDULE = "LLGLLGLLG"

        /** The SDK's SharedPreferences (the events queue's too): the step store lives here. */
        private const val PREFS_NAME = "sellwild_sdk"

        /** How often the viewable check runs while a feed is on screen. */
        private const val TICK_MS = 250L

        private val imageScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
        private val imageCache = LruCache<String, Bitmap>(32)

        private fun dp(context: Context, value: Int): Int = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            context.resources.displayMetrics,
        ).toInt()

        private fun parseColor(value: String?, fallback: Int): Int {
            if (value.isNullOrEmpty()) return fallback
            return runCatching { Color.parseColor(value) }.getOrDefault(fallback)
        }
    }
}

/**
 * The feed's row scheduler: turns the COL1 token string + listings + configured
 * zones into the ordered rows the adapter renders. Pure (no Android classes),
 * so it is unit-testable on the JVM.
 *
 * Listing tokens (`L`) are skipped once the listings run out, but ad tokens
 * (`G` / `D` / `B`) always emit a row when a zone is configured — so with ZERO
 * listings (the listings fetch failed, or returned none) the result is the
 * header plus the schedule's ad rows.
 */
internal object SellwildFeedScheduler {

    fun buildRows(
        config: SellwildConfig?,
        schedule: String,
        listings: List<SellwildListing>,
    ): List<Row> {
        val cfg = config ?: return listOf(Row.Header)
        val rows = mutableListOf<Row>(Row.Header)
        val listingsIterator = listings.iterator()
        val gamZones = cfg.mobileZids.toMutableList()
        // First non-blank zone: the CDN can ship MOBILE_BANNER_ZID as "", which
        // must not shadow the BANNER_ZID fallback.
        val bannerZone = listOf(cfg.mobileBannerZid, cfg.bannerZid, cfg.bottomBannerZid)
            .firstOrNull { !it.isNullOrBlank() }
        var gamIdx = 0

        // First pass: emit rows and, for each ad slot, resolve its GPID base (no
        // suffix yet). Track the base per ad row and count how many ad slots
        // share each base so the second pass knows whether to disambiguate.
        val adRowIndices = mutableListOf<Int>()   // index into `rows` of each ad row
        val adBases = mutableListOf<String?>()     // base per ad row, row order
        val baseCounts = mutableMapOf<String, Int>()

        fun addAdRow(zone: String, make: () -> Row) {
            val base = SellwildGpid.resolveBase(cfg.remoteJson, zone)
            if (base != null) baseCounts[base] = (baseCounts[base] ?: 0) + 1
            adRowIndices.add(rows.size)
            adBases.add(base)
            rows.add(make())
        }

        for (token in schedule) {
            when (token) {
                'L' -> if (listingsIterator.hasNext()) {
                    rows.add(Row.Listing(listingsIterator.next()))
                }
                'G' -> {
                    val zone = pickZone(gamZones, gamIdx++)
                    if (zone != null) addAdRow(zone) { Row.GamAd(zone) }
                }
                'D' -> {
                    val zone = pickZone(gamZones, gamIdx++)
                    if (zone != null) addAdRow(zone) { Row.DirectAd(zone) }
                }
                'B' -> {
                    if (!bannerZone.isNullOrEmpty()) addAdRow(bannerZone) { Row.Banner(bannerZone) }
                }
                else -> { /* ignore unknown tokens for forward compat */ }
            }
        }

        // Second pass: assign each ad slot's GPID. A base used by exactly one
        // slot → base; a base used by k>1 slots → base#1, base#2, … in row order.
        val seen = mutableMapOf<String, Int>()
        for (i in adRowIndices.indices) {
            val base = adBases[i] ?: continue
            val gpid = if ((baseCounts[base] ?: 0) > 1) {
                val n = (seen[base] ?: 0) + 1
                seen[base] = n
                "$base#$n"
            } else {
                base
            }
            val idx = adRowIndices[i]
            rows[idx] = when (val r = rows[idx]) {
                is Row.GamAd -> r.copy(gpid = gpid)
                is Row.DirectAd -> r.copy(gpid = gpid)
                is Row.Banner -> r.copy(gpid = gpid)
                else -> r
            }
        }
        return rows
    }

    private fun pickZone(zones: List<String>, idx: Int): String? {
        if (zones.isEmpty()) return null
        val z = zones[idx % zones.size]
        return z.takeIf { it.isNotEmpty() }
    }
}
