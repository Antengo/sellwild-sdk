import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Data Models

public struct SellwildPhoto: Codable {
    // Only `url` is guaranteed by the static cache; `thumbUrl` is only
    // populated by the legacy RPC endpoint. Keep both optional so a single
    // missing field doesn't drop the whole listing during decode.
    public let url: String
    public let thumbUrl: String?
    public let background: String?
}

public struct SellwildUser: Codable {
    // The cache trims this down to {id, firstName, lastName, trustLevel}.
    // The legacy RPC adds {username, membershipType}. Everything except `id`
    // is optional so a partial payload still decodes.
    public let id: String
    public let firstName: String?
    public let lastName: String?
    public let username: String?
    public let membershipType: String?
    public let trustLevel: String?
}

public struct SellwildListing: Codable, Identifiable {
    public let id: String
    public let status: String
    public let title: String
    public let text: String?
    public let url: String?
    public let categoryId: String?
    public let currency: String?
    public let price: String?
    public let strikePrice: String?
    public let has_photo: Bool?
    public let photos: [SellwildPhoto]?
    public let createdDate: String?
    /// `shippable` arrives as `Bool` on the cache endpoint and `String`
    /// ("0"/"1") on the legacy RPC endpoint. We surface it as `Bool?` and
    /// coerce both shapes in the custom decoder below.
    public let shippable: Bool?
    public let dataSourceId: String?
    public let user: SellwildUser?
    public let distance: Double?
    /// Off-platform destination ("remote_url" on the cache payload). When set
    /// this is the URL the listing card should open. Falls back to `url`, then
    /// to a Sellwild item-detail link built from `id`.
    public let remoteUrl: String?
    /// A local car's place as its file gives it ("Dublin, OH"). A car card
    /// shows it on the price line, in place of the seller line.
    public let locationText: String?

    enum CodingKeys: String, CodingKey {
        case id, status, title, text, url, categoryId, currency, price,
             strikePrice, has_photo, photos, createdDate, shippable,
             dataSourceId, user, distance, locationText
        case remoteUrl = "remote_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // `id` and `status` ship as strings on RPC but sometimes as ints on
        // the cache — accept either to avoid silent drops.
        self.id        = try Self.decodeFlexibleString(c, key: .id) ?? ""
        self.status    = try Self.decodeFlexibleString(c, key: .status) ?? ""
        self.title     = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.text      = try c.decodeIfPresent(String.self, forKey: .text)
        self.url       = try c.decodeIfPresent(String.self, forKey: .url)
        self.categoryId   = try Self.decodeFlexibleString(c, key: .categoryId)
        self.currency     = try c.decodeIfPresent(String.self, forKey: .currency)
        self.price        = try Self.decodeFlexibleString(c, key: .price)
        self.strikePrice  = try Self.decodeFlexibleString(c, key: .strikePrice)
        self.has_photo    = try c.decodeIfPresent(Bool.self, forKey: .has_photo)
        self.photos       = try c.decodeIfPresent([SellwildPhoto].self, forKey: .photos)
        self.createdDate  = try c.decodeIfPresent(String.self, forKey: .createdDate)
        self.shippable    = try Self.decodeFlexibleBool(c, key: .shippable)
        self.dataSourceId = try Self.decodeFlexibleString(c, key: .dataSourceId)
        self.user         = try c.decodeIfPresent(SellwildUser.self, forKey: .user)
        self.distance     = try c.decodeIfPresent(Double.self, forKey: .distance)
        self.remoteUrl    = try c.decodeIfPresent(String.self, forKey: .remoteUrl)
        self.locationText = try? c.decodeIfPresent(String.self, forKey: .locationText)
    }

