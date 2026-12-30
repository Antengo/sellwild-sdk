import Foundation

/// The SDK's clock for durations.
enum SellwildClock {

    /// Seconds from a clock that only goes forward and stops while the device
    /// sleeps. `ProcessInfo.systemUptime` reads the same clock, but is one of
    /// Apple's required-reason APIs, which every host app would have to declare.
    static func uptime() -> TimeInterval {
        TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
    }
}
