// SellwildStateSlices.swift — local cars (remote config LOCAL_CAR_LANES) and
// the sports listings' state slices, and the mixes that put them in the feed
// (spec/FEED-PARITY.md sections 3 and 4). Pure: the web's
// src/core/utils/stateSlices.ts, localizedListings.ts and localizedMix.ts.
//
//   cars:   https://cache.sellwild.com/vehicles/<lane>/states/<st>.json  { v: 1, lane, state, slices: [ids] }
//           https://cache.sellwild.com/vehicles/<lane>/s/<id>.json       the cars, their photos inside
//           https://cache.sellwild.com/vehicles/<lane>/s/<id>-webp.json  the same cars, photo addresses only
//   sports: <baseUrl>/sports-slices/states/<st>.json                     { v: 1, lane: "sports", state, slices }
//           <baseUrl>/sports-slices/s/<id>.json

import Foundation

/// The two kinds of local listings, as the feedView fields name them:
/// `cars` (pf_c*) and `local`, the sports listings (pf_l*).
enum SellwildLocalKind: String {
    case cars
    case local

    /// The pf_* prefix of the kind's fields.
    var prefix: String { self == .cars ? "pf_c" : "pf_l" }
}

/// One lane of LOCAL_CAR_LANES: a good id and a percent above 0.
struct SellwildCarLane: Equatable {
    var lane: String
    var percent: Double
}

/// A feed load's local cars: its one lane, and every lane's percent summed.
struct SellwildLocalCars: Equatable {
    var lane: String
    var baseUrl: String
    var urlTemplate: String
    var frequency: Double
    var slices: Int
}

enum SellwildStateSlices {

    static let manifestVersion = 1
    /// How long a car or sports manifest, and then its slice file, may take.
    static let fetchTimeout: TimeInterval = 1.0
    /// How long a numbered or state file (the fallbacks) may take.
    static let fileTimeout: TimeInterval = 3.0

    static let carsBaseUrl = "https://cache.sellwild.com/"
    /// Numbered car files per lane and state: vehicles-img-data-sm-<st>-1 ... -80.
    static let carFiles = 80
    /// The car slices a feed load picks: its own and two after it.
    static let carSlicePicks = 3
    /// A lane's percent set to true.
    static let defaultCarPercent: Double = 10
    /// Numbered sports files per state: sports-img-data-sm-<st>-1 ... -100.
    static let sportsFiles = 100
    static let sportsLane = "sports"
    /// The LOCALIZED_LISTINGS urlTemplate whose files have state slices.
    static let sportsTemplate = "sports-img-data-sm-{state}.json"

    private static let sliceIdPattern = "^[a-z0-9][a-z0-9-]{0,63}$"
    private static let lanePattern = "^[a-z0-9][a-z0-9-]{0,24}$"
    private static let statePattern = "^[A-Za-z]{2}$"
    private static let fileIdPattern = "^[a-z0-9][a-z0-9-]{0,63}$"

    static func isLane(_ s: String) -> Bool { SellwildJSValue.matches(s, lanePattern) }
    static func isSliceId(_ s: String) -> Bool { SellwildJSValue.matches(s, sliceIdPattern) }
    private static func isState(_ s: String) -> Bool { SellwildJSValue.matches(s, statePattern) }

    // MARK: URLs

    static func carsTemplate(lane: String) -> String { "vehicles/\(lane)/vehicles-img-data-sm-{state}.json" }

    static func carManifestUrl(lane: String, state: String) -> String? {
        isLane(lane) && isState(state) ? "\(carsBaseUrl)vehicles/\(lane)/states/\(state.lowercased()).json" : nil
    }

    static func carSliceUrl(lane: String, id: String) -> String? {
        isLane(lane) && isSliceId(id) ? "\(carsBaseUrl)vehicles/\(lane)/s/\(id).json" : nil
    }

    /// The slice's light file: about 1 KB, against 114 KB with the photos inside.
    static func carSliceLightUrl(lane: String, id: String) -> String? {
        isLane(lane) && isSliceId(id) ? "\(carsBaseUrl)vehicles/\(lane)/s/\(id)-webp.json" : nil
    }

    static func hasSportsSlices(urlTemplate: String) -> Bool { urlTemplate == sportsTemplate }

    private static func under(_ baseUrl: String, _ key: String) -> String {
        (baseUrl.hasSuffix("/") ? baseUrl : baseUrl + "/") + key
    }

