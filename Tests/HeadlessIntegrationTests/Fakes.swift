import Foundation
import HeadlessCore
import HeadlessSystem
@testable import headlessd

/// In-memory `PowerControlling` that records every call, for Controller and battery guard tests.
final class FakePowerControl: PowerControlling {
    enum Call: Equatable {
        case setSleepDisabled(Bool), holdIdleAssertion(Bool), setAutorestart(Bool)
        case sleepNow, scheduleWake(Date), cancelScheduledWake, declareUserActivity
    }

    var sleepDisabledValue = false
    var assertionHeld = false
    var lid: LidState = .closed
    var autorestartValue: Bool? = false
    var scheduledWake: Date?
    var calls: [Call] = []

    /// Errors to throw from the next matching call; cleared when thrown unless `sticky`.
    var failSetSleepDisabled: Error?
    var failSleepNow: Error?
    var failScheduleWake: Error?
    var sticky = false

    func sleepDisabled() -> Bool { sleepDisabledValue }

    func setSleepDisabled(_ on: Bool) throws {
        calls.append(.setSleepDisabled(on))
        if let e = failSetSleepDisabled { if !sticky { failSetSleepDisabled = nil }; throw e }
        sleepDisabledValue = on
    }

    func holdIdleAssertion(_ on: Bool) {
        calls.append(.holdIdleAssertion(on))
        assertionHeld = on
    }

    func lidState() -> LidState { lid }
    var lidPresenceValue: Presence = .present
    func lidPresence() -> Presence { lidPresenceValue }
    func autorestart() -> Bool? { autorestartValue }

    func setAutorestart(_ on: Bool) throws {
        calls.append(.setAutorestart(on))
        autorestartValue = on
    }

    func sleepNow() throws {
        calls.append(.sleepNow)
        if let e = failSleepNow { if !sticky { failSleepNow = nil }; throw e }
    }

    func scheduleWake(at d: Date) throws {
        calls.append(.scheduleWake(d))
        if let e = failScheduleWake { if !sticky { failScheduleWake = nil }; throw e }
        scheduledWake = d
    }

    func cancelScheduledWake() {
        calls.append(.cancelScheduledWake)
        scheduledWake = nil
    }

    func declareUserActivity() { calls.append(.declareUserActivity) }
}

/// In-memory `PowerSourcing`; `set(_:)` changes the state and fires the observers like a notification.
final class FakePowerSource: PowerSourcing {
    var state: PowerState
    private var handlers: [() -> Void] = []

    init(_ state: PowerState = .mains) { self.state = state }

    func current() -> PowerState { state }
    var batteryPresenceValue: Presence = .present
    func batteryPresence() -> Presence { batteryPresenceValue }
    func observe(_ handler: @escaping () -> Void) { handlers.append(handler) }

    func set(_ s: PowerState) {
        state = s
        handlers.forEach { $0() }
    }
}

/// In-memory `StateStoring`; counts saves and can be told to fail.
final class FakeStore: StateStoring {
    var saved: State?
    var savedLedger: [LedgerEntry] = []
    var owner: UInt32? = 501
    var password: PasswordRecord?
    var passwordSaves = 0
    var failSavePassword: Error?
    var heartbeat: String?
    var heartbeatSaves = 0
    var failSaveHeartbeat: Error?
    /// When set, `loadHeartbeat()` throws it, as for an unreadable `heartbeat.json`.
    var failLoadHeartbeat: Error?
    var stateReset = false
    var failSave: Error?
    var saves = 0

    init(_ s: State? = nil, ledger: [LedgerEntry] = []) {
        saved = s
        savedLedger = ledger
    }

    func load() -> State { saved ?? .initial }
    func save(_ s: State) throws {
        if let e = failSave { throw e }
        saves += 1
        saved = s
    }
    func loadLedger() -> [LedgerEntry] { savedLedger }
    func saveLedger(_ l: [LedgerEntry]) throws {
        if let e = failSave { throw e }
        savedLedger = l
    }
    func ownerUID() -> UInt32? { owner }
    func loadPassword() -> PasswordRecord? { password }
    func savePassword(_ r: PasswordRecord) throws {
        if let e = failSavePassword { throw e }
        passwordSaves += 1
        password = r
    }
    func loadHeartbeat() throws -> String? {
        if let e = failLoadHeartbeat { throw e }
        return heartbeat
    }
    func saveHeartbeat(_ url: String?) throws {
        if let e = failSaveHeartbeat { throw e }
        heartbeatSaves += 1
        heartbeat = url
    }
}

