import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd

/// A timer that fires only when the test says so.
final class FakeHeartbeatTimer: HeartbeatTimer, @unchecked Sendable {
    private(set) var every: TimeInterval?
    private(set) var schedules = 0
    private(set) var cancels = 0
    private var fire: (@Sendable () -> Void)?
    var running: Bool { fire != nil }

    func schedule(every: TimeInterval, _ fire: @escaping @Sendable () -> Void) {
        self.every = every
        schedules += 1
        self.fire = fire
    }
    func cancel() {
        cancels += 1
        fire = nil
    }
    /// Fires the tick when scheduled; false when cancelled.
    @discardableResult func tick() -> Bool {
        guard let fire else { return false }
        fire()
        return true
    }
}

final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var _lines: [String] = []
    var lines: [String] { lock.withLock { _lines } }
    func add(_ s: String) { lock.withLock { _lines.append(s) } }
}

/// A HeartbeatService on a private queue with a fake client and timer.
final class HeartbeatRig: @unchecked Sendable {
    let queue = DispatchQueue(label: "test.heartbeat")
    let client = FakeHeartbeatClient()
    let timer = FakeHeartbeatTimer()
    let logs = LogLines()
    let service: HeartbeatService
    private let lock = NSLock()
    private var _successes: [(Date, Int)] = []
    var successes: [(Date, Int)] { lock.withLock { _successes } }
    static let clock = Date(timeIntervalSince1970: 1_800_000_000)

    init() {
        let logs = logs
        service = HeartbeatService(client: client, timer: timer, queue: queue,
                                   now: { HeartbeatRig.clock }, log: { logs.add($0) })
        service.onSuccess = { [unowned self] d, g in lock.withLock { _successes.append((d, g)) } }
    }

    /// Runs everything queued on the service's queue, twice, so reply hops land too.
    func flush() {
        queue.sync {}
        queue.sync {}
    }
    func configure(_ url: String?, _ gen: Int) { service.configure(url: url, generation: gen); flush() }
    func wake() { service.wake(); flush() }
    func tick() { queue.sync { _ = timer.tick() }; flush() }

    final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var _v: [HeartbeatTestResult] = []
        var values: [HeartbeatTestResult] { lock.withLock { _v } }
        func add(_ r: HeartbeatTestResult) { lock.withLock { _v.append(r) } }
    }
    func test() -> Results {
        let r = Results()
        service.test { r.add($0) }
        flush()
        return r
    }
}

private let url = "https://hc-ping.com/abc-123"
private let url2 = "http://kuma.local:3001/api/push/XYZ?status=up"

