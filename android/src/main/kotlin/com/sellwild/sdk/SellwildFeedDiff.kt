package com.sellwild.sdk

/**
 * The smallest change that turns one list of feed rows into another without
 * touching the rows both lists share. Used when listings arrive in a feed
 * whose ad rows are already on screen (`MOBILE_FEED_ADS_BEFORE_LISTINGS`), so
 * those ad rows keep their views and their ads. Pure; unit-tested on the JVM.
 * iOS has the same rule in `SellwildFeedDiff.swift`.
 */
internal object SellwildFeedDiff {

    /**
     * [removed]: indices in the old list to take out. [inserted]: indices in
     * the new list to put in. Rows present in both lists are not listed.
     */
    data class Changes(val removed: List<Int>, val inserted: List<Int>)

    /**
     * The rows to remove and insert, each row named by a key. Null when it
     * cannot be done with removals and insertions alone: a key repeats, or the
     * rows both lists share are in a different order. The caller then reloads
     * the whole list.
     */
    fun changes(old: List<String>, new: List<String>): Changes? {
        val oldSet = old.toSet()
        val newSet = new.toSet()
        val repeats = oldSet.size != old.size || newSet.size != new.size
        if (repeats || old.filter { it in newSet } != new.filter { it in oldSet }) return null
        return Changes(
            removed = old.indices.filter { old[it] !in newSet },
            inserted = new.indices.filter { new[it] !in oldSet },
        )
    }

    /**
     * [changes] for local files mixed in below the first [kept] rows, which are the same in both
     * lists. A slice can hold the feed's listings in another order: then every listing below is
     * put in anew ([isListing] tells one by its key), and the ad rows between them still stay.
     */
    fun changesBelow(old: List<String>, new: List<String>, kept: Int, isListing: (String) -> Boolean): Changes? {
        fun named(keys: List<String>, list: String) =
            keys.mapIndexed { i, key -> if (i >= kept && isListing(key)) "$list $key" else key }
        return changes(old, new) ?: changes(named(old, "old"), named(new, "new"))
    }
}
