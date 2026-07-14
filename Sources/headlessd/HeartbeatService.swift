import Foundation
import HeadlessCore
import HeadlessSystem

/// A repeating timer the heartbeat sender owns. `schedule` replaces any earlier schedule.
protocol HeartbeatTimer: AnyObject {
    func schedule(every: TimeInterval, _ fire: @escaping @Sendable () -> Void)
    func cancel()
}

/// The default timer: a `DispatchSourceTimer` on wall-clock-agnostic `DispatchTime`, which stops while the Mac
/// sleeps, so it never fires during sleep.
final class DispatchHeartbeatTimer: HeartbeatTimer {
    private let queue: DispatchQueue
    private var source: DispatchSourceTimer?

    init(queue: DispatchQueue) { self.queue = queue }

    func schedule(every: TimeInterval, _ fire: @escaping @Sendable () -> Void) {
        cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + every, repeating: every, leeway: .seconds(1))
        t.setEventHandler(handler: fire)
        t.resume()
        source = t
    }

    func cancel() {
        source?.cancel()
        source = nil
    }

    deinit { source?.cancel() }
}

/// The heartbeat sender: one timer and the sends in flight, all on its own serial queue.
/// It never calls into the Controller synchronously; `onSuccess` is hopped by the Daemon.
final class HeartbeatService: @unchecked Sendable {
    let queue: DispatchQueue
    private let client: HeartbeatSending
    private let timer: HeartbeatTimer
    private let interval: TimeInterval
    private let limit: TimeInterval
    private let log: (String) -> Void
    private let now: () -> Date

    /// A 2xx reply to a scheduled or test send of the current generation: (when, generation). Runs on `queue`.
    var onSuccess: ((Date, Int) -> Void)?

    // Queue-confined state.
    private var url: String?
    private var generation = 0
    /// The scheduled (start, wake, set or tick) send in flight, if any, with its id.
    private var scheduled: (id: Int, cancel: HeartbeatCancel)?
    /// Test sends in flight, by id.
    private var tests: [Int: HeartbeatCancel] = [:]
    private var nextID = 0

    init(client: HeartbeatSending, timer: HeartbeatTimer, queue: DispatchQueue,
         interval: TimeInterval = 300, limit: TimeInterval = 30,
         now: @escaping () -> Date = Date.init,
         log: @escaping (String) -> Void) {
        self.client = client
        self.timer = timer
        self.queue = queue
        self.interval = interval
        self.limit = limit
        self.now = now
        self.log = log
    }

    /// Start and set: send at once and restart the timer; nil cancels the timer and sends nothing.
    /// A new `generation` (a change or clear) cancels every send in flight, test sends included.
    func configure(url: String?, generation: Int) {
        queue.async { [self] in
            if generation != self.generation {
                for t in tests.values { t.cancel() }
                tests.removeAll()
            }
            self.url = url
            self.generation = generation
            restart()
        }
    }

    /// Daemon shutdown: the timer and every send in flight stop; tests reply `abandoned`.
    func stop() {
        queue.async { [self] in
            url = nil
            for t in tests.values { t.cancel() }
            tests.removeAll()
            restart()
        }
    }

    /// The Mac woke: send at once and restart the timer.
    func wake() {
        queue.async { [self] in restart() }
    }

    /// A test send outside the schedule: it never touches the timer, and ticks and wakes do not cancel it.
    /// `done` runs on `queue`; a test cancelled by a change or clear replies `abandoned`.
    func test(done: @escaping (HeartbeatTestResult) -> Void) {
        let reply = Reply(done)
        queue.async { [self] in
            guard let url else {
                reply.f(.abandoned)
                return
            }
            let id = takeID()
            let gen = generation
            let c = client.send(url, timeout: limit) { [self] outcome in
                queue.async { [self] in
                    tests[id] = nil
                    finished(outcome, url: url, generation: gen)
                    reply.f(Self.result(outcome))
                }
            }
            tests[id] = c   // `done` always hops back through `queue`, so this lands first
        }
    }

    // MARK: Internals (on `queue`)

    /// Carries a test's reply across the client's `@Sendable` callback; it only runs on `queue`.
    private final class Reply: @unchecked Sendable {
        let f: (HeartbeatTestResult) -> Void
        init(_ f: @escaping (HeartbeatTestResult) -> Void) { self.f = f }
    }

    private func takeID() -> Int {
        nextID += 1
        return nextID
    }

    /// Cancels the scheduled send in flight, then sends at once and restarts the timer, or stops when off.
    private func restart() {
        cancelScheduled()
        guard url != nil else {
            timer.cancel()
            return
        }
        sendScheduled()
        timer.schedule(every: interval) { [weak self] in
            guard let self else { return }
            queue.async { self.tick() }
        }
    }

    private func tick() {
        guard url != nil else { return }
        cancelScheduled()
        sendScheduled()
    }

    private func cancelScheduled() {
        guard let s = scheduled else { return }
        scheduled = nil
        s.cancel.cancel()
    }

    private func sendScheduled() {
        guard let url else { return }
        let id = takeID()
        let gen = generation
        let c = client.send(url, timeout: limit) { [self] outcome in
            queue.async { [self] in
                if scheduled?.id == id { scheduled = nil }
                finished(outcome, url: url, generation: gen)
            }
        }
        scheduled = (id, c)
    }

    /// Records a success for the current generation only, and logs each failure once with the host.
    private func finished(_ outcome: HeartbeatOutcome, url: String, generation gen: Int) {
        if case .success = outcome {
            if gen == generation { onSuccess?(now(), gen) }
            return
        }
        guard let reason = Self.reason(outcome) else { return }
        log("Heartbeat to \(HeartbeatURL.mask(url)) failed: \(reason)")
    }

    /// The log text of a failure, nil for success and for a send we cancelled.
    static func reason(_ o: HeartbeatOutcome) -> String? {
        switch o {
        case .success, .cancelled: nil
        case .httpStatus(let s): "HTTP \(s)"
        case .redirectRefused(let s): "redirect \(s) not followed"
        case .timedOut: "timed out"
        case .failed(let d): d
        }
    }

    /// `HeartbeatOutcome` onto the wire result: `cancelled` is `abandoned`; `failed` drops its detail.
    static func result(_ o: HeartbeatOutcome) -> HeartbeatTestResult {
        switch o {
        case .success(let s): .success(status: s)
        case .httpStatus(let s): .httpStatus(s)
        case .redirectRefused(let s): .redirectRefused(status: s)
        case .timedOut: .timedOut
        case .failed: .failed
        case .cancelled: .abandoned
        }
    }
}
