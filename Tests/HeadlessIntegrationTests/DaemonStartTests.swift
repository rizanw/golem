import Foundation
import Testing
import HeadlessCore
import HeadlessSystem
@testable import headlessd

final class FakeWake: WakeNotifying {
    private var handler: (() -> Void)?
    private var queue: DispatchQueue?
    func observeWake(on queue: DispatchQueue, _ handler: @escaping () -> Void) {
        self.queue = queue
        self.handler = handler
    }
    func fire() { queue?.sync { handler?() } }
}

private final class DaemonRig {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daemon-\(UUID().uuidString)")
    let sock = "/tmp/hm-\(UUID().uuidString.prefix(8)).sock"
    let queue = DispatchQueue(label: "test.daemon")
    let power = FakePowerControl()
    let source: FakePowerSource
    let wake = FakeWake()
    let tailscale = FakeTailscale()
    let filter = FakePacketFilter()
    let store: StateStore
    let hbQueue = DispatchQueue(label: "test.daemon.heartbeat")
    let hbClient = FakeHeartbeatClient()
    let hbTimer = FakeHeartbeatTimer()
    var daemon: Daemon!

    init(seed: State?, ledger: [LedgerEntry] = [], power ps: PowerState = .mains, sleepDisabled: Bool = false,
         tick: TimeInterval = 30, heartbeat: String? = nil) throws {
        source = FakePowerSource(ps)
        store = StateStore(directory: dir)
        if let seed { try store.save(seed) }
        if !ledger.isEmpty { try store.saveLedger(ledger) }
        try store.saveOwner(uid: getuid())
        if let heartbeat { try store.saveHeartbeat(heartbeat) }
        power.sleepDisabledValue = sleepDisabled
        power.lid = .closed
        daemon = Daemon(store: StateStore(directory: dir), power: power, source: source, wake: wake,
                        socketPath: sock, queue: queue, tickInterval: tick,
                        tailscale: tailscale, filter: filter,
                        heartbeatClient: hbClient, heartbeatQueue: hbQueue, heartbeatTimer: hbTimer, log: { _ in })
        try queue.sync { try daemon.start() }
    }

    /// Lets every hop between the Controller and Heartbeat queues land.
    func settle() {
        for _ in 0..<3 {
            hbQueue.sync {}
            queue.sync {}
        }
    }
    func send(_ r: Request) throws -> Response { try IPCClient(path: sock).send(r) }

    deinit { queue.sync { daemon.stop() } }
}

@Suite("headlessd start-up and wiring", .serialized)
struct DaemonStartTests {
    @Test func seededModeOnIsReappliedAtStart() throws {
        var seed = State.initial
        seed.headlessMode = true
        seed.lowBatteryThreshold = 30
        seed.protections[.mic] = false
        seed.guardRecord = GuardRecord(at: Date(timeIntervalSince1970: 1_700_000_000), batteryPercent: 9)
        let r = try DaemonRig(seed: seed)
        #expect(r.power.sleepDisabledValue)
        #expect(r.power.assertionHeld)
        #expect(r.power.autorestartValue == true)
        #expect(r.store.loadLedger().first == LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1"))

        let status = try IPCClient(path: r.sock).send(.status)
        guard case .ok(let s) = status else { Issue.record("\(status)"); return }
        #expect(s.headlessMode && s.lowBatteryThreshold == 30)
        #expect(s.protections[.mic]?.enabled == false)
        #expect(s.lastGuardSleep?.batteryPercent == 9)
        #expect(s.stateReset == false)
        #expect(try IPCClient(path: r.sock).subscribe() == .desired(Desired(active: [.display, .input], snapshots: [:])))
    }

    @Test func restartKeepsTheOriginalLedgerValue() throws {
        var seed = State.initial
        seed.headlessMode = true
        let ledger = [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1"),
                      LedgerEntry(setting: "autorestart", before: "0", applied: "1")]
        let r = try DaemonRig(seed: seed, ledger: ledger, sleepDisabled: true)
        #expect(r.store.loadLedger() == ledger)
    }

    @Test func seededModeOffTouchesNothing() throws {
        let r = try DaemonRig(seed: nil)
        #expect(r.power.calls.isEmpty)
        #expect(r.store.loadLedger().isEmpty)
    }

    @Test func startOnLowBatteryRunsTheGuard() throws {
        var seed = State.initial
        seed.headlessMode = true
        let r = try DaemonRig(seed: seed, power: .battery(percent: 10))
        #expect(r.power.calls.contains(.sleepNow))
        #expect(r.store.load().guardRecord?.batteryPercent == 10)
    }

