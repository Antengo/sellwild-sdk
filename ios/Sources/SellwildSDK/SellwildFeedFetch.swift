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

    var isTimeout: Bool {
        if case .timeout = self { return true }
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
    /// the milliseconds waited. `fresh` skips every cache (the retry).
    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool, completion: @escaping SellwildFetchDone)
}

/// A fetch's outcome and the milliseconds waited.
typealias SellwildFetchDone = (SellwildFetchOutcome, Int) -> Void

extension SellwildJSONFetching {
    /// GET `url`, caches allowed.
    func fetchJSON(_ url: URL, timeout: TimeInterval, completion: @escaping SellwildFetchDone) {
        fetchJSON(url, timeout: timeout, fresh: false, completion: completion)
    }
}

final class SellwildURLSessionFetcher: SellwildJSONFetching {

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool, completion: @escaping SellwildFetchDone) {
        let start = Date()
        let once = SellwildOnce()
        let finish: (SellwildFetchOutcome) -> Void = { outcome in
            guard once.claim() else { return }
            completion(outcome, Int((Date().timeIntervalSince(start) * 1000).rounded()))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = max(timeout, 0.001)
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let task = session.dataTask(with: request) { data, response, error in
            finish(Self.outcome(data: data, response: response, error: error))
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak task] in
            guard once.isOpen else { return }
            finish(.timeout)
            task?.cancel()
        }
        task.resume()
    }

    /// A response as an outcome (pure).
    static func outcome(data: Data?, response: URLResponse?, error: Error?) -> SellwildFetchOutcome {
        if let error = error as? URLError, error.code == .timedOut { return .timeout }
        if error != nil { return .network }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            return .http(http.statusCode)
        }
        guard let data, !data.isEmpty else { return .bad }
        guard let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return .bad
        }
        return .json(json)
    }
}

/// A flag that one caller can claim, once, from any thread.
final class SellwildOnce {
    private let lock = NSLock()
    private var done = false

    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return !done
    }

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