/// Records every pushed `Desired`.
final class FakeAgent: AgentPushing {
    var pushes: [Desired] = []
    var agentConnected = true
    func push(_ d: Desired) { pushes.append(d) }
}

final class FakeStats: SystemStatsProviding {
    var value: SystemSample
    init(_ v: SystemSample) { value = v }
    func sample() -> SystemSample { value }
}

/// In-memory `ProcessReading`. Set `failProcesses` or `failPorts` to make a list fail;
/// a process number missing from `socketsByPid` reads as "cannot be read".
final class FakeProcessReader: ProcessReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _procs: [RawProcess]
    private var _sockets: [Int32: [RawSocket]]
    private var _ports: Set<PortKey>
    private var _failProcesses: Error?
    private var _failPorts: Error?
    private var _processReads = 0

    init(_ procs: [RawProcess] = [], sockets: [Int32: [RawSocket]] = [:], ports: Set<PortKey> = []) {
        _procs = procs
        _sockets = sockets
        _ports = ports
    }

    private func locked<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }

    var procs: [RawProcess] { get { locked { _procs } } set { locked { _procs = newValue } } }
    var socketsByPid: [Int32: [RawSocket]] { get { locked { _sockets } } set { locked { _sockets = newValue } } }
    var ports: Set<PortKey> { get { locked { _ports } } set { locked { _ports = newValue } } }
    var failProcesses: Error? { get { locked { _failProcesses } } set { locked { _failProcesses = newValue } } }
    var failPorts: Error? { get { locked { _failPorts } } set { locked { _failPorts = newValue } } }
    /// How many times `processes()` was called.
    var processReads: Int { locked { _processReads } }

    func processes() throws -> [RawProcess] {
        try locked {
            _processReads += 1
            if let e = _failProcesses { throw e }
            return _procs
        }
    }
    func sockets(of pid: Int32) -> [RawSocket]? { locked { _sockets[pid] } }
    func openPorts() throws -> Set<PortKey> {
        try locked {
            if let e = _failPorts { throw e }
            return _ports
        }
    }
}

/// In-memory `LaunchdCataloging`; records the users each call asked for.
final class FakeLaunchdCatalog: LaunchdCataloging, @unchecked Sendable {
    private let lock = NSLock()
    private var _labels: [Int32: String]
    private var _asked: [Set<UInt32>] = []

    init(_ labels: [Int32: String] = [:]) { _labels = labels }

    var labelsByPid: [Int32: String] {
        get { lock.lock(); defer { lock.unlock() }; return _labels }
        set { lock.lock(); _labels = newValue; lock.unlock() }
    }
    var asked: [Set<UInt32>] { lock.lock(); defer { lock.unlock() }; return _asked }

    func labels(forUsers uids: Set<UInt32>) -> [Int32: String] {
        lock.lock()
        defer { lock.unlock() }
        _asked.append(uids)
        return _labels
    }
}

/// A settable clock shared with the sampler's queue.
final class SharedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date = Date(timeIntervalSince1970: 1_800_000_000)) { self.t = t }
    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return t }
        set { lock.lock(); t = newValue; lock.unlock() }
    }
    func advance(_ s: TimeInterval) { now = now.addingTimeInterval(s) }
}

/// In-memory `TailscaleControlling`. `openServe` and `closeServe` move `facts.serve` like the real CLI;
/// set `failOpen`, `failClose` or `failFacts` to make a call fail (e.g. `TailscaleError.timedOut`).
final class FakeTailscale: TailscaleControlling, @unchecked Sendable {
    enum Call: Equatable { case facts, openServe(UInt16), closeServe }

    private let lock = NSLock()
    private var _facts: TailscaleFacts
    private var _calls: [Call] = []
    private var _failOpen: Error?
    private var _failClose: Error?
    private var _failFacts: String?

    init(_ facts: TailscaleFacts = TailscaleFacts(installed: true, backend: .running,
                                                  dnsName: "mac.example.ts.net", serve: .absent)) {
        _facts = facts
    }