    static func sportsManifestUrl(baseUrl: String, urlTemplate: String, state: String) -> String? {
        hasSportsSlices(urlTemplate: urlTemplate) && isState(state)
            ? under(baseUrl, "sports-slices/states/\(state.lowercased()).json") : nil
    }

    static func sportsSliceUrl(baseUrl: String, urlTemplate: String, id: String) -> String? {
        hasSportsSlices(urlTemplate: urlTemplate) && isSliceId(id) ? under(baseUrl, "sports-slices/s/\(id).json") : nil
    }

    /// A state file's URL: `{state}` filled lower-case, or `{state}-{n}` for
    /// numbered file `n`, joined to `baseUrl` with one slash.
    static func cacheUrl(baseUrl: String, urlTemplate: String, state: String, slice: Int?) -> String {
        let code = slice.map { "\(state)-\($0)" } ?? state
        let path = urlTemplate.replacingOccurrences(of: "{state}", with: code.lowercased(), options: .caseInsensitive)
        if baseUrl.hasSuffix("/") && path.hasPrefix("/") { return baseUrl + path.dropFirst() }
        if !baseUrl.hasSuffix("/") && !path.hasPrefix("/") { return baseUrl + "/" + path }
        return baseUrl + path
    }

    // MARK: File ids (pf_cf / pf_lf)

    /// A state file's id: `tx`, or `tx-7` for its numbered file.
    static func localFileId(state: String, slice: Int?) -> String? {
        let id = (slice.map { "\(state)-\($0)" } ?? state).lowercased()
        return SellwildJSValue.matches(id, fileIdPattern) ? id : nil
    }

    /// A car file's id: the lane, then the state file's id (`examplecars-tx-7`).
    static func localCarsFileId(lane: String, state: String, slice: Int?) -> String? {
        guard let id = localFileId(state: state, slice: slice), isLane(lane) else { return nil }
        let full = "\(lane)-\(id)"
        return SellwildJSValue.matches(full, fileIdPattern) ? full : nil
    }

    // MARK: Manifests

    /// The distinct slice ids of a state manifest, in list order, or nil for
    /// one this SDK cannot read: not an object, another version, another lane
    /// or state, or no slice id.
    static func manifestSlices(_ json: Any?, lane: String, state: String) -> [String]? {
        guard let m = json as? [String: Any] else { return nil }
        guard let v = m["v"] as? NSNumber, !SellwildJSValue.isBool(v), v.doubleValue == Double(manifestVersion),
              (m["lane"] as? String) == lane,
              let st = m["state"] as? String, st.lowercased() == state.lowercased(),
              let list = m["slices"] as? [Any] else { return nil }
        var ids: [String] = []
        for case let id as String in list where isSliceId(id) && !ids.contains(id) { ids.append(id) }
        return ids.isEmpty ? nil : ids
    }

    /// A slice of this many cars or fewer is read whole.
    static let wholeFileCars = 3.0

    /// Whether a manifest's slices hold more cars than a phone should download
    /// with their photos inside: its `perSlice`, a number, not text.
    static func bigSlices(_ json: Any?) -> Bool {
        guard let n = (json as? [String: Any])?["perSlice"] as? NSNumber else { return false }
        return !SellwildJSValue.isBool(n) && n.doubleValue > wholeFileCars
    }

    /// The bucket's own address, as the light files name their photos.
    private static let photoBucket = "https://sellwild-sports-cache.s3.us-east-1.amazonaws.com/"

    /// A photo's address with the bucket's own replaced by the CDN's.
    static func photoOnCdn(_ url: String) -> String {
        url.hasPrefix(photoBucket) ? carsBaseUrl + url.dropFirst(photoBucket.count) : url
    }

    // MARK: Car lanes

    /// A lane's percent: a number or numeric text above 0 (at most 100), or
    /// true for 10. Anything else is 0 (off).
    static func localCarsPercent(_ value: Any?) -> Double {
        if SellwildJSValue.isBool(value) {
            return (value as? NSNumber)?.boolValue == true ? defaultCarPercent : 0
        }
        if let s = value as? String, s == "true" { return defaultCarPercent }
        guard let p = SellwildJSValue.numeric(value), p > 0 else { return 0 }
        return min(100, p)
    }

