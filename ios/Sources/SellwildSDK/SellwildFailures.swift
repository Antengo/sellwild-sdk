// SellwildFailures.swift — the one small failure reporter
// (spec/FEED-PARITY.md section 9). A failure becomes a `clientFailure` event
// on the SDK's events queue, in the web's shape: `action` the code, `label`
// the component, `attributes` {code, client, clientVersion, severity, msg,
// ctx.<key>...}. Never thrown, never printed.
//
// Limits, as the web's: EVENTS_ENABLED or FAILURES_ENABLED off sends none;
// FAILURES_SAMPLE_RATE keeps a reader in or out as a whole (by their uid);
// at most 20 a session, and the same code, component and message at most 3
// times a session.

import Foundation

/// One failure, before it becomes an event.
struct SellwildFailure: Equatable {
    var code: String
    var component: String
    var severity: String = "warn"
    var message: String
    /// Call-site context, sent as `ctx.<key>` attributes.
    var context: [String: String] = [:]
    /// The HTTP status of a failed request, sent as `httpStatus`.
    var httpStatus: Int? = nil
}

/// Where failures go. The feed takes one, so tests can collect them.
protocol SellwildFailureReporting: AnyObject {
    func report(_ failure: SellwildFailure)
}

final class SellwildFailureReporter: SellwildFailureReporting {

    static let shared = SellwildFailureReporter()

    static let sessionCap = 20
    static let perKeyCap = 3
    static let maxContextKeys = 8

    private let send: (SellwildEvent) -> Void
    private let lock = NSLock()
    private var sent = 0
    private var perKey: [String: Int] = [:]
    private var enabled = true
    private var sampledIn = true
    private var partnerCode: String?

    init(send: @escaping (SellwildEvent) -> Void = { SellwildAPIClient.shared.sendEvent($0) }) {
        self.send = send
    }

    /// Read the kill switches and sample rate from remote config.
    func configure(remoteValues: [String: Any]?, partnerCode: String?, uid: String) {
        let events = SellwildEvents.isEnabled(remoteValues: remoteValues)
        let failures = remoteValues?["FAILURES_ENABLED"].map { SellwildJSValue.flag($0) } ?? true
        let rate = SellwildJSValue.numeric(remoteValues?["FAILURES_SAMPLE_RATE"]) ?? 1
        lock.lock()
        enabled = events && failures
        sampledIn = Self.isSampled(uid: uid, rate: rate)
        self.partnerCode = partnerCode
        lock.unlock()
    }

    func report(_ failure: SellwildFailure) {
        lock.lock()
        let key = "\(failure.code)|\(failure.component)|\(failure.message)"
        let allowed = enabled && sampledIn && sent < Self.sessionCap && perKey[key, default: 0] < Self.perKeyCap
        if allowed {
            sent += 1
            perKey[key, default: 0] += 1
        }
        let code = partnerCode
        let capped = sent == Self.sessionCap
        lock.unlock()
        guard allowed else { return }
        var event = Self.event(for: failure, partnerCode: code)
        if capped { event.attributes?["capped"] = "1" }
        send(event)
    }

    /// The web's session sampling: fnv1a32(uid + ":failures") / 2^32 < rate.
    static func isSampled(uid: String, rate: Double) -> Bool {
        if rate >= 1 { return true }
        if rate <= 0 || rate.isNaN { return false }
        return Double(SellwildFeedHash.fnv1a32(uid + ":failures")) / 4_294_967_296 < rate
    }

    /// The `clientFailure` event for a failure (pure). Empty attributes are
    /// left out; context keys are sorted and the first 8 kept.
    static func event(for failure: SellwildFailure, partnerCode: String?) -> SellwildEvent {
        var attributes: [String: String] = [
            "client": "ios",
            "clientVersion": SellwildSDK.sdkVersion,
            "severity": failure.severity,
            "msg": failure.message,
        ]
        if let code = partnerCode, !code.isEmpty { attributes["code"] = code }
        if let status = failure.httpStatus { attributes["httpStatus"] = String(status) }
        for key in failure.context.keys.sorted().prefix(maxContextKeys) {
            if let value = failure.context[key], !value.isEmpty { attributes["ctx.\(key)"] = value }
        }
        attributes = attributes.filter { !$0.value.isEmpty }
        return SellwildEvent(event: "clientFailure", action: failure.code, label: failure.component, attributes: attributes)
    }
}
