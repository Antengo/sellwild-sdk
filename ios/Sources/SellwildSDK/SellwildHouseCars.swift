// SellwildHouseCars.swift — house cards from the car lane's extra files
// (spec/FEED-PARITY.md section 3). When a card ad slot first gets no ad, the
// lane's next 2 files are fetched, once a feed load, and the slot waits for
// them 1.5 s at most. A slot then shows the first extra car that adds
// variety, else the feed's own pick. Web source: src/ads/houseAd.ts,
// src/ads/houseAdPlan.ts. The picks are pure; the loader holds one load's
// state and runs on the main thread.

import Foundation

enum SellwildHouseCarsPick {

    /// The extra car files a feed load can read for house cards.
    static let extraFiles = 2
    /// How long a house card waits for them.
    static let wait: TimeInterval = 1.5

    /// The `count` numbered files after `slice` (1...slices), wrapping to 1,
    /// never `slice` itself nor one twice. Empty with no slice or fewer
    /// than 2 files.
    static func nextSlices(_ slice: Int?, slices: Int, count: Int) -> [Int] {
        guard let slice, slices > 1, slice >= 1, slice <= slices else { return [] }
        var out: [Int] = []
        var k = 1
        while k <= count && k < slices {
            out.append(((slice - 1 + k) % slices) + 1)
            k += 1
        }
        return out
    }

    /// A title for comparing cars: lower case, letters and digits only.
    static func titleKey(_ title: String?) -> String {
        String(String.UnicodeScalarView((title ?? "").lowercased().unicodeScalars.filter(isPlain)))
    }

    /// A car's kind: the first two words of its title after a leading year,
    /// lower case ("2027 Kia Carnival Hybrid EX" is "kia carnival").
    static func carKind(_ title: String?) -> String {
        let scalars = (title ?? "").lowercased().unicodeScalars.map { s -> Unicode.Scalar in
            isPlain(s) || s == "-" || s.properties.isWhitespace ? s : " "
        }
        let words = String(String.UnicodeScalarView(scalars))
            .split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let start = words.first.map { SellwildJSValue.matches($0, "^(19|20)[0-9]{2}$") } == true ? 1 : 0
        return words.dropFirst(start).prefix(2).joined(separator: " ")
    }

    private static func isPlain(_ s: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(s) || ("0"..."9").contains(s)
    }

    /// What a house slot sees of the feed: the listings on it, and the
    /// cards just before and after the slot.
    struct Page {
        var ids: Set<String> = []
        var titles: Set<String> = []
        var kinds: Set<String> = []
        var neighborKinds: Set<String> = []
    }

    /// The extra car for a house slot, or nil for the feed's own pick: never
    /// a car whose id or title is on the feed; of the rest, in file order,
    /// the first whose kind no card shows, else the first whose kind differs
    /// from the cards beside the slot. Only cars with a photo.
    static func pickExtraCar(_ cars: [SellwildListing], page: Page) -> SellwildListing? {
        var besideOk: SellwildListing?
        for car in cars {
            guard let url = car.photos?.first?.url, !url.isEmpty,
                  !page.ids.contains(car.id), !page.titles.contains(titleKey(car.title)) else { continue }
            let kind = carKind(car.title)
            if !page.kinds.contains(kind) { return car }
            if besideOk == nil && !page.neighborKinds.contains(kind) { besideOk = car }
        }
        return besideOk
    }
}

/// One feed load's extra car files: fetched on the first ask, once. Askers
/// wait until they come or `wait` passes, whichever is first; a late load
/// still serves later asks. Main thread only.
final class SellwildHouseCars {

    typealias Files = [(list: [SellwildListing], arm: String)]

    private let fetch: (@escaping (Files) -> Void) -> Void
    private let wait: TimeInterval
    private let scheduler: SellwildScheduler
    private var state = State.idle
    private var waiters: [([SellwildListing]) -> Void] = []
    private var timer: SellwildScheduled?

    private enum State { case idle, loading, done }

    /// The extra cars, in file order.
    private(set) var cars: [SellwildListing] = []
    /// Each extra car's file, for the feedView counts.
    private(set) var origins: [String: SellwildListingOrigin] = [:]

    /// `fetch` reads the files and calls back once, on any thread.
    init(wait: TimeInterval = SellwildHouseCarsPick.wait, scheduler: SellwildScheduler = SellwildRunLoopScheduler(),
         fetch: @escaping (@escaping (Files) -> Void) -> Void) {
        self.wait = wait
        self.scheduler = scheduler
        self.fetch = fetch
    }

    /// The extra cars as they stand once loaded or timed out.
    func whenReady(_ done: @escaping ([SellwildListing]) -> Void) {
        if state == .done { return done(cars) }
        waiters.append(done)
        guard state == .idle else { return }
        state = .loading
        timer = scheduler.schedule(after: wait) { [weak self] in self?.settle() }
        fetch { [weak self] files in
            DispatchQueue.main.async {
                guard let self else { return }
                var seen = Set<String>()
                var cars: [SellwildListing] = []
                for file in files {
                    for car in file.list where seen.insert(car.id).inserted {
                        cars.append(car)
                        self.origins[car.id] = .local(.cars, file.arm)
                    }
                }
                self.cars = cars
                self.settle()
            }
        }
    }

    private func settle() {
        timer?.cancel()
        timer = nil
        state = .done
        let ready = waiters
        waiters = []
        ready.forEach { $0(cars) }
    }
}