    /// The lanes of LOCAL_CAR_LANES that are on, in order: a list of
    /// {lane, percent} or its JSON text. A lane listed twice is one lane with
    /// the rows' sum (at most 100).
    static func localCarLanes(_ value: Any?) -> [SellwildCarLane] {
        guard let list = SellwildJSValue.parsedJSON(value) as? [Any] else { return [] }
        var lanes: [SellwildCarLane] = []
        for case let row as [String: Any] in list {
            let percent = localCarsPercent(row["percent"])
            guard let lane = row["lane"] as? String, isLane(lane), percent > 0 else { continue }
            if let i = lanes.firstIndex(where: { $0.lane == lane }) {
                lanes[i].percent = min(100, lanes[i].percent + percent)
            } else {
                lanes.append(SellwildCarLane(lane: lane, percent: percent))
            }
        }
        return lanes
    }

    /// This feed load's cars: one lane picked by its share of the total
    /// (rng is called only with more than one lane), placed at the total.
    static func localCarsIntegration(_ setting: Any?, rng: () -> Double) -> SellwildLocalCars? {
        let lanes = localCarLanes(setting)
        guard let last = lanes.last else { return nil }
        let total = lanes.reduce(0) { $0 + $1.percent }
        var lane = last.lane
        if lanes.count > 1 {
            var draw = rng() * total
            for l in lanes {
                if draw < l.percent { lane = l.lane; break }
                draw -= l.percent
            }
        }
        return SellwildLocalCars(lane: lane, baseUrl: carsBaseUrl, urlTemplate: carsTemplate(lane: lane),
                                 frequency: min(100, total), slices: carFiles)
    }

    // MARK: Mixes

    /// Slots between local listings for a percent: 25 → 4; 0 → 0 (off);
    /// 100 or more → 1.
    static func everyNth(_ percent: Double) -> Int {
        if !(percent > 0) { return 0 }
        if percent >= 100 { return 1 }
        // A tiny percent: a place further down than any feed goes.
        return max(1, SellwildNumber.clampedInt((100 / percent).rounded()) ?? .max)
    }

    /// Put each of `secondary` (in its order, once, none already in
    /// `primary`) at every Nth place, keeping every listing of `primary` in
    /// order: the list grows.
    static func insertEveryNth<T>(_ primary: [T], _ secondary: [T], everyN: Int, id: (T) -> String?) -> [T] {
        if everyN <= 0 || secondary.isEmpty || primary.isEmpty { return primary }
        var ids = Set(primary.compactMap(id))
        var pool: [T] = []
        for item in secondary {
            guard let key = id(item), !ids.contains(key) else { continue }
            ids.insert(key)
            pool.append(item)
        }
        var out: [T] = []
        out.reserveCapacity(primary.count + pool.count)
        var p = 0
        var s = 0
        while p < primary.count {
            if (out.count + 1) % everyN == 0 && s < pool.count {
                out.append(pool[s]); s += 1
            } else {
                out.append(primary[p]); p += 1
            }
        }
        return out
    }

    /// Shuffle `secondary`, then `insertEveryNth`.
    static func insertShuffled<T>(_ primary: [T], _ secondary: [T], everyN: Int, rng: () -> Double,
                                  id: (T) -> String?) -> [T] {
        insertEveryNth(primary, shuffle(secondary, rng: rng), everyN: everyN, id: id)
    }

    /// Fisher-Yates with an injectable rng.
    static func shuffle<T>(_ arr: [T], rng: () -> Double) -> [T] {
        var a = arr
        var i = a.count - 1
        while i > 0 {
            let j = min(i, SellwildNumber.clampedInt((rng() * Double(i + 1)).rounded(.down)) ?? 0)
            a.swapAt(i, max(0, j))
            i -= 1
        }
        return a
    }

    // MARK: Reads (pf_cr / pf_lr)

    /// Why a manifest (`m`) or slice file (`s`) was not used: `to`, `404`
    /// (403 or 404), `5xx`, `4xx`, `net`, `bad`. Nil for a file that came.
    static func readCode(_ outcome: SellwildFetchOutcome, stage: String) -> String? {
        switch outcome {
        case .json: return nil
        case .timeout: return "\(stage)to"
        case .network: return "\(stage)net"
        case .bad: return "\(stage)bad"
        case .http(let status):
            if status == 403 || status == 404 { return "\(stage)404" }
            return status >= 500 ? "\(stage)5xx" : "\(stage)4xx"
        }
    }
}