@Suite("HeartbeatService scheduling")
struct HeartbeatServiceSchedulingTests {
    @Test func configureSendsAtOnceAndStarts300sTimerWith30sLimit() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        #expect(rig.client.sends.map(\.url) == [url])
        #expect(rig.client.sends.map(\.timeout) == [30])
        #expect(rig.timer.every == 300)
        #expect(rig.timer.running)
    }

    @Test func eachTickSendsOnceThroughTheLimit() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        rig.client.sends[0].finish(.success(200))
        rig.tick()
        rig.tick()
        #expect(rig.client.sends.count == 3)
        #expect(rig.client.sends.allSatisfy { $0.url == url && $0.timeout == 30 })
    }

    @Test func wakeSendsAtOnceAndRestartsTheTimer() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        let before = rig.timer.schedules
        rig.wake()
        #expect(rig.client.sends.count == 2)
        #expect(rig.timer.schedules == before + 1)
        #expect(rig.timer.every == 300)
    }

    @Test func wakeAndConfigureCancelTheScheduledSendStillInFlight() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        rig.wake()
        #expect(rig.client.sends[0].cancelled)
        rig.configure(url, 1)   // identical re-set
        #expect(rig.client.sends[1].cancelled)
        #expect(rig.client.sends.count == 3)
        #expect(rig.logs.lines.isEmpty)   // our own cancels are not failures
    }

    @Test func wakeWhileOffSendsNothing() {
        let rig = HeartbeatRig()
        rig.wake()
        rig.configure(nil, 0)
        rig.wake()
        #expect(rig.client.sends.isEmpty)
        #expect(!rig.timer.running)
    }

    @Test func clearCancelsTheTimerAndSendsNothing() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        rig.configure(nil, 2)
        #expect(!rig.timer.running)
        #expect(rig.client.sends.count == 1)
        #expect(rig.client.sends[0].cancelled)
        #expect(!rig.timer.tick())
        rig.wake()
        #expect(rig.client.sends.count == 1)
    }

    @Test func testSendNeitherRestartsNorDelaysTheTimer() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        let schedules = rig.timer.schedules, cancels = rig.timer.cancels
        _ = rig.test()
        #expect(rig.timer.schedules == schedules)
        #expect(rig.timer.cancels == cancels)
        #expect(rig.client.sends.count == 2)
        #expect(rig.client.sends[1].timeout == 30)
        rig.tick()
        #expect(rig.client.sends.count == 3)   // the tick still goes out on time
    }

    @Test func ticksAndWakesDoNotCancelATest() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        let r = rig.test()
        let testSend = rig.client.sends[1]
        rig.tick()
        rig.wake()
        #expect(!testSend.cancelled)
        testSend.finish(.httpStatus(404))
        rig.flush()
        #expect(r.values == [.httpStatus(404)])
    }

    @Test func testWhileOffReportsAbandonedAndSendsNothing() {
        let rig = HeartbeatRig()
        let r = rig.test()
        #expect(r.values == [.abandoned])
        #expect(rig.client.sends.isEmpty)
    }

    @Test func realTimerRepeatsOnItsQueue() async throws {
        let q = DispatchQueue(label: "test.timer")
        let t = DispatchHeartbeatTimer(queue: q)
        let fired = HeartbeatRig.Results()
        q.sync { t.schedule(every: 0.05) { fired.add(.timedOut) } }
        try await Task.sleep(for: .milliseconds(400))
        q.sync { t.cancel() }
        let n = fired.values.count
        #expect(n >= 2)
        try await Task.sleep(for: .milliseconds(150))
        #expect(fired.values.count == n)
    }

    enum Event: CaseIterable { case start, wake, tick, configure, clear, test, reply }

    /// For any sequence of start, wake, tick and configure events that ends with the URL nil,
    /// no send follows the last `configure(nil)`.
    @Test(arguments: 0..<200)
    func property4OffNeverSends(seed: Int) {
        var rng = SplitMix(UInt64(seed))
        let rig = HeartbeatRig()
        var gen = 0
        var current: String?
        for _ in 0..<Int.random(in: 1...20, using: &rng) {
            switch Event.allCases.randomElement(using: &rng)! {
            case .start: rig.configure(current, gen)
            case .wake: rig.wake()
            case .tick: rig.tick()
            case .configure:
                let next = Bool.random(using: &rng) ? url : url2
                if next != current { gen += 1 }
                current = next
                rig.configure(current, gen)
            case .clear:
                if current != nil { gen += 1 }
                current = nil
                rig.configure(nil, gen)
            case .test: _ = rig.test()
            case .reply: rig.client.pending.randomElement(using: &rng)?.finish(.success(200))
            }
        }
        if current != nil { gen += 1 }
        rig.configure(nil, gen)
        let after = rig.client.sends.count
        #expect(rig.client.pending.isEmpty)
        for _ in 0..<Int.random(in: 0...10, using: &rng) {
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: rig.wake()
            case 1: rig.tick()
            case 2: _ = rig.test()
            default: rig.configure(nil, gen)
            }
        }
        #expect(rig.client.sends.count == after)
        #expect(!rig.timer.running)
    }
}

