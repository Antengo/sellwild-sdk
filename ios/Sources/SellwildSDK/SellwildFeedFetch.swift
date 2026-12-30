// SellwildFeedFetch.swift — one GET of a JSON file with its own deadline,
// for the feed's optional files (slice manifests and files, car and sports
// files). Answers once, never throws; a slow file never holds up the feed
// past its deadline.

import Foundation

/// What a GET of a JSON file gave.
enum SellwildFetchOutcome {
    /// A 2xx whose body is JSON.
    case json(Any)
    /// Another HTTP status.
    case http(Int)
    /// No answer, or a body cut off.
    case network
    /// No answer within the deadline.
    case timeout
    /// A 2xx whose body is not JSON.
    case bad

    var json: Any? {
        if case .json(let value) = self { return value }
        return nil
    }

    /// No answer, or a body cut off: a slice or its manifest is asked once
    /// more at once (spec 2.8).
    var isUnanswered: Bool {
        if case .network = self { return true }
        return false
    }

    /// Whether the outcome is worth the one retry (spec 8.1, the web's
    /// isRetryableFeedMiss): no answer, a 5xx or a body that is not JSON. A
    /// 4xx is a settled answer.
    var isRetryable: Bool {
        switch self {
        case .json: return false
        case .http(let status): return (500...599).contains(status)
        case .network, .timeout, .bad: return true
        }
    }
}

/// Fetches JSON files. The feed takes one, so tests can stub the network.
protocol SellwildJSONFetching: AnyObject {
    /// GET `url`; `completion` runs once, on any queue, with the outcome and
    /// the milliseconds waited, or never once the returned request is
    /// cancelled. `fresh` skips every cache (the retry). `onResponse` gets the
    /// headers of any HTTP reply, before `completion`.
    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool, onResponse: ((HTTPURLResponse) -> Void)?,
                   completion: @escaping SellwildFetchDone) -> SellwildScheduled
}

/// A fetch's outcome and the milliseconds waited.
typealias SellwildFetchDone = (SellwildFetchOutcome, Int) -> Void

final class SellwildURLSessionFetcher: SellwildJSONFetching {

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool, onResponse: ((HTTPURLResponse) -> Void)? = nil,
                   completion: @escaping SellwildFetchDone) -> SellwildScheduled {
        let start = SellwildClock.uptime()
        let once = SellwildOnce()
        let finish: (SellwildFetchOutcome) -> Void = { outcome in
            completion(outcome, Int(((SellwildClock.uptime() - start) * 1000).rounded()))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = max(timeout, 0.001)
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let task = session.dataTask(with: request) { data, response, error in
            guard once.claim() else { return }
            if let http = response as? HTTPURLResponse { onResponse?(http) }
            finish(Self.outcome(data: data, response: response, error: error))
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak task] in
            guard once.claim() else { return }
            finish(.timeout)
            task?.cancel()
        }
        task.resume()
        return SellwildCancel {
            guard once.claim() else { return }
            task.cancel()
        }
    }

    /// A response as an outcome (pure).
    static func outcome(data: Data?, response: URLResponse?, error: Error?) -> SellwildFetchOutcome {
        if let error = error as? URLError, error.code == .timedOut { return .timeout }
        if error != nil { return .network }
        let http = response as? HTTPURLResponse
        if let http, !(200..<300).contains(http.statusCode) { return .http(http.statusCode) }
        if let http, isCutOff(data, http) { return .network }
        guard let data, !data.isEmpty else { return .bad }
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return .bad
        }
        return .json(json)
    }

    /// Whether the body stopped short of its Content-Length. A compressed
    /// body's length is not the one the header gives.
    private static func isCutOff(_ data: Data?, _ http: HTTPURLResponse) -> Bool {
        let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        guard encoding == "identity",
              let length = http.value(forHTTPHeaderField: "Content-Length").flatMap({ Int64($0) }) else { return false }
        return Int64(data?.count ?? 0) < length
    }
}

/// Something under way that `cancel()` calls off, once.
final class SellwildCancel: SellwildScheduled {
    private let once = SellwildOnce()
    private let work: () -> Void

    init(_ work: @escaping () -> Void = {}) { self.work = work }

    func cancel() {
        if once.claim() { work() }
    }
}

/// Requests that are dropped together. One added after `cancel()` is
/// cancelled at once. Any thread.
final class SellwildRequests: SellwildScheduled {
    private let lock = NSLock()
    private var requests: [SellwildScheduled] = []
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func add(_ request: SellwildScheduled) {
        lock.lock()
        let late = cancelled
        if !late { requests.append(request) }
        lock.unlock()
        if late { request.cancel() }
    }

    func cancel() {
        lock.lock()
        let all = requests
        requests = []
        cancelled = true
        lock.unlock()
        all.forEach { $0.cancel() }
    }
}

/// A flag that one caller can claim, once, from any thread.
final class SellwildOnce {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