    private func locked<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }

    var state: TailscaleFacts { get { locked { _facts } } set { locked { _facts = newValue } } }
    var calls: [Call] { locked { _calls } }
    var failOpen: Error? { get { locked { _failOpen } } set { locked { _failOpen = newValue } } }
    var failClose: Error? { get { locked { _failClose } } set { locked { _failClose = newValue } } }
    /// When set, `facts()` returns only `installed` and this as `readFailure`, as when both reads fail.
    var failFacts: String? { get { locked { _failFacts } } set { locked { _failFacts = newValue } } }
    /// Called at the start of every `facts()`, outside the lock; tests use it to hold a run.
    var onFacts: (@Sendable () -> Void)? {
        get { locked { _onFacts } } set { locked { _onFacts = newValue } }
    }
    private var _onFacts: (@Sendable () -> Void)?

    func facts() -> TailscaleFacts {
        locked { _onFacts }?()
        return locked {
            _calls.append(.facts)
            if let f = _failFacts {
                return TailscaleFacts(installed: _facts.installed, backend: nil, dnsName: nil, serve: nil, readFailure: f)
            }
            return _facts
        }
    }

    func openServe(toLocalPort port: UInt16) throws {
        try locked {
            _calls.append(.openServe(port))
            if let e = _failOpen { throw e }
            _facts.serve = .ours
        }
    }

    func closeServe() throws {
        try locked {
            _calls.append(.closeServe)
            if let e = _failClose { throw e }
            _facts.serve = .absent
        }
    }
}

/// In-memory `PacketFiltering` that records every loaded rule set and enable call.
final class FakePacketFilter: PacketFiltering, @unchecked Sendable {
    private let lock = NSLock()
    private var _loaded: [String] = []
    private var _enables = 0
    private var _enabled = true
    private var _failLoad: Error?
    private var _failEnable: Error?

    private func locked<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }

    /// Every rule set passed to `load`, in order.
    var loaded: [String] { locked { _loaded } }
    /// The anchor's current rules (the last load), or nil before any load.
    var rules: String? { locked { _loaded.last } }
    var enables: Int { locked { _enables } }
    /// pf's on/off state; `pfctl -d` in a test sets it to false.
    var enabled: Bool { get { locked { _enabled } } set { locked { _enabled = newValue } } }
    var failLoad: Error? { get { locked { _failLoad } } set { locked { _failLoad = newValue } } }
    var failEnable: Error? { get { locked { _failEnable } } set { locked { _failEnable = newValue } } }

    func load(_ rules: String) throws {
        try locked {
            if let e = _failLoad { throw e }
            _loaded.append(rules)
        }
    }

    func isEnabled() throws -> Bool { locked { _enabled } }

    func enable() throws {
        try locked {
            _enables += 1
            if let e = _failEnable { throw e }
            _enabled = true
        }
    }
}

/// A `HeartbeatSending` whose sends stay pending until the test finishes them.
final class FakeHeartbeatClient: HeartbeatSending, @unchecked Sendable {
    final class Send: HeartbeatCancel, @unchecked Sendable {
        let url: String
        let timeout: TimeInterval
        private let lock = NSLock()
        private var _finished = false
        private(set) var cancelCount = 0
        private let done: @Sendable (HeartbeatOutcome) -> Void
        /// False models a reply that races the cancel: the send stays pending and can still answer.
        let cancelFinishes: Bool
        init(url: String, timeout: TimeInterval, cancelFinishes: Bool,
             done: @escaping @Sendable (HeartbeatOutcome) -> Void) {
            self.url = url
            self.timeout = timeout
            self.cancelFinishes = cancelFinishes
            self.done = done
        }
        var finished: Bool { lock.withLock { _finished } }
        var cancelled: Bool { lock.withLock { cancelCount > 0 } }
        /// Reports `o` unless the send already finished; true when it was reported.
        @discardableResult func finish(_ o: HeartbeatOutcome) -> Bool {
            let first = lock.withLock { () -> Bool in
                defer { _finished = true }
                return !_finished
            }
            if first { done(o) }
            return first
        }
        func cancel() {
            lock.withLock { cancelCount += 1 }
            if cancelFinishes { finish(.cancelled) }
        }
    }

    private let lock = NSLock()
    private var _sends: [Send] = []
    /// When set, every send finishes at once with it.
    var autoReply: HeartbeatOutcome?
    /// False: `cancel()` is recorded but the send can still reply later (see `Send.cancelFinishes`).
    var cancelFinishes = true
    /// Called after each send is recorded, with the number of sends so far.
    var onSend: ((Int) -> Void)?

    var sends: [Send] { lock.withLock { _sends } }
    var pending: [Send] { sends.filter { !$0.finished } }

    func send(_ url: String, timeout: TimeInterval,
              done: @escaping @Sendable (HeartbeatOutcome) -> Void) -> HeartbeatCancel {
        let s = Send(url: url, timeout: timeout, cancelFinishes: lock.withLock { cancelFinishes }, done: done)
        let (auto, count) = lock.withLock { () -> (HeartbeatOutcome?, Int) in
            _sends.append(s)
            return (autoReply, _sends.count)
        }
        onSend?(count)
        if let auto { s.finish(auto) }
        return s
    }
}
