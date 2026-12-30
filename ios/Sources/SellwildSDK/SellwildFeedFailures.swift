import Foundation

// SellwildFeedFailures.swift — how the feed code reports a failure
// (spec/FEED-PARITY.md section 9). The feed's parts (loader, slice steps,
// links) take a `SellwildFailureReporting`, so tests can collect what they
// report; the live one hands each failure to `SellwildFailures.log`
// (contracts/FAILURES.md), which owns the kill switches, sampling, dedupe,
// caps and the wire shape (`ctx.<key>`, `httpStatus`).

/// One failure, before it is logged.
struct SellwildFailure: Equatable {
    var code: SellwildFailureCode
    var component: SellwildFailureComponent
    var severity: SellwildFailureSeverity = .warn
    var message: String
    /// Call-site context, sent as `ctx.<key>`. Empty values are left out.
    var context: [String: String] = [:]
    /// The HTTP status of a failed request.
    var httpStatus: Int?
    /// The error caught, sent as `errName` / `errMessage`.
    var error: Error?

    /// Equal when everything but the error matches, and the errors have the
    /// same `errName`.
    static func == (lhs: SellwildFailure, rhs: SellwildFailure) -> Bool {
        lhs.code == rhs.code && lhs.component == rhs.component && lhs.severity == rhs.severity
            && lhs.message == rhs.message && lhs.context == rhs.context && lhs.httpStatus == rhs.httpStatus
            && lhs.error.map(SellwildFailures.errorName) == rhs.error.map(SellwildFailures.errorName)
    }
}

/// Where the feed's failures go.
protocol SellwildFailureReporting: AnyObject {
    func report(_ failure: SellwildFailure)
}

/// The live reporter: `SellwildFailures.log`.
final class SellwildFailureLogReporter: SellwildFailureReporting {

    static let shared = SellwildFailureLogReporter()

    func report(_ failure: SellwildFailure) {
        let context = failure.context.filter { !$0.value.isEmpty }
        SellwildFailures.log(code: failure.code, component: failure.component, severity: failure.severity,
                             error: failure.error, message: failure.message, httpStatus: failure.httpStatus,
                             context: context.isEmpty ? nil : context)
    }
}