@Suite("HeartbeatService generations")
struct HeartbeatServiceGenerationTests {
    @Test func changeCancelsEverySendInFlightAndATestRepliesAbandoned() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        let r1 = rig.test(), r2 = rig.test()
        #expect(rig.client.pending.count == 3)
        rig.configure(url2, 2)
        #expect(rig.client.sends.prefix(3).allSatisfy { $0.cancelled })
        #expect(r1.values == [.abandoned])
        #expect(r2.values == [.abandoned])
        #expect(rig.client.sends.count == 4)
        #expect(rig.client.sends[3].url == url2)
        #expect(rig.logs.lines.isEmpty)
    }

    @Test func clearCancelsTestsToo() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        let r = rig.test()
        rig.configure(nil, 2)
        #expect(r.values == [.abandoned])
        #expect(rig.client.pending.isEmpty)
    }

    @Test func identicalReSetKeepsTheTestRunning() {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        let r = rig.test()
        let t = rig.client.sends[1]
        rig.configure(url, 1)
        #expect(!t.cancelled)
        t.finish(.success(200))
        rig.flush()
        #expect(r.values == [.success(status: 200)])
    }

    @Test func success2xxToScheduledAndTestFiresOnSuccessWithItsGeneration() {
        let rig = HeartbeatRig()
        rig.configure(url, 7)
        rig.client.sends[0].finish(.success(204))
        rig.flush()
        let r = rig.test()
        rig.client.sends[1].finish(.success(200))
        rig.flush()
        #expect(r.values == [.success(status: 200)])
        #expect(rig.successes.map(\.1) == [7, 7])
        #expect(rig.successes.allSatisfy { $0.0 == HeartbeatRig.clock })
    }

    @Test func staleReplyAfterAChangeNeverCounts() {
        let rig = HeartbeatRig()
        rig.client.cancelFinishes = false   // the old reply races the cancel
        rig.configure(url, 1)
        let r = rig.test()
        rig.configure(url2, 2)
        rig.client.sends[0].finish(.success(200))
        rig.client.sends[1].finish(.success(200))
        rig.flush()
        #expect(rig.successes.isEmpty)
        #expect(r.values == [.success(status: 200)])   // the test still gets its answer
        rig.client.sends[2].finish(.success(200))
        rig.flush()
        #expect(rig.successes.map(\.1) == [2])
    }

    @Test(arguments: [
        (HeartbeatOutcome.httpStatus(404), "HTTP 404"),
        (.redirectRefused(302), "redirect 302 not followed"),
        (.timedOut, "timed out"),
        (.failed("-1004 Could not connect to the server."), "-1004 Could not connect to the server."),
    ])
    func eachFailureIsLoggedOnceWithTheHostAndReason(outcome: HeartbeatOutcome, reason: String) {
        let rig = HeartbeatRig()
        rig.configure(url, 1)
        rig.client.sends[0].finish(outcome)
        rig.flush()
        #expect(rig.logs.lines == ["Heartbeat to hc-ping.com failed: \(reason)"])
        #expect(!rig.logs.lines.joined().contains("abc-123"))
        #expect(rig.successes.isEmpty)
        let r = rig.test()
        rig.client.sends[1].finish(outcome)
        rig.flush()
        #expect(rig.logs.lines.count == 2)
        #expect(r.values == [HeartbeatService.result(outcome)])
    }

    @Test func failedTestDropsTheDetail() {
        #expect(HeartbeatService.result(.failed("secret detail")) == .failed)
        #expect(HeartbeatService.result(.cancelled) == .abandoned)
    }

    @Test func hungSendDoesNotHoldTheScheduleBack() {
        let rig = HeartbeatRig()
        rig.client.cancelFinishes = false
        rig.configure(url, 1)
        let hung = rig.client.sends[0]
        rig.tick()
        #expect(rig.client.sends.count == 2)   // the next Heartbeat goes out on schedule
        #expect(hung.cancelled)
        rig.client.sends[1].finish(.success(200))
        rig.flush()
        #expect(rig.successes.count == 1)
        hung.finish(.timedOut)                 // the client's 30 s limit finally fires
        rig.flush()
        #expect(rig.logs.lines == ["Heartbeat to hc-ping.com failed: timed out"])
        rig.tick()
        #expect(rig.client.sends.count == 3)
    }

    @Test func serviceNeverBlocksItsCaller() {
        // configure, wake and test only enqueue; a busy service queue never holds the caller.
        let rig = HeartbeatRig()
        let gate = DispatchSemaphore(value: 0)
        rig.queue.async { gate.wait() }
        let start = Date()
        rig.service.configure(url: url, generation: 1)
        rig.service.wake()
        rig.service.test { _ in }
        #expect(Date().timeIntervalSince(start) < 0.5)
        gate.signal()
        rig.flush()
        #expect(rig.client.sends.count == 3)
    }

    /// For any interleaving of scheduled and test sends, URL changes and replies, `onSuccess`
    /// fires only for a reply whose generation is the current one when it lands.
    @Test(arguments: 0..<200)
    func property5StaleRepliesNeverCount(seed: Int) {
        var rng = SplitMix(UInt64(seed) &+ 1_000)
        let rig = HeartbeatRig()
        rig.client.cancelFinishes = Bool.random(using: &rng)
        var gen = 0
        var current: String?
        var expected: [Int] = []
        // The generation each send went out under (sends stay alive in `client.sends`, so ids are stable).
        var sentGeneration: [ObjectIdentifier: Int] = [:]
        for _ in 0..<Int.random(in: 1...30, using: &rng) {
            switch Int.random(in: 0..<7, using: &rng) {
            case 0:
                let next = [url, url2, nil].randomElement(using: &rng)!
                if next != current { gen += 1 }
                current = next
                rig.configure(current, gen)
            case 1: rig.wake()
            case 2: rig.tick()
            case 3: _ = rig.test()
            default:
                guard let s = rig.client.pending.randomElement(using: &rng) else { continue }
                let outcome: HeartbeatOutcome = Bool.random(using: &rng) ? .success(200) : .httpStatus(500)
                let sentGen = sentGeneration[ObjectIdentifier(s)]
                if s.finish(outcome), case .success = outcome, sentGen == gen { expected.append(gen) }
                rig.flush()
            }
            for s in rig.client.sends where sentGeneration[ObjectIdentifier(s)] == nil {
                sentGeneration[ObjectIdentifier(s)] = gen
            }
        }
        #expect(rig.successes.map(\.1) == expected)
    }
}

/// A seeded generator so a failing case can be replayed.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
