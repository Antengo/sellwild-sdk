import Foundation

// SellwildAPIClient's failure reports and CloudFront geo seeding, apart so the
// client's own file stays within its size budget.
extension SellwildAPIClient {

    /// A per-state cache that does not exist answers 403 (S3 AccessDenied) or
    /// 404. That is a normal skip, not a failure.
    static func isMissingStateCache(status: Int) -> Bool {
        status == 403 || status == 404
    }

    /// Reports a transport error of a listings or localized fetch. A
    /// cancelled load is the caller's choice, not a failure.
    static func reportTransportError(_ error: Error, component: SellwildFailureComponent, url: String) {
        let localized = component == .localized
        switch SellwildLoadFailure.transport(error) {
        case .cancelled:
            SellwildLog.debug("[SellwildAPIClient] \(component.rawValue) fetch cancelled")
        case .timeout:
            SellwildFailures.log(code: localized ? .localizedFetchTimeout : .listingsFetchTimeout,
                                 component: component, error: error, url: url,
                                 context: ["file": SellwildFailures.urlFileName(url)])
        case .network:
            SellwildFailures.log(code: localized ? .localizedFetchNetwork : .listingsFetchNetwork,
                                 component: component, error: error, url: url,
                                 context: ["file": SellwildFailures.urlFileName(url)])
        }
    }

    /// Reports what was wrong inside a body that parsed: no `result.rs` list,
    /// and items that could not be decoded (one report per body).
    static func reportParseProblems(_ parsed: SellwildListingsCore.Parsed, component: SellwildFailureComponent,
                                    url: String) {
        if let problem = parsed.rsProblem {
            SellwildFailures.log(code: .listingsParseInvalid, component: component, message: problem, url: url)
        }
        if parsed.dropped > 0 {
            SellwildFailures.log(code: .listingsItemParse, component: component, error: parsed.firstDropError,
                                 message: "\(parsed.dropped) listing(s) could not be decoded and were dropped",
                                 url: url)
        }
    }

    /// Seed `SellwildGeoStore` region + country from the CloudFront viewer
    /// headers when not already set, then re-emit so `device.geo` reaches the
    /// auction. `applyGlobalORTB()` runs only at bootstrap + `setGeo(_:)` (not
    /// per-auction), so a bare store write would never make it into a request —
    /// `setGeo` persists the store AND re-emits. Never overwrites a
    /// partner-supplied or previously-seeded value. Country is restricted to a
    /// North America alpha-2 → alpha-3 map (oRTB wants alpha-3); anything outside
    /// NA is skipped rather than sent unmapped.
    static func seedGeoFromCloudFrontIfEmpty(from response: HTTPURLResponse) {
        var geo = SellwildGeoStore.current ?? SellwildGeo()
        var changed = false

        if (geo.state ?? "").isEmpty,
           let region = response.value(forHTTPHeaderField: "CloudFront-Viewer-Country-Region")?
               .trimmingCharacters(in: .whitespacesAndNewlines), !region.isEmpty {
            geo.state = region
            changed = true
        }

        if (geo.country ?? "").isEmpty,
           let alpha2 = response.value(forHTTPHeaderField: "CloudFront-Viewer-Country")?
               .trimmingCharacters(in: .whitespacesAndNewlines), !alpha2.isEmpty,
           let alpha3 = SellwildGeo.northAmericaAlpha3(alpha2: alpha2) {
            geo.country = alpha3
            changed = true
        }

        guard changed else { return }
        SellwildPrebidMobile.setGeo(geo)
    }

    /// One listings request in flight: its URL, its cache key and when it
    /// started (`SellwildTiming.monotonic`), its retry included.
    struct ListingsRequest {
        var url: String
        var cacheKey: NSString
        var startedAt: TimeInterval
        /// Its tries. Cancelled when nobody wants the answer any more.
        var requests: SellwildRequests
        /// Runs on the main queue when the first try missed and a retry is on
        /// its way (spec 8.3: the feed draws its ads without waiting for it).
        var onFirstMiss: (() -> Void)?
    }

