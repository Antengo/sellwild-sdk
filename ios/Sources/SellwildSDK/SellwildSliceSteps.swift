// SellwildSliceSteps.swift — where each reader is in a list of slices
// (spec/FEED-PARITY.md "Step store", the web's src/utils/sliceSteps.ts).
//
// One small count per key in app storage (`_sw_slice_step:slices:<pub>`,
// `_sw_slice_step:<lane>:<st>`, `_sw_slice_step:sports:<st>`): the slices the
// reader has seen there. Read once when a feed load picks its slices, and
// moved on by one per slice, the first time a card from that slice is
// viewable. A new `SellwildSliceSteps` per feed load: its picks are that
// load's. Storage that throws reads as 0 and is reported, never thrown.

import Foundation

/// The app storage the step counts live in. Throws only in tests: the
/// UserDefaults store never does.
protocol SellwildKeyValueStore: AnyObject {
    func string(forKey key: String) throws -> String?
    func set(_ value: String, forKey key: String) throws
}

/// `UserDefaults` as a `SellwildKeyValueStore`.
final class SellwildDefaultsStore: SellwildKeyValueStore {
    static let standard = SellwildDefaultsStore(.standard)

    private let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }

    func string(forKey key: String) throws -> String? {
        switch defaults.object(forKey: key) {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    func set(_ value: String, forKey key: String) throws {
        defaults.set(value, forKey: key)
    }
}

final class SellwildSliceSteps {

    /// The storage key prefix of a step count.
    static let keyPrefix = "_sw_slice_step:"
    /// The count wraps here, so it stays a few characters.
    static let wrap = 1_000_000_000

    private let store: SellwildKeyValueStore
    private weak var reporter: SellwildFailureReporting?
    /// The step key each picked slice (or numbered file) moves, by its id.
    private(set) var picked: [String: String] = [:]
    /// Slice ids whose view this feed load has counted already.
    private var counted: Set<String> = []

    init(store: SellwildKeyValueStore, reporter: SellwildFailureReporting?) {
        self.store = store
        self.reporter = reporter
    }

    /// The slices the reader has seen under `key`: a whole number above 0,
    /// else 0 (also when storage throws, reported).
    func read(_ key: String) -> Int {
        do {
            guard let raw = try store.string(forKey: Self.keyPrefix + key) else { return 0 }
            let n = SellwildJSValue.number(raw)
            return n.isFinite && n > 0 && n == n.rounded() && n < Double(Int.max) ? Int(n) : 0
        } catch {
            reporter?.report(SellwildFailure(
                code: .storageReadException, component: .storage,
                message: "the reader's place in a list of slices could not be read; "
                    + "they start where their id puts them",
                context: ["op": "slice_step"], error: error))
            return 0
        }
    }

    /// One more slice seen under `key`. Storage that refuses it is reported.
    func increment(_ key: String) {
        let next = (read(key) + 1) % Self.wrap
        do {
            try store.set(String(next), forKey: Self.keyPrefix + key)
        } catch {
            reporter?.report(SellwildFailure(
                code: .storageWriteException, component: .storage,
                message: "the reader's place in a list of slices could not be stored; "
                    + "their next feed load starts on the same slice",
                context: ["op": "slice_step"], error: error))
        }
    }

    /// This feed load's `n` slices under `key`, from the reader's place on.
    /// A reader with no id starts at random: no step is read or kept.
    func pickSlices(key: String, ids: [String], readerId: String?, n: Int, rng: () -> Double) -> [String] {
        guard let readerId, !readerId.isEmpty else {
            let start = SellwildFeedSlices.sliceStart(count: ids.count, readerId: nil, rng: rng)
            return SellwildFeedSlices.stepSlices(ids, start: start, step: 0, n: n)
        }
        let start = SellwildFeedSlices.sliceStart(count: ids.count, readerId: readerId, rng: rng)
        let out = SellwildFeedSlices.stepSlices(ids, start: start, step: read(key), n: n)
        for id in out where picked[id] == nil { picked[id] = key }
        return out
    }

    /// The numbered file (1...files) a feed load reads when its slice is not
    /// shown: `1 + (sliceStart(files, uid) + step) % files`. Its id
    /// (`fileId(n)`) moves the reader on once its cards are seen. No id: a
    /// random file.
    func pickNumberedFile(key: String, files: Int, readerId: String?, fileId: (Int) -> String?,
                          rng: () -> Double) -> Int {
        guard files > 0 else { return 1 }
        guard let readerId, !readerId.isEmpty else {
            return 1 + SellwildFeedSlices.sliceStart(count: files, readerId: nil, rng: rng)
        }
        let start = SellwildFeedSlices.sliceStart(count: files, readerId: readerId, rng: rng)
        let n = 1 + (start % files + read(key) % files) % files
        if let id = fileId(n), picked[id] == nil { picked[id] = key }
        return n
    }

    /// A card of slice or file `id` was viewable: the first one of a picked
    /// slice moves the reader one slice on. Anything else: nothing.
    func noteSeen(_ id: String) {
        guard let key = picked[id], !counted.contains(id) else { return }
        counted.insert(id)
        increment(key)
    }
}
