import Foundation
import XCTest
@testable import SellwildSDK

/// spec/feed-vectors.json, made by running the web widget's own functions.
enum FeedVectors {
    static let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // SellwildSDKTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // ios
        .deletingLastPathComponent()   // repo root
        .appendingPathComponent("spec/feed-vectors.json")

    static func load() throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any])
    }

    static func cases(_ name: String) throws -> [[String: Any]] {
        try XCTUnwrap(load()[name] as? [[String: Any]], "vectors have no \(name)")
    }
}

/// A listing decoded the way the feed decodes one.
func makeListing(_ id: String, _ extra: [String: Any] = [:]) throws -> SellwildListing {
    var dict: [String: Any] = ["id": id, "title": "Listing \(id)", "status": "1"]
    extra.forEach { dict[$0.key] = $0.value }
    return try makeListing(json: dict)
}

func makeListing(json: [String: Any]) throws -> SellwildListing {
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(SellwildListing.self, from: data)
}

/// A feed file's JSON with these listing ids.
func feedFile(_ ids: [String], config: [String: Any]? = nil, extra: [String: Any] = [:]) -> [String: Any] {
    var result: [String: Any] = ["rs": ids.map { id -> [String: Any] in
        var l: [String: Any] = ["id": id, "title": "Listing \(id)", "status": "1"]
        extra.forEach { l[$0.key] = $0.value }
        return l
    }]
    if let config { result["config"] = config }
    return ["result": result]
}

func ids(_ listings: [SellwildListing]) -> [String] { listings.map(\.id) }

/// A config whose remote values are `remote`.
/// Example `linkRules`, as the remote app config carries them (spec 5).
/// Hosts and ids are made up.
let exampleLinkRulesJSON: [String: Any] = [
    "dealer": ["hosts": ["dealer.example"], "dataSource": "31", "tagParam": "tag", "clickEvent": "clickDealer"],
    "shop": ["hosts": ["shop.example"], "dataSource": "35",
             "clickUrl": "https://clicks.example/click?p=100001&a=2000002&url=", "productQuery": "&tda=2000002"]
]

/// `exampleLinkRulesJSON`, parsed.
var exampleLinkRules: SellwildLinkRules { SellwildLinkRules.parse(exampleLinkRulesJSON) }

func makeConfig(partnerCode: String = "examplepub",
                listingsUrl: String = "https://cache.sellwild.com/listings-img-data-sm-avif-examplepub",
                remote: [String: Any] = [:], file: StaticString = #filePath, line: UInt = #line) -> SellwildConfig {
    var c = SellwildConfig(partnerCode: partnerCode, listingsUrl: listingsUrl, slug: "examplepub-app")
    do {
        c.remoteJSON = try JSONSerialization.data(withJSONObject: remote)
    } catch {
        XCTFail("remote config did not encode: \(error)", file: file, line: line)
    }
    return c
}

/// Answers each URL from a table (a URL not in it is a 404), off the caller's thread.
final class StubFetcher: SellwildJSONFetching {
    private let lock = NSLock()
    private var table: [String: SellwildFetchOutcome] = [:]
    private var _requested: [String] = []
    private var _timeouts: [TimeInterval] = []
    private var _fresh: [Bool] = []
    private var queued: [String: [SellwildFetchOutcome]] = [:]

    /// Answers `url` with these in turn, then with its table entry (or 404).
    func queue(_ url: String, _ outcomes: [SellwildFetchOutcome]) {
        lock.lock(); queued[url] = outcomes; lock.unlock()
    }

    subscript(url: String) -> SellwildFetchOutcome? {
        get { lock.lock(); defer { lock.unlock() }; return table[url] }
        set { lock.lock(); table[url] = newValue; lock.unlock() }
    }

    var requested: [String] { lock.lock(); defer { lock.unlock() }; return _requested }
    var timeouts: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return _timeouts }
    var fresh: [Bool] { lock.lock(); defer { lock.unlock() }; return _fresh }

    func fetchJSON(_ url: URL, timeout: TimeInterval, fresh: Bool,
                   completion: @escaping (SellwildFetchOutcome, Int) -> Void) {
        lock.lock()
        let key = url.absoluteString
        _requested.append(key)
        _timeouts.append(timeout)
        _fresh.append(fresh)
        let outcome: SellwildFetchOutcome
        if var next = queued[key], !next.isEmpty {
            outcome = next.removeFirst()
            queued[key] = next
        } else {
            outcome = table[key] ?? .http(404)
        }
        lock.unlock()
        DispatchQueue.global().async { completion(outcome, 7) }
    }
}

/// App storage in memory; can be told to throw.
final class MemoryStore: SellwildKeyValueStore {
    struct Refused: Error {}
    var values: [String: String] = [:]
    var throwOnRead = false
    var throwOnWrite = false

    func string(forKey key: String) throws -> String? {
        if throwOnRead { throw Refused() }
        return values[key]
    }

    func set(_ value: String, forKey key: String) throws {
        if throwOnWrite { throw Refused() }
        values[key] = value
    }
}

/// Keeps every failure reported.
final class CollectingReporter: SellwildFailureReporting {
    private let lock = NSLock()
    private var _failures: [SellwildFailure] = []
    var failures: [SellwildFailure] { lock.lock(); defer { lock.unlock() }; return _failures }
    var codes: [String] { failures.map(\.code.rawValue) }

    func report(_ failure: SellwildFailure) {
        lock.lock(); _failures.append(failure); lock.unlock()
    }
}

/// Serves canned HTTP replies to a URLSession, in order, per URL; a URL
/// with no reply left never answers.
/// (Named apart from `Support/StubURLProtocol`, whose one handler answers
/// every URL.)
final class QueuedURLProtocol: URLProtocol {
    struct Reply {
        var status: Int
        var body: Data
    }

    private static let lock = NSLock()
    private static var replies: [String: [Reply]] = [:]
    private static var _requests: [URLRequest] = []

    static func reset() {
        lock.lock(); replies = [:]; _requests = []; lock.unlock()
    }

    static func enqueue(_ url: String, status: Int, body: String) {
        lock.lock(); replies[url, default: []].append(Reply(status: status, body: Data(body.utf8))); lock.unlock()
    }

    static var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [QueuedURLProtocol.self]
        return URLSession(configuration: config)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url?.absoluteString ?? ""
        Self.lock.lock()
        Self._requests.append(request)
        let reply = Self.replies[key]?.isEmpty == false ? Self.replies[key]!.removeFirst() : nil
        Self.lock.unlock()
        guard let reply else { return }   // never answers
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
