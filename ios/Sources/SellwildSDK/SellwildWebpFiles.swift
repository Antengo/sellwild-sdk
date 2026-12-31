// SellwildWebpFiles.swift — the feed on a system that cannot draw AVIF, iOS 15
// (spec/FEED-PARITY.md, Words 6): each file is asked for as its WebP copy, and
// a car photo as its own. Pure, but for the fetcher.

import Foundation

enum SellwildWebpFiles {

    /// The system draws AVIF from iOS 16 on.
    static let areNeeded = !ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 16, minorVersion: 0, patchVersion: 0))

    /// Each kind of listings file, and its WebP copy's name: a listings feed or
    /// pub slice with AVIF photos, a numbered or state file of cars or sports,
    /// and a car or sports slice.
    private static let files = [
        ("(/listings-img-data-sm|/slices/[^/?#]+?)-avif(?=[-.?#]|$)", "$1"),
        ("((?:sports|vehicles)-img-data-sm)-(?!webp-)", "$1-webp-"),
        ("(/(?:sports-slices|vehicles/[^/?#]+)/s/(?![^/?#]*-webp\\.json)[^/?#]+)\\.json", "$1-webp.json")
    ]

    /// The WebP copy of a listings file; any other address as it is.
    static func fileUrl(_ url: String) -> String {
        files.reduce(url) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
    }

    static func file(_ url: URL) -> URL {
        guard let copy = URL(string: fileUrl(url.absoluteString)) else { return url }
        return copy
    }

    /// `json`, a car file, with each photo's WebP copy, read through the CDN.
    static func carPhotos(_ json: Any) -> Any {
        switch json {
        case let text as String:
            return SellwildStateSlices.photoOnCdn(text).replacingOccurrences(
                of: "(/vehicles/photos/[\\w-]+)\\.avif$", with: "$1.webp", options: .regularExpression)
        case let list as [Any]: return list.map(carPhotos)
        case let object as [String: Any]: return object.mapValues(carPhotos)
        default: return json
        }
    }

    /// `fetcher`, for files with photos this system can draw.
    static func fetcher(_ fetcher: SellwildJSONFetching, webp: Bool = areNeeded) -> SellwildJSONFetching {
        webp ? SellwildWebpFetcher(fetcher) : fetcher
    }
}

/// A fetcher for a system that cannot draw AVIF. What fails is reported under
/// the address the feed asked for.
private final class SellwildWebpFetcher: SellwildJSONFetching {

    private let fetcher: SellwildJSONFetching

    init(_ fetcher: SellwildJSONFetching) { self.fetcher = fetcher }

    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool, onResponse: ((HTTPURLResponse) -> Void)?,
                   completion: @escaping SellwildFetchDone) -> SellwildScheduled {
        let isCars = url.path.contains("/vehicles/")
        return fetcher.fetchJSON(SellwildWebpFiles.file(url), timeout: timeout, fresh: fresh, onResponse: onResponse) {
            if isCars, case .json(let json) = $0 {
                completion(.json(SellwildWebpFiles.carPhotos(json)), $1)
            } else {
                completion($0, $1)
            }
        }
    }
}