    // `try?` in the two helpers below is not a swallowed failure: a type
    // mismatch is expected, and the next accepted type is tried.
    private static func decodeFlexibleString(
        _ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys
    ) throws -> String? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return s }
        if let n = try? c.decodeIfPresent(Int.self,    forKey: key) { return String(n) }
        if let n = try? c.decodeIfPresent(Double.self, forKey: key) { return String(n) }
        return nil
    }

    private static func decodeFlexibleBool(
        _ c: KeyedDecodingContainer<CodingKeys>, key: CodingKeys
    ) throws -> Bool? {
        if let b = try? c.decodeIfPresent(Bool.self, forKey: key)  { return b }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            return s == "1" || s.lowercased() == "true"
        }
        if let n = try? c.decodeIfPresent(Int.self, forKey: key)   { return n != 0 }
        return nil
    }

    public var displayPrice: String? {
        guard let priceStr = price,
              let value = Double(priceStr),
              value > 0 else { return nil }
        return String(format: "%.0f", value)
    }

    public var primaryPhoto: SellwildPhoto? {
        photos?.first
    }
}

public struct SellwildListingsResponse {
    public let listings: [SellwildListing]
    public let config: [String: Any]
    public let widgetCacheVersionId: String?
}

// MARK: - API Client

public final class SellwildAPIClient {

    private let session: URLSession
    let listingCache = NSCache<NSString, ListingsCacheEntry>()

    /// Analytics kill switch. Defaults on; `SellwildSDK.configure` and
    /// `SellwildAdView` set this from the resolved remote config (EVENTS_ENABLED)
    /// so events can be stopped via CMS without an app release. When off,
    /// `sendEvent` is a no-op.
    public var eventsEnabled: Bool {
        get { withEventSettings { _eventsEnabled } }
        set { withEventSettings { _eventsEnabled = newValue } }
    }

    /// Partner attribution. Set from the resolved config (CODE / partnerCode) so
    /// every event carries `attributes.code` — the events pipeline keys the
    /// partner off that field. When absent, the server stamps the partner as
    /// "Invalid", so this must be populated before any emit. Applied in
    /// `stampEvent` so it rides every batched event.
    public var partnerCode: String? {
        get { withEventSettings { _partnerCode } }
        set { withEventSettings { _partnerCode = newValue } }
    }

    // `configure` writes the two settings above off the main thread,
    // `SellwildAdView` on it, and `sendEvent` reads them on the caller's thread.
    private let eventSettingsLock = NSLock()
    private var _eventsEnabled = true
    private var _partnerCode: String?

    // MARK: Event batching
    // Analytics events are coalesced into array POSTs to /events/queue instead of
    // one request per event. API Gateway + Lambda + SQS all bill per HTTP request,
    // so batching cuts the whole chain. Mirrors the web/core/Android clients
    // (batch 100, 10s flush, 1000 cap). The FIRST event of the process is sent
    // immediately so session-start/attribution isn't delayed; the rest batch.
    private let eventsURL = URL(string: "https://events.sellwild.com/events/queue")!
    /// Runs all events queue work, in order: the buffer, the flush timer and
    /// every read of `eventTransport`.
    let eventQueue = DispatchQueue(label: "com.sellwild.sdk.eventqueue")
    private let maxEventBatch = 100
    private let maxEventQueue = 1000
    private let eventFlushInterval: TimeInterval = 10
    private var eventBuffer: [SellwildEvent] = []
    private var cancelEventFlush: (() -> Void)?
    private var hasFlushedFirstEvent = false
    private var lifecycleObservers: [NSObjectProtocol] = []
    /// Sends each batch. The SDK sets it only in `init`. A test process
    /// replaces the one of `shared` (on `eventQueue`) with a stub, since code
    /// on a live environment queues events there.
    var eventTransport: SellwildEventTransport
    /// Time for the events queue: the batch timer, and each clientFailure's
    /// `createdTime` (`SellwildFailures` reads it).
    let eventClock: SellwildEventClock

    public static let shared = SellwildAPIClient(session: SellwildNetwork.session)

    /// A client on the SDK's session (15 s request, 30 s resource timeouts).
    public convenience init() {
        self.init(session: SellwildNetwork.session)
    }

    public convenience init(session: URLSession) {
        self.init(session: session, eventTransport: .session(session), eventClock: .system)
    }

