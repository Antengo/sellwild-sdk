import Foundation

/// How bad a failure is (contracts/FAILURES.md 6.3).
public enum SellwildFailureSeverity: String, CaseIterable {
    /// The surface could not render.
    case fatal
    /// The operation failed and a fallback was used.
    case error
    /// Degraded but handled.
    case warn
}

/// The part of the SDK a failure belongs to. It is the event's `label`.
public enum SellwildFailureComponent: String, CaseIterable {
    case configure, remoteConfig, listings, localized, feed, banner, native, video, house,
         bridge, webview, widget, shorts, tv, flipcard, growthcode, geo, storage, sdk
}

/// Reports SDK failures as `clientFailure` events through the existing events
/// queue (`SellwildAPIClient.shared` → events.sellwild.com/events/queue).
/// The contract is contracts/FAILURES.md.
///
///     do {
///         (data, response) = try await session.data(for: request)
///     } catch {
///         SellwildFailures.log(code: .configFetchNetwork, component: .remoteConfig,
///                              error: error, url: url.absoluteString)
///     }
///
/// Log a failure once, at the lowest layer that sees it; callers that only
/// pass a failure on do not log it again. Ad no-fill is not a failure.
///
/// `log` never throws, never waits on the network and never crashes. What it
/// sends is decided by `SellwildFailuresCore` (kill switches, sampling, dedupe
/// and caps). With the SDK debug flag on it prints one line per call. It is
/// one of the two places in the SDK allowed to print (the other is
/// `SellwildLog`).
public enum SellwildFailures {

    /// What every failure event carries (FAILURES.md 3.2).
    public struct Context {
        /// The partner code. `SellwildSDK.configure` sets it before it fetches
        /// the remote config, so config failures carry the partner.
        public var partnerCode: String?
        /// Echo one line per `log` call.
        public var debug = false
        /// Raw remote `EVENTS_ENABLED`. nil (remote config not loaded) is on.
        public var eventsEnabled: Any?
        /// Raw remote `FAILURES_ENABLED`. nil is on.
        public var failuresEnabled: Any?
        /// A local override of `FAILURES_ENABLED`. It wins over the remote value.
        public var failuresEnabledOverride: Bool?
        /// Raw remote `FAILURES_SAMPLE_RATE`. nil is rate 1.
        public var failuresSampleRate: Any?
        /// `react-native` or `flutter` when a wrapper hosts the SDK. Set with
        /// `setWrapper(_:)`.
        public internal(set) var wrapper: String?
        public internal(set) var client = "ios"
        public internal(set) var clientVersion = SellwildSDK.sdkVersion
        /// The host app's bundle id, read once (fv 2 app context).
        public internal(set) var appId = SellwildAppInfo.current.appId
        /// The host app's CFBundleShortVersionString.
        public internal(set) var appVersion = SellwildAppInfo.current.appVersion
        /// `iOS <version>`, e.g. `iOS 26.1`.
        public internal(set) var os = SellwildAppInfo.current.os
        /// The model identifier, e.g. `iPhone16,2`.
        public internal(set) var device = SellwildAppInfo.current.device
        /// The remote-config slug `configure` fetched.
        public internal(set) var slug: String?

        /// Whether failures are reported at all: `EVENTS_ENABLED` and the
        /// effective `FAILURES_ENABLED`, both with the contract coercion (5.3).
        public var isEnabled: Bool {
            SellwildFailuresCore.coerceFlag(eventsEnabled) && SellwildFailuresCore.coerceFlag(effectiveFailuresEnabled)
        }

        /// `FAILURES_SAMPLE_RATE` with the contract coercion (5.4), in [0, 1].
        public var sampleRate: Double {
            SellwildFailuresCore.coerceRate(failuresSampleRate)
        }

        private var effectiveFailuresEnabled: Any? {
            if let local = failuresEnabledOverride { return local }
            return failuresEnabled
        }

        var core: SellwildFailuresCore.Context {
            SellwildFailuresCore.Context(
                partnerCode: partnerCode, client: client, clientVersion: clientVersion, wrapper: wrapper,
                release: nil, appId: appId, appVersion: appVersion, os: os, device: device, slug: slug,
                eventsEnabled: eventsEnabled, failuresEnabled: effectiveFailuresEnabled,
                failuresSampleRate: failuresSampleRate
            )
        }
    }

    /// Where `log` gets its time and uid, and where its events go. Tests swap
    /// them with `setDependencies(_:)`.
    struct Dependencies {
        /// Epoch milliseconds, from the events queue's clock.
        var now: () -> Int64
        /// The events queue uid, so sampling and the wire agree.
        var uid: () -> String
        /// Queues one event.
        var push: (SellwildFailuresCore.Event) throws -> Void
        /// Sends the queue now (first failure of the session, and fatal ones).
        var flush: () throws -> Void
        /// Writes the debug echo.
        var echo: (String) -> Void
        /// The call stack where `log` was called (`Thread.callStackSymbols`).
        var callStack: () -> [String]

