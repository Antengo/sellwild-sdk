// SellwildEventTransport.swift — how the events queue sends its batches and
// tells the time. Tests replace both.

import Foundation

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