    /// Tests inject a transport that captures batches and a clock they
    /// advance by hand.
    init(session: URLSession, eventTransport: SellwildEventTransport, eventClock: SellwildEventClock) {
        self.session = session
        self.load = { request, completion in session.dataTask(with: request, completionHandler: completion).resume() }
        self.eventTransport = eventTransport
        self.eventClock = eventClock
        registerLifecycleFlush()
    }

    deinit {
        lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: Fetch Listings

    /// Writes the JSON-RPC envelope for the legacy listings endpoint. A seam
    /// for tests: the default cannot fail on the envelope it is given.
    var encodeListingsEnvelope: ([String: Any]) throws -> Data = { try JSONSerialization.data(withJSONObject: $0) }

    /// Encodes an events batch. A seam for tests: JSONEncoder cannot fail on a SellwildEvent.
    var encodeEvents: ([SellwildEvent]) throws -> Data = { try JSONEncoder().encode($0) }
    /// Runs one listings or localized-cache request on `session`. A seam for
    /// tests, which also hand back answers URLSession never gives (no body
    /// and no error).
    var load: (URLRequest, @escaping (Data?, URLResponse?, Error?) -> Void) -> Void

    /// Fetches the partner's listings feed. Each failure is reported here,
    /// once (FAILURES.md 9), and then passed to `completion`; callers do not
    /// report it again.
    public func fetchListings(
        config: SellwildConfig,
        completion: @escaping (Result<SellwildListingsResponse, Error>) -> Void
    ) {
        let listingsUrlString = config.effectiveListingsUrl
        guard let url = URL(string: listingsUrlString) else {
            SellwildFailures.log(code: .listingsUrlInvalid, component: .listings,
                                 message: "listings URL is not a valid URL", url: listingsUrlString)
            completion(.failure(SellwildError.invalidURL(listingsUrlString)))
            return
        }

        let cacheKey = SellwildListingsCore.cacheKey(url: url, partnerCode: config.partnerCode) as NSString
        if let cached = listingCache.object(forKey: cacheKey) {
            completion(.success(cached.response))
            return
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
            SellwildFailures.log(code: .listingsRequestException, component: .listings, error: error, url: url.absoluteString)
            completion(.failure(error))
            return
        }

        let pending = ListingsRequest(url: url.absoluteString, cacheKey: cacheKey,
                                      fetchTimer: SellwildTiming.start("listings.fetch"))
        sendListingsRequest(request, pending: pending, retriesLeft: 1, completion: completion)
    }

    /// Wait before the one retry of a failed feed fetch.
    var feedRetryDelay: TimeInterval = 1.0

    @available(iOS 15, macOS 12, *)
    public func fetchListings(config: SellwildConfig) async throws -> SellwildListingsResponse {
        try await withCheckedThrowingContinuation { continuation in
            fetchListings(config: config) { result in
                continuation.resume(with: result)
            }
        }
    }

    // MARK: Fetch Cache Listings (localized secondary cache)

    /// GET a state-keyed secondary listings cache and reuse the primary listing
    /// parser. The payload shape is identical to the primary feed
    /// (`result.rs`), so the same decoder applies. A non-200 (e.g. a 404 for a
    /// state with no data) resolves to `.failure` — the caller treats that as a
    /// skip and renders the primary feed unchanged. Failures are reported
    /// here, once; a 403 or 404 (a state with no cache) is not a failure.
    public func fetchCacheListings(
        url: URL,
        completion: @escaping (Result<[SellwildListing], Error>) -> Void
    ) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let urlString = url.absoluteString
        load(request) { [weak self] data, response, error in
            let finish = { (result: Result<[SellwildListing], Error>) in
                DispatchQueue.main.async { completion(result) }
            }
            if let error = error {
                Self.reportTransportError(error, component: .localized, url: urlString)
                finish(.failure(error))
                return
            }
            if let status = SellwildLoadFailure.httpFailureStatus(response) {
                if Self.isMissingStateCache(status: status) {
                    SellwildLog.debug("[SellwildAPIClient] no localized cache for this state (HTTP \(status))")
                } else {
                    SellwildFailures.log(code: .localizedFetchHttp, component: .localized,
                                         message: "HTTP \(status)", httpStatus: status, url: urlString)
                }
                finish(.failure(SellwildError.invalidResponse))
                return
            }
            guard let data = data else {
                SellwildFailures.log(code: .localizedFetchMissing, component: .localized,
                                     message: "localized cache response has no body", url: urlString)
                finish(.failure(SellwildError.noData))
                return
            }
            guard self != nil else {
                SellwildFailures.log(code: .listingsClientMissing, component: .localized, severity: .warn,
                                     message: "listings client released while a request was in flight", url: urlString)
                finish(.success([]))
                return
            }
            switch SellwildListingsCore.parse(data) {
            case .failure(.notJSON(let parseError)):
                SellwildFailures.log(code: .localizedFetchParse, component: .localized, error: parseError, url: urlString)
                finish(.failure(parseError))
            case .failure(.notAnObject):
                SellwildFailures.log(code: .listingsParseInvalid, component: .localized,
                                     message: "localized cache JSON is not an object", url: urlString)
                finish(.failure(SellwildError.invalidResponse))
            case .success(let parsed):
                Self.reportParseProblems(parsed, component: .localized, url: urlString)
                finish(.success(parsed.response.listings))
            }
        }
    }