    /// What URLSession handed back for it.
    struct ListingsAnswer {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    /// What one listings answer means: reports each failure once and hands
    /// `finish` the result. `client` is nil when the client went away
    /// mid-request. With `retry`, a failure worth another try (no answer, no
    /// body, a status that is not 4xx, a body that is not a JSON object; spec
    /// 8.1) calls it instead, and is neither reported nor finished.
    static func deliverListings(
        client: SellwildAPIClient?, request: ListingsRequest,
        answer: ListingsAnswer,
        retry: (() -> Void)? = nil,
        finish: (Result<SellwildListingsResponse, Error>) -> Void
    ) {
        let urlString = request.url
        let data = answer.data, response = answer.response, error = answer.error
        if let error = error {
            if let retry, SellwildLoadFailure.transport(error) != .cancelled { return retry() }
            reportTransportError(error, component: .listings, url: urlString)
            finish(.failure(error))
            return
        }
        guard let data = data else {
            if let retry { return retry() }
            SellwildFailures.log(code: .listingsFetchMissing, component: .listings,
                                 message: "listings response has no body", url: urlString)
            finish(.failure(SellwildError.noData))
            return
        }
        // Seed the geo state from CloudFront's viewer-country-region header
        // when the partner hasn't supplied one, so the localized-listings
        // path can key a per-state cache. Mirrors the web widget's
        // appendViewerHeaders seeding userLocation.state.
        if let http = response as? HTTPURLResponse {
            seedGeoFromCloudFrontIfEmpty(from: http)
        }
        if let status = SellwildLoadFailure.httpFailureStatus(response) {
            if let retry, SellwildAPIClient.isRetryableFeedReply(response: response) { return retry() }
            SellwildFailures.log(code: .listingsFetchHttp, component: .listings,
                                 message: "HTTP \(status)", httpStatus: status, url: urlString,
                                 context: ["file": SellwildFailures.urlFileName(urlString)])
            finish(.failure(SellwildError.invalidResponse))
            return
        }
        deliverListingsBody(data, client: client, request: request, retry: retry, finish: finish)
    }

    /// A listings answer that came with a body: decoded, cached and handed
    /// to `finish`, or reported (or retried) when it is not a JSON object.
    private static func deliverListingsBody(
        _ data: Data, client: SellwildAPIClient?, request: ListingsRequest,
        retry: (() -> Void)?,
        finish: (Result<SellwildListingsResponse, Error>) -> Void
    ) {
        let urlString = request.url
        guard let client else {
            // The client went away mid-request: nothing can cache or use
            // the answer, so an empty feed is delivered, as before.
            SellwildFailures.log(code: .listingsClientMissing, component: .listings, severity: .warn,
                                 message: "listings client released while a request was in flight", url: urlString)
            finish(.success(SellwildListingsCore.empty))
            return
        }
        let fetched = SellwildTiming.monotonic()
        let parsed = SellwildListingsCore.parse(data)
        let decoded = SellwildTiming.monotonic()
        var isFeed = false
        if case .success = parsed { isFeed = true }
        // Once a fetch: a body that is tried again is not its answer.
        if isFeed || retry == nil {
            SellwildTiming.record(step: "listings.fetch", ms: (fetched - request.startedAt) * 1000)
        }
        if isFeed { SellwildTiming.record(step: "listings.decode", ms: (decoded - fetched) * 1000) }
        switch parsed {
        case .failure(.notJSON(let parseError)):
            if let retry { return retry() }
            SellwildFailures.log(code: .listingsFetchParse, component: .listings, error: parseError, url: urlString,
                                 context: ["file": SellwildFailures.urlFileName(urlString)])
            finish(.failure(parseError))
        case .failure(.notAnObject):
            if let retry { return retry() }
            SellwildFailures.log(code: .listingsParseInvalid, component: .listings,
                                 message: "listings JSON is not an object", url: urlString)
            finish(.failure(SellwildError.invalidResponse))
        case .success(let parsed):
            reportParseProblems(parsed, component: .listings, url: urlString)
            client.listingCache.setObject(ListingsCacheEntry(response: parsed.response), forKey: request.cacheKey)
            finish(.success(parsed.response))
        }
    }
}
