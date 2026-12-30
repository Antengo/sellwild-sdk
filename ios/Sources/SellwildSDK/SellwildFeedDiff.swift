// SellwildFeedDiff.swift
//
// The smallest change that turns one list of feed rows into another without
// touching the rows both lists share. Used when listings, or the slices, sports
// and cars after them, arrive in a feed whose ad rows are already on screen, so
// those ad rows keep their cells and their ads. Pure; unit-tested. Android has
// the same rule in SellwildFeedDiff.kt.

import Foundation

enum SellwildFeedDiff {

    /// `removed`: indices in the old list to take out. `inserted`: indices in
    /// the new list to put in. Rows present in both lists are not listed.
    struct Changes: Equatable {
        let removed: [Int]
        let inserted: [Int]
    }

    /// The rows to remove and insert, each row named by a key. nil when it
    /// cannot be done with removals and insertions alone: a key repeats, or
    /// the rows both lists share are in a different order. The caller then
    /// reloads the whole list.
    static func changes(old: [String], new: [String]) -> Changes? {
        let oldSet = Set(old)
        let newSet = Set(new)
        guard oldSet.count == old.count, newSet.count == new.count else { return nil }
        guard old.filter({ newSet.contains($0) }) == new.filter({ oldSet.contains($0) }) else { return nil }
        return Changes(
            removed: old.indices.filter { !newSet.contains(old[$0]) },
            inserted: new.indices.filter { !oldSet.contains(new[$0]) }
        )
    }
}