    // MARK: Send Analytics Event

    /// Queue an analytics event. The first event of the process is flushed
    /// immediately; subsequent events are batched (up to `maxEventBatch`, or every
    /// `eventFlushInterval`, whichever comes first) and sent as one array POST.
    public func sendEvent(_ event: SellwildEvent) {
        guard eventsEnabled else { return }
        let stamped = stampEvent(event)
        eventQueue.async {
            self.eventBuffer.append(stamped)
            if self.eventBuffer.count > self.maxEventQueue {
                // Drop oldest so a persistently-failing endpoint can't grow unbounded.
                self.eventBuffer.removeFirst(self.eventBuffer.count - self.maxEventQueue)
            }
            if !self.hasFlushedFirstEvent || self.eventBuffer.count >= self.maxEventBatch {
                self.hasFlushedFirstEvent = true
                self.flushEventsLocked()
            } else {
                self.scheduleEventFlushLocked()
            }
        }
    }

    /// Force-send any queued events now. Wired to app background/terminate so the
    /// tail isn't lost while the flush timer is suspended in the background.
    public func flushEvents() {
        eventQueue.async { self.flushEventsLocked() }
    }

    /// Returns once the queue work submitted before this call has run. Tests
    /// use it instead of sleeping.
    func waitForEventQueue() {
        eventQueue.sync {}
    }

    /// Stamp platform + sdkVersion into the free-form `attributes` bag for an
    /// installed-base census (queryable in BigQuery, no server change). Caller
    /// keys are preserved; the SDK-reserved keys are applied last.
    private func stampEvent(_ event: SellwildEvent) -> SellwildEvent {
        var stamped = event
        var attributes = stamped.attributes ?? [:]
        // `attributes.type` is the ios/android discriminator the events view reads
        // (JSON_EXTRACT(attributes,'type') → the `type` column); `sdkVersion` is an
        // installed-base census field.
        attributes["type"] = "ios"
        attributes["sdkVersion"] = SellwildSDK.sdkVersion
        // Partner attribution: the events pipeline keys the partner off
        // attributes.code; without it every event lands as "Invalid". A
        // clientFailure keeps the code logFailure set (bounded, or "unknown"),
        // so its wire form matches the contract (FAILURES.md 6.3).
        let keepsCode = stamped.event == "clientFailure" && attributes["code"] != nil
        if let code = partnerCode, !code.isEmpty, !keepsCode {
            attributes["code"] = code
        }
        stamped.attributes = attributes
        return stamped
    }

    private func withEventSettings<T>(_ body: () -> T) -> T {
        eventSettingsLock.lock()
        defer { eventSettingsLock.unlock() }
        return body()
    }

