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

    /// The public `fetchListings(config:completion:)`, which also says when
    /// the first try missed and will be tried again. Cancelling what it gives
    /// back drops the request and its retry: nothing more is called or reported.
    @discardableResult
    func fetchListings(
        config: SellwildConfig,
        onFirstMiss: (() -> Void)?,
        completion: @escaping (Result<SellwildListingsResponse, Error>) -> Void
    ) -> SellwildScheduled {
        let requests = SellwildRequests()
        let listingsUrlString = config.effectiveListingsUrl
        guard let url = URL(string: listingsUrlString) else {
            SellwildFailures.log(code: .listingsUrlInvalid, component: .listings,
                                 message: "listings URL is not a valid URL", url: listingsUrlString)
            completion(.failure(SellwildError.invalidURL(listingsUrlString)))
            return requests
        }

        let cacheKey = SellwildListingsCore.cacheKey(url: url, partnerCode: config.partnerCode) as NSString
        if let cached = listingCache.object(forKey: cacheKey) {
            completion(.success(cached.response))
            return requests
        }

        // Two endpoint shapes are supported:
        //
        //   1. CDN cache (`cache.sellwild.com/listings-*` and any other URL
        //      that returns the cached `{ result: { rs: [...] } }` payload as
        //      static JSON). These are GETs and may come back gzip-encoded —
        //      `URLSession` handles `Accept-Encoding` and decompression for us
        //      when we don't override the header.
        //
        //   2. Legacy Zend\Json\Server JSON-RPC endpoint (`supplyListing/rpc`)
        //      which requires a POST with a JSON-RPC envelope.
        //
        // We pick by host: anything pointed at `cache.sellwild.com` is treated
        // as a static cache URL; everything else falls back to the RPC POST.
        let request: URLRequest
        do {
            request = try SellwildListingsCore.request(url: url, partnerCode: config.partnerCode,
                                                       encode: encodeListingsEnvelope)
        } catch {
            SellwildFailures.log(code: .listingsRequestException, component: .listings, error: error,
                                 url: url.absoluteString)
            completion(.failure(error))
            return requests
        }

        let pending = ListingsRequest(url: url.absoluteString, cacheKey: cacheKey,
                                      startedAt: SellwildTiming.monotonic(), requests: requests,
                                      onFirstMiss: onFirstMiss)
        sendListingsRequest(request, pending: pending, retriesLeft: 1, completion: completion)
        return requests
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
        guard !pending.requests.isCancelled else { return }
        let finish = { (result: Result<SellwildListingsResponse, Error>) in
            DispatchQueue.main.async { if !pending.requests.isCancelled { completion(result) } }
        }
        pending.requests.add(load(request) { [weak self] data, response, error in
            guard !pending.requests.isCancelled else { return }
            let answer = ListingsAnswer(data: data, response: response, error: error)
            var retry: (() -> Void)?
            if retriesLeft > 0, let self {
                let delay = self.feedRetryDelay
                retry = { [weak self] in
                    if let missed = pending.onFirstMiss {
                        DispatchQueue.main.async { if !pending.requests.isCancelled { missed() } }
                    }
                    var again = request
                    again.cachePolicy = .reloadIgnoringLocalCacheData
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard let self else {
                            // The client went away before the retry: the
                            // first answer stands, reported as such.
                            guard !pending.requests.isCancelled else { return }
                            return Self.deliverListings(client: nil, request: pending, answer: answer, finish: finish)
                        }
                        self.sendListingsRequest(again, pending: pending, retriesLeft: retriesLeft - 1,
                                                 completion: completion)
                    }
                }
            }
            Self.deliverListings(client: self, request: pending, answer: answer, retry: retry, finish: finish)
        })
    }

    /// Whether a failed feed reply is worth the one retry: anything but a 4xx
    /// (the web's isRetryableFeedMiss; pure).
    static func isRetryableFeedReply(response: URLResponse?) -> Bool {
        guard let http = response as? HTTPURLResponse else { return true }
        return !(400...499).contains(http.statusCode)
    }
}
