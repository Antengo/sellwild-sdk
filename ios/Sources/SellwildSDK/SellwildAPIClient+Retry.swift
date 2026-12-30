// SellwildAPIClient+Retry.swift — the listings feed fetch and its one retry
// (spec/FEED-PARITY.md section 8.1, the web's fetchFeed).

import Foundation

extension SellwildAPIClient {

    /// Fetches the partner's listings feed. Each failure is reported here,
    /// once (FAILURES.md 9), and then passed to `completion`; callers do not
    /// report it again.
    public func fetchListings(
        config: SellwildConfig,
        completion: @escaping (Result<SellwildListingsResponse, Error>) -> Void
    ) {
        fetchListings(config: config, onFirstMiss: nil, completion: completion)
    }

    /// One feed fetch. A failure (no answer, a 5xx, a body that is not a
    /// feed) is tried once more after `feedRetryDelay`, ignoring caches. A
    /// 4xx is a settled answer and is not retried (spec 8.1). Only the last
    /// try's failure is reported.
    func sendListingsRequest(
        _ request: URLRequest,
        pending: ListingsRequest,
        retriesLeft: Int,
        completion: @escaping (Result<SellwildListingsResponse, Error>) -> Void
    ) {
        load(request) { [weak self] data, response, error in
            let answer = ListingsAnswer(data: data, response: response, error: error)
            var retry: (() -> Void)?
            if retriesLeft > 0, let self {
                let delay = self.feedRetryDelay
                retry = { [weak self] in
                    if let missed = pending.onFirstMiss { DispatchQueue.main.async(execute: missed) }
                    var again = request
                    again.cachePolicy = .reloadIgnoringLocalCacheData
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self else {
                            // The client went away before the retry: the
                            // first answer stands, reported as such.
                            Self.deliverListings(client: nil, request: pending, answer: answer) { result in
                                DispatchQueue.main.async { completion(result) }
                            }
                            return
                        }
                        self.sendListingsRequest(again, pending: pending, retriesLeft: retriesLeft - 1,
                                                 completion: completion)
                    }
                }
            }
            Self.deliverListings(client: self, request: pending, answer: answer, retry: retry) { result in
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    /// Whether a failed feed reply is worth the one retry: anything but a 4xx
    /// (the web's isRetryableFeedMiss; pure).
    static func isRetryableFeedReply(response: URLResponse?) -> Bool {
        guard let http = response as? HTTPURLResponse else { return true }
        return !(400...499).contains(http.statusCode)
    }
}