    // Must run on `eventQueue`. Transport: never calls SellwildFailures.log,
    // which would feed an outage back into this queue (FAILURES.md 8.4).
    private func flushEventsLocked() {
        cancelEventFlush?()
        cancelEventFlush = nil
        guard !eventBuffer.isEmpty else { return }
        let batch = Array(eventBuffer.prefix(maxEventBatch))
        eventBuffer.removeFirst(batch.count)
        let body: Data
        do {
            body = try encodeEvents(batch)
        } catch {
            // Unreachable in practice: a SellwildEvent holds only text and an
            // Int64. Transport never reports itself (FAILURES.md 8.4, A7), so
            // this is a debug trace, not a clientFailure.
            SellwildLog.debug("[SellwildAPIClient] events batch could not be encoded and was dropped: \(error)")
            return
        }

        var request = URLRequest(url: eventsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        eventTransport.send(request) { [weak self] status, error in
            guard let self = self,
                  Self.shouldRetryEventBatch(statusCode: status, error: error) else { return }
            // Re-queue on failure (capped) and reschedule so a transient outage
            // recovers without waiting for the next event.
            self.eventQueue.async {
                self.eventBuffer.insert(contentsOf: batch, at: 0)
                if self.eventBuffer.count > self.maxEventQueue {
                    self.eventBuffer.removeFirst(self.eventBuffer.count - self.maxEventQueue)
                }
                self.scheduleEventFlushLocked()
            }
        }
    }

    // Must run on `eventQueue`.
    private func scheduleEventFlushLocked() {
        guard cancelEventFlush == nil else { return }
        cancelEventFlush = eventClock.schedule(eventFlushInterval, eventQueue) { [weak self] in
            self?.flushEventsLocked()
        }
    }

    /// Whether a failed event POST should be re-queued: any network error, or
    /// any non-2xx except 4xx — a permanent rejection, dropped so it can't
    /// retry forever — other than 408 Request Timeout / 429 Too Many Requests.
    static func shouldRetryEventBatch(statusCode: Int?, error: Error?) -> Bool {
        if error != nil { return true }
        guard let code = statusCode else { return true }
        if (200..<300).contains(code) { return false }
        if (400..<500).contains(code) { return code == 408 || code == 429 }
        return true
    }

    private func registerLifecycleFlush() {
        #if canImport(UIKit)
        let names: [Notification.Name] = [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification,
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.flushEvents()
            }
            lifecycleObservers.append(token)
        }
        #endif
    }

    /// The listings of a feed file's `result.rs` (or a bare `rs`). A listing
    /// that does not decode is left out.
    static func decodeListings(_ rs: [[String: Any]]) -> [SellwildListing] {
        let decoder = JSONDecoder()
        return rs.compactMap { dict in
            guard JSONSerialization.isValidJSONObject(dict),
                  let itemData = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
            return try? decoder.decode(SellwildListing.self, from: itemData)
        }
    }

    /// A feed file's `result` object (`rs`, `config`), or the file itself
    /// when it has none; nil when the JSON is not an object.
    static func feedFileResult(_ json: Any?) -> [String: Any]? {
        guard let obj = json as? [String: Any] else { return nil }
        return obj["result"] as? [String: Any] ?? obj
    }

    /// A feed file's listings from its JSON, or nil when it has none (not a
    /// feed file, or an empty one).
    static func feedFileListings(_ json: Any?) -> [SellwildListing]? {
        guard let rs = feedFileResult(json)?["rs"] as? [[String: Any]], !rs.isEmpty else { return nil }
        let listings = decodeListings(rs)
        return listings.isEmpty ? nil : listings
    }

    public func clearCache() {
        listingCache.removeAllObjects()
    }
}

// MARK: - Event

public struct SellwildEvent: Codable {
    public let event: String
    public let action: String?
    public let label: String?
    /// Free-form passthrough bag that lands in BigQuery. The SDK stamps
    /// `platform` + `sdkVersion` here at send time (see `sendEvent`), and
    /// `code` (partner attribution — the events pipeline keys the partner off
    /// `attributes.code`) from the resolved `partnerCode`; callers may supply
    /// additional keys, which are preserved. Optional → the key is omitted
    /// when nil (synthesized `encodeIfPresent`).
    public var attributes: [String: String]?
    public let uid: String
    public let createdTime: Int64