        /// The events queue of `client` (the shared one in the SDK; tests pass
        /// one built on a capturing transport) and `print`.
        static func live(client: SellwildAPIClient = .shared) -> Dependencies {
            Dependencies(
                now: { client.eventClock.now() },
                uid: { SellwildSession.shared.uid },
                push: { client.sendEvent(SellwildEvent(failure: $0)) },
                flush: { client.flushEvents() },
                echo: { print($0) },
                callStack: { Thread.callStackSymbols }
            )
        }
    }

    // Recursive, so a `setContext` closure may read `context`.
    private static let lock = NSRecursiveLock()
    private static var state = SellwildFailuresCore.State()
    private static var current = Context()
    private static var dependencies = Dependencies.live()
    private static var internalErrors = 0
    private static let loggingKey = "com.sellwild.sdk.failures.logging"

    /// A copy of the current context.
    public static var context: Context {
        locked { current }
    }

    /// Changes the context:
    ///
    ///     SellwildFailures.setContext { $0.failuresEnabledOverride = false }
    ///
    /// The closure edits a copy, so it may read `context` itself.
    public static func setContext(_ update: (inout Context) -> Void) {
        locked {
            var next = current
            update(&next)
            current = next
        }
    }

    /// Marks failures as coming from a wrapper (`react-native` or `flutter`).
    /// The React Native and Flutter bridges call this; any other value is not sent.
    public static func setWrapper(_ wrapper: String?) {
        locked { current.wrapper = wrapper }
    }

    /// Reports one failure. See the type documentation.
    ///
    /// - Parameters:
    ///   - code: The registry code (contracts/failure-codes.json).
    ///   - component: The event label.
    ///   - severity: `.error` unless the surface could not render (`.fatal`) or
    ///     the failure was handled with no visible effect (`.warn`).
    ///   - error: Sent as its type name and localized description, sanitized.
    ///   - message: What failed, without PII. Sanitized and cut to 200.
    ///   - httpStatus: Sent when it is 100–999.
    ///   - url: Only its host is sent.
    ///   - zoneId: The ad zone, when there is one.
    ///   - context: What the call site knows that helps debug it, e.g.
    ///     `["file": "listings-acme.json", "attempt": 2]`: at most 8 keys
    ///     matching `^[a-z][a-zA-Z0-9_]{0,31}$`, values `String` or a finite
    ///     number, sent as `ctx.<key>`. Never listing text or other PII.
    ///
    /// The stack sent is where `log` was called (`Thread.callStackSymbols`,
    /// without the frames inside `SellwildFailures`): Swift errors carry none.
    public static func log(
        code: SellwildFailureCode,
        component: SellwildFailureComponent,
        severity: SellwildFailureSeverity = .error,
        error: Error? = nil,
        message: String? = nil,
        httpStatus: Int? = nil,
        url: String? = nil,
        zoneId: String? = nil,
        context callContext: [String: Any]? = nil
    ) {
        let symbols = locked { dependencies }.callStack
        record(SellwildFailuresCore.Input(
            code: code.rawValue, component: component.rawValue, severity: severity.rawValue,
            errName: error.map(errorName), errMessage: capInput(error?.localizedDescription),
            message: capInput(message), httpStatus: httpStatus, url: url, zoneId: zoneId, context: callContext
        ), stack: { callerStack(symbols()) })
    }

    /// `log` with a stack the SDK already has (from an OS report such as a
    /// MetricKit diagnostic) instead of where it was called. Internal: call
    /// sites pass errors.
    static func logReport(code: SellwildFailureCode, component: SellwildFailureComponent,
                          severity: SellwildFailureSeverity, message: String, stack: String?,
                          context callContext: [String: Any]? = nil) {
        record(SellwildFailuresCore.Input(
            code: code.rawValue, component: component.rawValue, severity: severity.rawValue,
            message: capInput(message), context: callContext
        ), stack: { capInput(stack, max: stackInputMax) })
    }