    @Test func corruptStateIsReportedAfterStart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daemon-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"schemaVersion\":".utf8).write(to: dir.appendingPathComponent("state.json"))
        let store = StateStore(directory: dir)
        try store.saveOwner(uid: getuid())
        let q = DispatchQueue(label: "t")
        let sock = "/tmp/hm-\(UUID().uuidString.prefix(8)).sock"
        let d = Daemon(store: store, power: FakePowerControl(), source: FakePowerSource(), wake: FakeWake(),
                       socketPath: sock, queue: q,
                       tailscale: FakeTailscale(), filter: FakePacketFilter(), log: { _ in })
        try q.sync { try d.start() }
        defer { q.sync { d.stop() } }
        guard case .ok(let s) = try IPCClient(path: sock).send(.status) else { Issue.record(); return }
        #expect(s.stateReset)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("state.json.corrupt").path))
    }

    @Test func notificationsAndTickReachTheController() async throws {
        var seed = State.initial
        seed.headlessMode = true
        let r = try DaemonRig(seed: seed, power: .battery(percent: 50), tick: 0.05)
        // Power-source notification.
        r.source.set(.battery(percent: 10))
        r.queue.sync {}
        #expect(r.power.calls.contains(.sleepNow))
        // Wake on mains: full wake.
        r.source.state = .mains
        r.wake.fire()
        #expect(r.power.calls.contains(.declareUserActivity))
        #expect(r.power.sleepDisabledValue)
        // Tick corrects drift.
        r.queue.sync { r.power.sleepDisabledValue = false }
        try await Task.sleep(for: .milliseconds(300))
        #expect(r.queue.sync { r.power.sleepDisabledValue })
    }

    // MARK: Heartbeat wiring

    private let hbURL = "https://hc-ping.com/abc-123"

    @Test func startSendsAtOnceWithTheLoadedURL() throws {
        let r = try DaemonRig(seed: nil, heartbeat: hbURL)
        r.settle()
        #expect(r.hbClient.sends.map(\.url) == [hbURL])
        #expect(r.hbClient.sends.first?.timeout == 30)
        #expect(r.hbTimer.every == 300)
    }

    @Test func startWithNoURLSendsNothing() throws {
        let r = try DaemonRig(seed: nil)
        r.settle()
        #expect(r.hbClient.sends.isEmpty)
        #expect(!r.hbTimer.running)
    }

    @Test func setOverIPCConfiguresTheServiceAndASuccessReachesTheStatus() throws {
        let r = try DaemonRig(seed: nil)
        guard case .ok(let s) = try r.send(.setHeartbeatURL(hbURL)) else { Issue.record("set failed"); return }
        #expect(s.heartbeat == HeartbeatStatus(on: true, host: "hc-ping.com", lastSuccessAt: nil))
        r.settle()
        #expect(r.hbClient.sends.map(\.url) == [hbURL])
        r.hbClient.sends[0].finish(.success(200))
        r.settle()
        guard case .ok(let s2) = try r.send(.status) else { Issue.record("status failed"); return }
        #expect(s2.heartbeat.lastSuccessAt != nil)
        #expect(try r.send(.heartbeatSettings) == .heartbeatSettings(url: hbURL))
        _ = try r.send(.setHeartbeatURL(nil))
        r.settle()
        #expect(!r.hbTimer.running)
        #expect(r.queue.sync { r.daemon.controller.heartbeatLastSuccess } == nil)
    }

    @Test func wakeSendsAHeartbeatNextToTheControllerWake() throws {
        var seed = State.initial
        seed.headlessMode = true
        let r = try DaemonRig(seed: seed, heartbeat: hbURL)
        r.settle()
        r.wake.fire()
        r.settle()
        #expect(r.hbClient.sends.count == 2)
        #expect(r.power.calls.contains(.declareUserActivity))
    }

    @Test func testOverIPCWithNoURLIsRefusedAtOnce() throws {
        let r = try DaemonRig(seed: nil)
        #expect(try r.send(.testHeartbeat) == .error(.command(.heartbeatOff)))
        #expect(r.hbClient.sends.isEmpty)
    }

    @Test func statusIsAnsweredWhileATestIsPendingAndTheTestSuccessCounts() throws {
        let r = try DaemonRig(seed: nil, heartbeat: hbURL)
        r.settle()
        r.hbClient.sends[0].finish(.httpStatus(500))
        r.settle()
        final class Box: @unchecked Sendable { var reply: Response? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let sock = r.sock
        Thread.detachNewThread {
            box.reply = try? IPCClient(path: sock).send(.testHeartbeat)
            done.signal()
        }
        // Wait for the test send to reach the client.
        let deadline = Date().addingTimeInterval(5)
        while r.hbClient.sends.count < 2, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        try #require(r.hbClient.sends.count == 2)
        // The Controller is not blocked by the pending test.
        guard case .ok(let s) = try r.send(.status) else { Issue.record("status failed"); return }
        #expect(s.heartbeat.lastSuccessAt == nil)
        #expect(box.reply == nil)

        r.hbClient.sends[1].finish(.success(204))
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(box.reply == .heartbeatTest(.success(status: 204)))
        r.settle()
        guard case .ok(let s2) = try r.send(.status) else { Issue.record("status failed"); return }
        #expect(s2.heartbeat.lastSuccessAt != nil)
    }

    @Test func changeWhileATestIsPendingRepliesAbandoned() throws {
        let r = try DaemonRig(seed: nil, heartbeat: hbURL)
        r.settle()
        final class Box: @unchecked Sendable { var reply: Response? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let sock = r.sock
        Thread.detachNewThread {
            box.reply = try? IPCClient(path: sock).send(.testHeartbeat)
            done.signal()
        }
        let deadline = Date().addingTimeInterval(5)
        while r.hbClient.sends.count < 2, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        try #require(r.hbClient.sends.count == 2)
        _ = try r.send(.setHeartbeatURL("http://kuma.lan/api/push/X"))
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(box.reply == .heartbeatTest(.abandoned))
    }
}