    public init(event: String, action: String? = nil, label: String? = nil, attributes: [String: String]? = nil) {
        self.init(event: event, action: action, label: label, attributes: attributes,
                  uid: SellwildSession.shared.uid, createdTime: Int64(Date().timeIntervalSince1970 * 1000))
    }

    init(event: String, action: String?, label: String?, attributes: [String: String]?, uid: String, createdTime: Int64) {
        self.event = event
        self.action = action
        self.label = label
        self.attributes = attributes
        self.uid = uid
        self.createdTime = createdTime
    }
}

// MARK: - Event transport and clock

/// Sends one events batch (a POST to /events/queue) and reports the HTTP
/// status (nil without a response) and the transport error, or nil. Like the
/// rest of the queue it never reports its own failures.
struct SellwildEventTransport {
    var send: (_ request: URLRequest, _ completion: @escaping (_ statusCode: Int?, _ error: Error?) -> Void) -> Void

    static func session(_ session: URLSession) -> SellwildEventTransport {
        SellwildEventTransport { request, completion in
            session.dataTask(with: request) { _, response, error in
                completion((response as? HTTPURLResponse)?.statusCode, error)
            }.resume()
        }
    }
}

/// The events queue's time source.
struct SellwildEventClock {
    /// Epoch milliseconds.
    var now: () -> Int64
    /// Runs `work` on `queue` after `delay` seconds. The returned closure
    /// cancels it.
    var schedule: (_ delay: TimeInterval, _ queue: DispatchQueue, _ work: @escaping () -> Void) -> () -> Void

    static let system = SellwildEventClock(
        now: { Int64(Date().timeIntervalSince1970 * 1000) },
        schedule: { delay, queue, work in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + delay)
            timer.setEventHandler(handler: work)
            timer.resume()
            return { timer.cancel() }
        }
    )
}

// MARK: - Analytics kill switch

/// Resolves the analytics kill switch from remote config. Events are enabled
/// unless the CMS explicitly disables them (EVENTS_ENABLED = false / "false" /
/// 0). An absent key leaves events ON so analytics are never silently dropped.
public enum SellwildEvents {
    /// `EVENTS_ENABLED` with the contract's flag coercion (FAILURES.md 5.3):
    /// booleans as is, numbers `!= 0`, text off for `false`/`0`/`no`/`off`
    /// after ASCII trim and ASCII lower case, anything else (or absent) on.
    public static func isEnabled(remoteValues: [String: Any]?) -> Bool {
        SellwildFailuresCore.coerceFlag(remoteValues?["EVENTS_ENABLED"])
    }
}

// MARK: - Session

public final class SellwildSession {
    public static let shared = SellwildSession()
    static let key = "_sw_uid"

    /// The reader id (`_sw_uid`): a lower-case UUID v4, kept for good in
    /// UserDefaults. The events, slice steps and `sw_wuid` all use it.
    public lazy var uid: String = Self.readerId(defaults: .standard)

    /// The stored reader id, made once. An id an older SDK stored upper-case
    /// is lower-cased and written back, so the web and the app hash the same
    /// id the same way.
    static func readerId(defaults: UserDefaults) -> String {
        if let stored = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty {
            let lower = stored.lowercased()
            if lower != stored { defaults.set(lower, forKey: key) }
            return lower
        }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: key)
        return id
    }
}

// MARK: - Errors

public enum SellwildError: LocalizedError {
    case invalidURL(String)
    case noData
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "Invalid URL: \(url)"
        case .noData:              return "No data received from server"
        case .invalidResponse:     return "Invalid response format"
        }
    }
}

// MARK: - Cache Entry

final class ListingsCacheEntry: NSObject {
    let response: SellwildListingsResponse
    init(response: SellwildListingsResponse) { self.response = response }
}