    /// `stack` is asked for only when the failure is sent: reading one takes
    /// milliseconds, and a failure in a loop is mostly dropped.
    private static func record(_ input: SellwildFailuresCore.Input, stack: () -> String?) {
        // A nested call from inside log (a sink that fails and reports it)
        // returns at once instead of recursing.
        let thread = Thread.current.threadDictionary
        guard thread[loggingKey] == nil else { return }
        thread[loggingKey] = true
        defer { thread.removeObject(forKey: loggingKey) }

        let (context, deps) = locked { (current, dependencies) }
        do {
            let uid = deps.uid()
            let now = deps.now()
            let decide = { (state: SellwildFailuresCore.State, input: SellwildFailuresCore.Input) in
                SellwildFailuresCore.decide(state: state, input: input, context: context.core, uid: uid, now: now)
            }
            let (before, decision) = locked { () -> (SellwildFailuresCore.State, SellwildFailuresCore.Decision) in
                let before = state
                let decision = decide(before, input)
                state = decision.state
                return (before, decision)
            }
            if context.debug { deps.echo(SellwildFailuresCore.echoLine(input: input, decision: decision)) }
            if decision.event != nil {
                // The same decision, now with its stack.
                var whole = input
                whole.stack = stack()
                guard let event = decide(before, whole).event else { return }
                try deps.push(event)
                if decision.flushNow { try deps.flush() }
            }
        } catch let caught {
            // The one failure that is not reported: reporting it would recurse.
            // It is counted for tests and echoed in debug.
            locked { internalErrors += 1 }
            if context.debug {
                deps.echo("[Sellwild] failure internal \(errorName(caught)) \(SellwildFailuresCore.sanitizeMessage(caught.localizedDescription))")
            }
        }
    }

    /// Input cap (FAILURES.md 3.3 item 4): the most UTF-16 units of message
    /// and error message handed to the pure core. Its sanitizer patterns
    /// backtrack superlinearly on long runs of letters and digits, and `log`
    /// must never block. Only 200 code points are ever sent, so the cut
    /// changes nothing but pathological input.
    static let messageInputMax = 1000

    /// The first `max` UTF-16 units of `text`. When the cut splits a surrogate
    /// pair, the text ends in U+FFFD: that is what cleanText makes of the lone
    /// high surrogate TS, Kotlin and Dart keep, and a Swift string cannot hold
    /// one. So every platform hands the core the same text.
    static func capInput(_ text: String?, max: Int = messageInputMax) -> String? {
        text.map { SellwildFailuresCore.capInput($0, max: max) }
    }

    /// The file name at the end of a URL's path, without its query or
    /// fragment, e.g. `listings-acme.json`: call-site context that names
    /// the resource without sending the URL. Empty when the path ends in `/`.
    static func urlFileName(_ url: String) -> String {
        var path = Substring(url)
        if let cut = url.firstIndex(where: { $0 == "?" || $0 == "#" }) { path = url[..<cut] }
        if let slash = path.lastIndex(of: "/") { return String(path[path.index(after: slash)...]) }
        return String(path)
    }

    /// Input cap for the stack text: 30 frames of at most 500 units each.
    static let stackInputMax = 16000

    /// The stack `log` sends (pure): `symbols` from `Thread.callStackSymbols`
    /// without its first frame (the capture itself) and the frames inside
    /// SellwildFailures that follow, so the first frame is the call site.
    /// Those frames name the enum mangled (`SellwildSDK0A8FailuresO`) or
    /// demangled (`SellwildFailures.`). Swift symbols stay mangled: there is no
    /// public demangler. nil when nothing is left.
    static func callerStack(_ symbols: [String]) -> String? {
        let frames = symbols.dropFirst()
            .drop { $0.contains("SellwildSDK0A8FailuresO") || $0.contains("SellwildFailures.") }
        guard !frames.isEmpty else { return nil }
        let lines = frames.prefix(SellwildFailuresCore.Limits.stackFrames)
        return capInput(lines.joined(separator: "\n"), max: stackInputMax)
    }

    /// The `errName` of an error (FAILURES.md 3.3): the Swift type name, or
    /// `<domain>(<code>)` for an NSError and for the Foundation types that
    /// wrap one (URLError, CocoaError), e.g. `NSURLErrorDomain(-1001)`.
    static func errorName(_ error: Error) -> String {
        let errorType = type(of: error)
        guard errorType is NSError.Type else { return String(describing: errorType) }
        let ns = error as NSError
        return "\(ns.domain)(\(ns.code))"
    }

    // MARK: Test seams

    /// Errors thrown inside `log` (by the sink) since the last reset.
    static var internalErrorCount: Int {
        locked { internalErrors }
    }

    /// The pure-core state: session count and dedupe keys.
    static var coreState: SellwildFailuresCore.State {
        locked { state }
    }

    static func setDependencies(_ deps: Dependencies) {
        locked { dependencies = deps }
    }

    /// Back to a fresh session: no state, default context, live dependencies
    /// and a zero internal error count. For tests, including a wrapper's own
    /// (FAILURES.md 3.1); the SDK never calls it.
    public static func resetForTests() {
        locked {
            state = SellwildFailuresCore.State()
            current = Context()
            dependencies = .live()
            internalErrors = 0
        }
    }

    private static func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

extension SellwildEvent {
    /// The queue form of a clientFailure event: its uid and createdTime come
    /// from the failure, not from now.
    init(failure: SellwildFailuresCore.Event) {
        self.init(event: failure.event, action: failure.action, label: failure.label,
                  attributes: failure.attributes, uid: failure.uid, createdTime: failure.createdTime)
    }
}
