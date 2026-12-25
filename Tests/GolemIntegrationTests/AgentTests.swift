import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd
@testable import golem_agent

/// One ordered log shared by the fake drivers and the fake daemon link.
private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
    func clear() { lock.withLock { items.removeAll() } }
}

private final class FakeDriver: ProtectionDriver, @unchecked Sendable {
    let p: Protection
    let log: EventLog
    var value: Snapshot?
    var failEngage: String?
    var restoredWith: [Snapshot?] = []
    init(_ p: Protection, _ log: EventLog, value: Snapshot?) {
        self.p = p
        self.log = log
        self.value = value
    }
    struct Fail: Error, CustomStringConvertible { let description: String }
    func capture() -> Snapshot? { log.add("capture \(p.rawValue)"); return value }
    func engage() throws {
        log.add("engage \(p.rawValue)")
        if let f = failEngage { throw Fail(description: f) }
    }
    func restore(_ s: Snapshot?) {
        log.add("restore \(p.rawValue)")
        restoredWith.append(s)
    }
}

private final class FakeLink: DaemonLink {
    let log: EventLog
    var sent: [Request] = []
    init(_ log: EventLog) { self.log = log }
    func send(_ r: Request) throws -> Response {
        sent.append(r)
        switch r {
        case .snapshot(let p, let s): log.add("snapshot \(p.rawValue) \(s == nil ? "nil" : "set")")
        case .agentState: log.add("state")
        default: break
        }
        return .ok(StatusReport.sample)
    }
    var lastStates: [Protection: AppliedState]? {
        for r in sent.reversed() { if case .agentState(let s) = r { return s } }
        return nil
    }
}

private extension StatusReport {
    static let sample: StatusReport = {
        let c = Controller(store: FakeStore(), power: FakePowerControl(), source: FakePowerSource(), log: { _ in })
        return c.statusReport()
    }()
}

private let display07 = Snapshot.display(brightness: 0.7)
private let mic = Snapshot.mic(muted: false, volume: 0.5)
private let all: Set<Protection> = [.display, .input, .mic]

private struct AgentRig {
    let log = EventLog()
    let drivers: [Protection: FakeDriver]
    let link: FakeLink
    let r: Reconciler
    init() {
        drivers = [.display: FakeDriver(.display, log, value: display07),
                   .input: FakeDriver(.input, log, value: nil),
                   .mic: FakeDriver(.mic, log, value: mic)]
        link = FakeLink(log)
        r = Reconciler(drivers: drivers)
    }
}

@Suite("Agent reconciler")
struct ReconcilerTests {
    @Test func snapshotIsSentBeforeEngageAndStateAfter() throws {
        let a = AgentRig()
        try a.r.apply(Desired(active: [.display], snapshots: [:]), link: a.link)
        #expect(a.log.all == ["capture display", "snapshot display set", "engage display", "state"])
        #expect(a.link.lastStates == [.display: .applied(reason: nil)])
        #expect(a.r.engaged == [.display])
    }

    @Test func modeOffRestoresAllThreeAndClearsSnapshots() throws {
        let a = AgentRig()
        try a.r.apply(Desired(active: all, snapshots: [:]), link: a.link)
        a.log.clear()
        // Daemon now holds display and mic snapshots.
        try a.r.apply(Desired(active: [], snapshots: [.display: display07, .mic: mic]), link: a.link)
        #expect(a.log.all == ["restore display", "snapshot display nil", "state",
                              "restore input", "state",
                              "restore mic", "snapshot mic nil", "state"])
        #expect(a.drivers[.display]!.restoredWith == [display07])
        #expect(a.drivers[.mic]!.restoredWith == [mic])
        #expect(a.r.engaged.isEmpty)
        #expect(a.link.lastStates == [:])
    }

    @Test func disablingOneRestoresOnlyItsDevice() throws {
        let a = AgentRig()
        try a.r.apply(Desired(active: all, snapshots: [:]), link: a.link)
        a.log.clear()
        try a.r.apply(Desired(active: [.display, .input], snapshots: [.display: display07, .mic: mic]), link: a.link)
        #expect(a.log.all == ["restore mic", "snapshot mic nil", "state"])
        #expect(a.r.engaged == [.display, .input])
    }

    @Test func storedSnapshotIsNotCapturedAgain() throws {
        let a = AgentRig()
        try a.r.apply(Desired(active: [.display], snapshots: [.display: display07]), link: a.link)
        #expect(a.log.all == ["engage display", "state"])
    }

    @Test func freshAgentRestoresLeftoverSnapshot() throws {
        // Mode went off while no agent was connected: the device is still protected.
        let a = AgentRig()
        try a.r.apply(Desired(active: [], snapshots: [.display: display07]), link: a.link)
        #expect(a.log.all == ["restore display", "snapshot display nil", "state"])
        #expect(a.drivers[.display]!.restoredWith == [display07])
    }

    @Test func staleDesiredDoesNotRestoreTwice() throws {
        let a = AgentRig()
        try a.r.apply(Desired(active: [.display], snapshots: [:]), link: a.link)
        try a.r.apply(Desired(active: [], snapshots: [.display: display07]), link: a.link)
        a.log.clear()
        // Pushed before the daemon processed the clear.
        try a.r.apply(Desired(active: [], snapshots: [.display: display07]), link: a.link)
        try a.r.apply(Desired(active: [], snapshots: [:]), link: a.link)
        #expect(a.log.all.isEmpty)
    }

    @Test func engageFailureIsReportedAndRetried() throws {
        let a = AgentRig()
        a.drivers[.mic]!.failEngage = "no built-in microphone"
        try a.r.apply(Desired(active: [.mic], snapshots: [:]), link: a.link)
        #expect(a.link.lastStates == [.mic: .notApplied(reason: "no built-in microphone")])
        #expect(a.r.engaged.isEmpty)
        a.drivers[.mic]!.failEngage = nil
        a.log.clear()
        try a.r.apply(Desired(active: [.mic], snapshots: [.mic: mic]), link: a.link)
        #expect(a.log.all == ["engage mic", "state"])
        #expect(a.link.lastStates == [.mic: .applied(reason: nil)])
    }

    @Test func reapplyEngagesAgainWithoutCapture() throws {
        let a = AgentRig()
        try a.r.apply(Desired(active: [.display], snapshots: [:]), link: a.link)
        try a.r.apply(Desired(active: [.display], snapshots: [.display: display07]), link: a.link)
        a.log.clear()
        try a.r.reapply(link: a.link)
        #expect(a.log.all == ["engage display", "state"])
    }
}

@Suite("Daemon snapshot handling")
struct DaemonSnapshotTests {
    @Test func snapshotIsPersistedAndPushed() {
        let store = FakeStore()
        let agent = FakeAgent()
        let c = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(), agent: agent, log: { _ in })
        _ = c.handle(.command(.setMode(true), confirm: false), peer: .root)
        _ = c.handle(.snapshot(.display, display07), peer: PeerIdentity(uid: 501))
        #expect(store.saved?.deviceSnapshots == [.display: display07])
        #expect(agent.pushes.last == Desired(active: all, snapshots: [.display: display07]))

        _ = c.handle(.command(.setMode(false), confirm: true), peer: .root)
        // Mode off keeps the snapshot so the agent can restore from it.
        #expect(agent.pushes.last == Desired(active: [], snapshots: [.display: display07]))
        _ = c.handle(.snapshot(.display, nil), peer: PeerIdentity(uid: 501))
        #expect(store.saved?.deviceSnapshots == [:])
        #expect(agent.pushes.last == Desired(active: [], snapshots: [:]))
    }
}

/// Thread-safe drivers for the socket test, whose reconciler runs on the agent's queue.
private final class LockedDriver: ProtectionDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var _engaged = false
    var engaged: Bool { lock.withLock { _engaged } }
    func capture() -> Snapshot? { .display(brightness: 0.4) }
    func engage() throws { lock.withLock { _engaged = true } }
    func restore(_ s: Snapshot?) { lock.withLock { _engaged = false } }
}

private func waitUntil(_ timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if cond() { return true }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return cond()
}

@Suite("Agent over the socket", .serialized)
struct AgentSocketTests {
    @Test func engagesRestoresAndReconnects() throws {
        let path = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
        let queue = DispatchQueue(label: "test.daemon")
        let store = FakeStore()
        store.owner = getuid()
        let power = FakePowerControl()
        power.lid = .open
        func makeServer() throws -> IPCServer {
            let server = IPCServer(path: path, queue: queue, log: { _ in })
            let c = Controller(store: store, power: power, source: FakePowerSource(.mains), agent: server, log: { _ in })
            server.controller = c
            try queue.sync { try server.start() }
            return server
        }
        var server = try makeServer()

        let display = LockedDriver()
        let agent = Agent(path: path, retryInterval: 0.1,
                          drivers: [.display: display],
                          info: { AgentInfo(uid: getuid(), inputMonitoringGranted: false) }, log: { _ in })
        agent.start()
        defer { agent.stop(); queue.sync { server.stop() } }
        #expect(waitUntil { queue.sync { server.agentConnected } })

        let on = queue.sync { server.controller!.handle(.command(.setMode(true), confirm: false), peer: .root) }
        guard case .ok = on else { Issue.record("mode on failed: \(on)"); return }
        #expect(waitUntil { display.engaged })
        #expect(waitUntil { queue.sync { store.saved?.deviceSnapshots[.display] } == .display(brightness: 0.4) })
        #expect(waitUntil {
            queue.sync { server.controller!.statusReport().protections[.display]?.applied } == true
        })

        // Daemon restart: the agent reconnects by itself and status is reported again.
        queue.sync { server.stop() }
        server = try makeServer()
        #expect(waitUntil { queue.sync { server.agentConnected } })
        #expect(waitUntil {
            queue.sync { server.controller!.statusReport().protections[.display]?.applied } == true
        })

        _ = queue.sync { server.controller!.handle(.command(.setMode(false), confirm: true), peer: .root) }
        #expect(waitUntil { !display.engaged })
        #expect(waitUntil { queue.sync { store.saved?.deviceSnapshots } == [:] })
    }

    @Test func permissionChangeIsReportedWithoutReconnecting() throws {
        let path = "/tmp/golem-\(UUID().uuidString.prefix(8)).sock"
        let queue = DispatchQueue(label: "test.daemon")
        let store = FakeStore()
        store.owner = getuid()
        let power = FakePowerControl()
        power.lid = .open
        let server = IPCServer(path: path, queue: queue, log: { _ in })
        let controller = Controller(store: store, power: power, source: FakePowerSource(.mains), agent: server, log: { _ in })
        server.controller = controller
        try queue.sync { try server.start() }

        let granted = Flag()
        let agent = Agent(path: path, retryInterval: 0.1, drivers: [.input: PermissionDriver(granted)],
                          info: { AgentInfo(uid: getuid(), inputMonitoringGranted: granted.value) },
                          access: { granted.value }, accessInterval: 0.05, log: { _ in })
        agent.start()
        defer { agent.stop(); queue.sync { server.stop() } }

        func reported() -> Bool? {
            guard case .readiness(let info, _) = queue.sync(execute: { controller.handle(.readiness, peer: .root) })
            else { return nil }
            return info?.inputMonitoringGranted
        }
        func inputApplied() -> Bool? { queue.sync { controller.statusReport().protections[.input]?.applied } }

        #expect(waitUntil { reported() == false })
        _ = queue.sync { controller.handle(.command(.setMode(true), confirm: false), peer: .root) }
        #expect(waitUntil { queue.sync { controller.statusReport().protections[.input]?.reason } == "permission missing, run golem check" })

        // Granting it is reported, and the input protection is applied without a wake or lid change.
        granted.value = true
        #expect(waitUntil { reported() == true })
        #expect(waitUntil { inputApplied() == true })

        granted.value = false
        #expect(waitUntil { reported() == false })
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var value: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}

/// Engages only while the permission flag is on.
private final class PermissionDriver: ProtectionDriver {
    let granted: Flag
    init(_ granted: Flag) { self.granted = granted }
    func capture() -> Snapshot? { nil }
    func engage() throws { guard granted.value else { throw InputError.permissionMissing } }
    func restore(_ s: Snapshot?) {}
}

private final class FakeBacklight: Backlight {
    var value: Float? = 0.7
    var lid: LidState = .open
    var sets: [Float] = []
    func brightness() -> Float? { value }
    func setBrightness(_ v: Float) -> Bool {
        guard value != nil else { return false }
        sets.append(v)
        value = v
        return true
    }
    func lidState() -> LidState { lid }
}

private final class FakeTouchBar: TouchBarPower {
    var on: Bool?
    var works = true
    init(_ on: Bool?) { self.on = on }
    func isOn() -> Bool? { on }
    func setOn(_ v: Bool) -> Bool {
        guard works, on != nil else { return false }
        on = v
        return true
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func hit() { lock.withLock { n += 1 } }
    var count: Int { lock.withLock { n } }
}

@Suite("Display protection")
struct DisplayProtectionTests {
    @Test func touchBarGoesDarkWithTheScreenAndComesBack() throws {
        let b = FakeBacklight()
        let t = FakeTouchBar(true)
        let d = DisplayProtection(backlight: b, touchBar: t, pollInterval: nil)
        let calls = Counter()
        d.observeChanges { calls.hit() }
        try d.engage()
        #expect(t.on == false)
        d.poll()
        #expect(calls.count == 0)
        t.on = true  // lit again by macOS, while the screen stays dark
        d.poll()
        #expect(calls.count == 1)
        try d.engage()
        #expect(t.on == false)
        d.restore(.display(brightness: 0.7))
        #expect(t.on == true)
        #expect(b.value == 0.7)
    }

    /// The switch outlives the agent, so a new one must light the bar from the stored snapshot.
    @Test func newAgentLightsATouchBarLeftOff() {
        let t = FakeTouchBar(false)
        DisplayProtection(backlight: FakeBacklight(), touchBar: t, pollInterval: nil).restore(.display(brightness: 0.7))
        #expect(t.on == true)
    }

    @Test func touchBarThatStaysOnIsReportedOnceAndNotRetriedByThePoll() {
        let b = FakeBacklight()
        let t = FakeTouchBar(true)
        t.works = false
        let d = DisplayProtection(backlight: b, touchBar: t, pollInterval: nil)
        let calls = Counter()
        d.observeChanges { calls.hit() }
        #expect(throws: NothingToEngage("Touch Bar could not be turned off")) { try d.engage() }
        #expect(b.value == 0)
        d.poll()
        #expect(calls.count == 0)
    }

    @Test func macWithoutATouchBarIsUnaffected() throws {
        let t = FakeTouchBar(nil)
        let d = DisplayProtection(backlight: FakeBacklight(), touchBar: t, pollInterval: nil)
        try d.engage()
        d.restore(nil)
        #expect(t.on == nil)
    }

    @Test func capturesEngagesAndRestores() throws {
        let b = FakeBacklight()
        let d = DisplayProtection(backlight: b, pollInterval: nil)
        #expect(d.capture() == .display(brightness: 0.7))
        try d.engage()
        #expect(b.value == 0)
        d.restore(.display(brightness: 0.7))
        #expect(b.value == 0.7)
    }

    @Test func noBuiltInDisplayIsAppliedWithReason() {
        let b = FakeBacklight()
        b.value = nil
        b.lid = .none
        let d = DisplayProtection(backlight: b, pollInterval: nil)
        #expect(d.capture() == nil)
        #expect(throws: NothingToEngage.noBuiltInDevice) { try d.engage() }
    }

    @Test func brightnessChangedByAnotherProgramIsReported() throws {
        let b = FakeBacklight()
        let d = DisplayProtection(backlight: b, pollInterval: nil)
        let hits = Counter()
        d.observeChanges { hits.hit() }
        _ = d.capture()
        try d.engage()
        d.poll()
        #expect(hits.count == 0)
        b.value = 0.5
        d.poll()
        #expect(hits.count == 1)
    }

    @Test func lidClosedAtEngageCapturesOnLidOpen() throws {
        // Mode turned on over SSH with the lid closed: nothing can be read yet.
        let b = FakeBacklight()
        b.value = nil
        b.lid = .closed
        let d = DisplayProtection(backlight: b, pollInterval: nil)
        let hits = Counter()
        d.observeChanges { hits.hit() }
        #expect(d.capture() == nil)
        #expect(throws: NothingToEngage.self) { try d.engage() }
        // Lid opens at the old brightness: reported, captured before engaging, then darkened.
        b.lid = .open
        b.value = 0.6
        d.poll()
        #expect(hits.count == 1)
        #expect(d.capture() == .display(brightness: 0.6))
        try d.engage()
        #expect(b.value == 0)
    }

    @Test func restoreWithLidClosedWaitsForThePanel() throws {
        let b = FakeBacklight()
        let d = DisplayProtection(backlight: b, pollInterval: nil)
        _ = d.capture()
        try d.engage()
        b.value = nil
        b.lid = .closed
        d.restore(.display(brightness: 0.7))
        #expect(b.sets == [0])
        b.value = 0
        b.lid = .open
        d.poll()
        #expect(b.value == 0.7)
    }
}

@Suite("Reconciler late capture")
struct LateCaptureTests {
    @Test func displayCapturedOnceReadableAndSentToDaemon() throws {
        let log = EventLog()
        let b = FakeBacklight()
        b.value = nil
        b.lid = .closed
        let d = DisplayProtection(backlight: b, pollInterval: nil)
        let link = FakeLink(log)
        let r = Reconciler(drivers: [.display: d])
        try r.apply(Desired(active: [.display], snapshots: [:]), link: link)
        #expect(link.lastStates == [.display: .applied(reason: "lid closed, built-in display off")])
        #expect(!link.sent.contains { if case .snapshot(_, .some) = $0 { true } else { false } })

        b.lid = .open
        b.value = 0.6
        try r.reapply(only: [.display], link: link)
        #expect(link.sent.contains(.snapshot(.display, .display(brightness: 0.6))))
        #expect(b.value == 0)
        #expect(link.lastStates == [.display: .applied(reason: nil)])
    }
}

private final class FakeSeizer: InputSeizing {
    var granted = true
    var devices = 2
    var failWith: InputError?
    var refused: Set<String> = []
    var heldKinds: Set<String> = []
    var held = 0
    func permitted() -> Bool { granted }
    func seize() throws -> SeizeResult {
        if let e = failWith { throw e }
        held = devices
        return SeizeResult(held: held, refused: refused, heldKinds: heldKinds)
    }
    func release() { held = 0 }
}

private final class FakeKeyboard: KeyboardMapping {
    var keys: [KeyMapping]?
    var writable = true
    var waits = 0
    init(_ keys: [KeyMapping]?) { self.keys = keys }
    func read() -> [KeyMapping]? { keys }
    func write(_ mapping: [KeyMapping]) -> Bool {
        if writable { keys = mapping }
        return writable
    }
    func waitForKeysUp() { waits += 1 }
}

@Suite("Input protection")
struct InputProtectionTests {
    @Test func onlyBuiltInKeyboardsAndPointersMatch() {
        let gd = kHIDPage_GenericDesktop
        #expect(isBuiltInInput(builtIn: true, usagePage: gd, usage: kHIDUsage_GD_Keyboard))
        #expect(isBuiltInInput(builtIn: true, usagePage: gd, usage: kHIDUsage_GD_Mouse))
        #expect(isBuiltInInput(builtIn: true, usagePage: kHIDPage_Digitizer, usage: kHIDUsage_Dig_TouchPad))
        // External devices (Built-In false or absent) never match.
        #expect(!isBuiltInInput(builtIn: false, usagePage: gd, usage: kHIDUsage_GD_Keyboard))
        #expect(!isBuiltInInput(builtIn: nil, usagePage: gd, usage: kHIDUsage_GD_Mouse))
        // Built-in but not input (e.g. a sensor): left alone.
        #expect(!isBuiltInInput(builtIn: true, usagePage: kHIDPage_Sensor, usage: 0))
    }

    @Test func onlyABuiltInTouchscreenIsTheTouchBar() {
        let page = kHIDPage_Digitizer
        #expect(isTouchBarSensor(multitouchBuiltIn: true, usagePage: page, usage: kHIDUsage_Dig_TouchScreen))
        // An external touchscreen has no Apple multitouch driver, or one that is not built in.
        #expect(!isTouchBarSensor(multitouchBuiltIn: nil, usagePage: page, usage: kHIDUsage_Dig_TouchScreen))
        #expect(!isTouchBarSensor(multitouchBuiltIn: false, usagePage: page, usage: kHIDUsage_Dig_TouchScreen))
        #expect(!isTouchBarSensor(multitouchBuiltIn: true, usagePage: page, usage: kHIDUsage_Dig_TouchPad))
    }

    /// The Touch Bar's virtual keyboard is refused, but its sensor is held.
    @Test func heldTouchBarSensorLeavesNoReason() throws {
        let s = appleSilicon()
        s.devices = 2
        s.refused = ["keyboard", "Touch Bar"]
        s.heldKinds = ["trackpad", "Touch Bar"]
        try InputProtection(seizer: s, keyboard: FakeKeyboard([])).engage()
    }

    @Test func seizesAndReleases() throws {
        let s = FakeSeizer()
        let i = InputProtection(seizer: s, keyboard: FakeKeyboard(nil))
        #expect(i.capture() == nil)
        try i.engage()
        #expect(s.held == 2)
        i.restore(nil)
        #expect(s.held == 0)
    }

    @Test func missingPermissionIsNotApplied() throws {
        let s = FakeSeizer()
        s.granted = false
        let log = EventLog()
        let link = FakeLink(log)
        let r = Reconciler(drivers: [.input: InputProtection(seizer: s, keyboard: FakeKeyboard(nil))])
        try r.apply(Desired(active: [.input], snapshots: [:]), link: link)
        #expect(link.lastStates == [.input: .notApplied(reason: "permission missing, run golem check")])
        #expect(s.held == 0)
    }

    @Test func noBuiltInInputIsAppliedWithReason() {
        let s = FakeSeizer()
        s.devices = 0
        #expect(throws: NothingToEngage.noBuiltInDevice) { try InputProtection(seizer: s, keyboard: FakeKeyboard(nil)).engage() }
    }

    /// A part with no device held is named in the reason; a refused device of a part that is
    /// held through another device is not (the Touch Bar Mac: keyboard refused, trackpad held via a second device).
    @Test func reasonNamesOnlyPartsLeftWorking() throws {
        let s = FakeSeizer()
        s.devices = 2
        s.refused = ["keyboard", "trackpad"]
        s.heldKinds = ["Touch Bar", "trackpad"]
        let link = FakeLink(EventLog())
        let r = Reconciler(drivers: [.input: InputProtection(seizer: s, keyboard: FakeKeyboard(nil))])
        try r.apply(Desired(active: [.input], snapshots: [:]), link: link)
        #expect(link.lastStates == [.input: .applied(reason: "keyboard held by macOS, not locked")])
    }

    @Test func refusedButHeldElsewhereHasNoReason() throws {
        let s = FakeSeizer()
        s.refused = ["trackpad"]
        s.heldKinds = ["keyboard", "trackpad"]
        try InputProtection(seizer: s, keyboard: FakeKeyboard(nil)).engage()
    }

    @Test func trackpadHeldByMacOSLocksKeyboardOnly() throws {
        let s = FakeSeizer()
        s.devices = 1
        s.refused = ["trackpad"]
        s.heldKinds = ["keyboard"]
        let link = FakeLink(EventLog())
        let r = Reconciler(drivers: [.input: InputProtection(seizer: s, keyboard: FakeKeyboard(nil))])
        try r.apply(Desired(active: [.input], snapshots: [:]), link: link)
        #expect(link.lastStates == [.input: .applied(reason: "trackpad held by macOS, not locked")])
        #expect(s.held == 1)
    }

    /// Nothing seizable at all is not applied: no built-in input is locked.
    @Test func everythingHeldByMacOSIsNotApplied() {
        let s = FakeSeizer()
        s.devices = 0
        s.refused = ["keyboard", "trackpad"]
        #expect(throws: InputError.notAllowedByMacOS) { try InputProtection(seizer: s, keyboard: FakeKeyboard(nil)).engage() }
    }

    private let capsToEsc = [KeyMapping(from: 0x7_0000_0039, to: 0x7_0000_0029)]

    /// What macOS does on Apple silicon: the trackpad is held, the keyboard may not be seized.
    private func appleSilicon() -> FakeSeizer {
        let s = FakeSeizer()
        s.devices = 1
        s.refused = ["keyboard", "trackpad"]
        s.heldKinds = ["trackpad"]
        return s
    }

    @Test func keyboardThatCannotBeSeizedIsLockedAndRestored() throws {
        let k = FakeKeyboard(capsToEsc)
        let link = FakeLink(EventLog())
        let r = Reconciler(drivers: [.input: InputProtection(seizer: appleSilicon(), keyboard: k)])
        try r.apply(Desired(active: [.input], snapshots: [:]), link: link)
        #expect(link.lastStates == [.input: .applied(reason: nil)])
        #expect(link.sent.first == .snapshot(.input, .input(keys: capsToEsc)))
        #expect(k.keys.map(KeyboardLock.isLock) == true)
        #expect(k.waits == 1)

        // Engaging again after wake keeps the owner's mapping as the original.
        try r.reapply(link: link)
        #expect(!link.sent.contains(.snapshot(.input, .input(keys: []))))
        #expect(k.waits == 1)

        try r.apply(Desired(active: [], snapshots: [.input: .input(keys: capsToEsc)]), link: link)
        #expect(k.keys == capsToEsc)
        #expect(link.sent.contains(.snapshot(.input, nil)))
    }

    /// The mapping survives a killed agent, so the next one must unlock from the stored snapshot.
    @Test func newAgentUnlocksAKeyboardLeftLocked() throws {
        for stored in [capsToEsc, []] {
            let k = FakeKeyboard(KeyboardLock.mapping)
            let r = Reconciler(drivers: [.input: InputProtection(seizer: appleSilicon(), keyboard: k)])
            try r.apply(Desired(active: [], snapshots: [.input: .input(keys: stored)]), link: FakeLink(EventLog()))
            #expect(k.keys == stored)
        }
    }

    @Test func captureStoresASnapshotWithoutAMappingAndNeverTheLock() {
        #expect(InputProtection(seizer: FakeSeizer(), keyboard: FakeKeyboard([])).capture() == .input(keys: []))
        #expect(InputProtection(seizer: FakeSeizer(), keyboard: FakeKeyboard(KeyboardLock.mapping)).capture() == .input(keys: []))
    }

    @Test func refusedMappingKeepsTheKeyboardInTheReason() {
        let k = FakeKeyboard([])
        k.writable = false
        #expect(throws: NothingToEngage("keyboard held by macOS, not locked")) {
            try InputProtection(seizer: appleSilicon(), keyboard: k).engage()
        }
    }

    @Test func keyboardIsLockedEvenWhenNothingCanBeSeized() {
        let s = appleSilicon()
        s.devices = 0
        s.heldKinds = []
        let k = FakeKeyboard([])
        #expect(throws: NothingToEngage("trackpad held by macOS, not locked")) {
            try InputProtection(seizer: s, keyboard: k).engage()
        }
        #expect(k.keys.map(KeyboardLock.isLock) == true)
    }

    /// Not applied means nothing is left locked, e.g. when the permission is revoked while engaged.
    @Test func failedEngageUnlocksTheKeyboard() throws {
        let s = appleSilicon()
        let k = FakeKeyboard(capsToEsc)
        let i = InputProtection(seizer: s, keyboard: k)
        try i.engage()
        s.granted = false
        #expect(throws: InputError.permissionMissing) { try i.engage() }
        #expect(k.keys == capsToEsc)
        #expect(s.held == 0)
    }

    /// A new agent without the permission unlocks the keyboard before it has seen the stored mapping;
    /// ending the protection must still bring that mapping back.
    @Test func storedMappingSurvivesAnAgentWithoutPermission() throws {
        let s = appleSilicon()
        s.granted = false
        let k = FakeKeyboard(KeyboardLock.mapping)
        let stored: DeviceSnapshots = [.input: .input(keys: capsToEsc)]
        let r = Reconciler(drivers: [.input: InputProtection(seizer: s, keyboard: k)])
        try r.apply(Desired(active: [.input], snapshots: stored), link: FakeLink(EventLog()))
        #expect(k.keys == [])
        try r.apply(Desired(active: [], snapshots: stored), link: FakeLink(EventLog()))
        #expect(k.keys == capsToEsc)
    }

    @Test func failedRestoreKeepsTheSnapshot() throws {
        let k = FakeKeyboard([])
        let link = FakeLink(EventLog())
        let r = Reconciler(drivers: [.input: InputProtection(seizer: appleSilicon(), keyboard: k)])
        try r.apply(Desired(active: [.input], snapshots: [:]), link: link)
        k.writable = false
        let off = Desired(active: [], snapshots: [.input: .input(keys: [])])
        try r.apply(off, link: link)
        #expect(!link.sent.contains(.snapshot(.input, nil)))
        k.writable = true
        try r.apply(off, link: link)
        #expect(k.keys == [])
        #expect(link.sent.contains(.snapshot(.input, nil)))
    }

    @Test func mappingSetByTheOwnerWhileLockedIsKept() throws {
        let k = FakeKeyboard([])
        let i = InputProtection(seizer: appleSilicon(), keyboard: k)
        try i.engage()
        k.keys = capsToEsc
        i.restore(.input(keys: []))
        #expect(k.keys == capsToEsc)
    }
}

private final class FakeMic: MicControl, @unchecked Sendable {
    var r: MicReading? = MicReading(muteSettable: true, volumeSettable: true, muted: false, volume: 0.5)
    var handler: (@Sendable () -> Void)?
    func read() -> MicReading? { r }
    func setMuted(_ on: Bool) -> Bool { r?.muted = on; return r != nil }
    func setVolume(_ v: Float) -> Bool { r?.volume = v; return r != nil }
    func observe(_ handler: @escaping @Sendable () -> Void) { self.handler = handler }
}

@Suite("Mic protection")
struct MicProtectionTests {
    @Test func mutesWhereSettableAndRestoresOnlyMute() throws {
        let m = FakeMic()
        let p = MicProtection(mic: m)
        #expect(p.capture() == .mic(muted: false, volume: 0.5))
        try p.engage()
        #expect(m.r?.muted == true)
        #expect(m.r?.volume == 0.5)
        m.r?.volume = 0.8  // the owner's volume change while muted is kept
        p.restore(.mic(muted: false, volume: 0.5))
        #expect(m.r == MicReading(muteSettable: true, volumeSettable: true, muted: false, volume: 0.8))
    }

    @Test func volumeZeroWhereMuteIsNotSettable() throws {
        let m = FakeMic()
        m.r?.muteSettable = false
        let p = MicProtection(mic: m)
        _ = p.capture()
        try p.engage()
        #expect(m.r?.volume == 0)
        #expect(m.r?.muted == false)
        p.restore(.mic(muted: false, volume: 0.5))
        #expect(m.r?.volume == 0.5)
    }

    @Test func unmuteByAnotherProgramIsReported() throws {
        let m = FakeMic()
        let p = MicProtection(mic: m)
        let hits = Counter()
        p.observeChanges { hits.hit() }
        try p.engage()
        m.handler?()
        #expect(hits.count == 0)
        m.r?.muted = false
        m.handler?()
        #expect(hits.count == 1)
        p.restore(nil)
        m.handler?()
        #expect(hits.count == 1)
    }

    @Test func noBuiltInMicIsAppliedWithReason() {
        let m = FakeMic()
        m.r = nil
        #expect(throws: NothingToEngage.noBuiltInDevice) { try MicProtection(mic: m).engage() }
    }

    @Test func neitherSettableIsAnError() {
        let m = FakeMic()
        m.r?.muteSettable = false
        m.r?.volumeSettable = false
        #expect(throws: MicProtection.MicError.cannotMute) { try MicProtection(mic: m).engage() }
    }
}

@Suite("Display restore with the lid closed")
struct HeldRestoreTests {
    private func nils(_ link: FakeLink) -> Int {
        link.sent.filter { $0 == .snapshot(.display, nil) }.count
    }

    @Test func snapshotIsKeptUntilTheRestoreFinishes() throws {
        let b = FakeBacklight()
        let off = Desired(active: [], snapshots: [.display: display07])
        let log = EventLog()
        let link = FakeLink(log)
        let r1 = Reconciler(drivers: [.display: DisplayProtection(backlight: b, pollInterval: nil)])
        try r1.apply(Desired(active: [.display], snapshots: [:]), link: link)
        #expect(b.value == 0)

        // `golem off` over SSH with the lid closed.
        b.value = nil
        b.lid = .closed
        try r1.apply(off, link: link)
        #expect(nils(link) == 0)

        // The agent restarts before the lid opens: the stored snapshot is still there to restore from.
        let r2 = Reconciler(drivers: [.display: DisplayProtection(backlight: b, pollInterval: nil)])
        try r2.apply(off, link: link)
        #expect(nils(link) == 0)

        b.value = 0
        b.lid = .open
        try r2.reapply(link: link)
        #expect(b.value == 0.7)
        #expect(nils(link) == 1)
    }
}

/// Raw reads for `HardwareReader`; nil means the read failed.
private struct FakeHardwareSources: HardwareSources {
    var displays: [Bool]?
    var inputCount: Int?
    var mic: Presence
    func onlineDisplaysBuiltIn() -> [Bool]? { displays }
    func builtInInputCount() -> Int? { inputCount }
    func builtInMic() -> Presence { mic }
}

@Suite("Hardware reads in the agent")
struct HardwareReaderTests {
    @Test func found() {
        let r = HardwareReader(sources: FakeHardwareSources(displays: [false, true], inputCount: 2, mic: .present)).read()
        #expect(r == AgentHardware(builtInDisplay: .present, builtInInput: .present, builtInMic: .present))
    }

    @Test func noneFound() {
        let r = HardwareReader(sources: FakeHardwareSources(displays: [false], inputCount: 0, mic: .absent)).read()
        #expect(r == AgentHardware(builtInDisplay: .absent, builtInInput: .absent, builtInMic: .absent))
        // No online display at all is still a successful read.
        #expect(HardwareReader.displayPresence([]) == .absent)
    }

    @Test func readFailedIsUnknownNeverAbsent() {
        let r = HardwareReader(sources: FakeHardwareSources(displays: nil, inputCount: nil, mic: .unknown)).read()
        #expect(r == AgentHardware(builtInDisplay: .unknown, builtInInput: .unknown, builtInMic: .unknown))
    }

    @Test func helloCarriesTheReading() throws {
        let hw = HardwareReader(sources: FakeHardwareSources(displays: [true], inputCount: nil, mic: .absent)).read()
        let data = try WireJSON.encoder().encode(Request.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true,
                                                                              hardware: hw)))
        guard case .agentHello(let info) = try WireJSON.decoder().decode(Request.self, from: data) else {
            Issue.record("not an agent_hello"); return
        }
        #expect(info.hardware == hw)
    }

    /// Reads this Mac without seizing anything: must not crash. The mic read agrees with mic protection's lookup.
    @Test func realReadsAreWellFormed() {
        _ = HardwareReader().read()
        let mic = CoreAudioMic()
        if mic.builtInInput() != nil { #expect(mic.builtInInputPresence() == .present) }
    }
}

/// Input protection's scope: only built-in keyboards, keypads, mice, pointers and
/// touchpads are ever seized, and the presence read never seizes.
@Suite("input protection acts only on built-in input")
struct InputScopeProperty {
    private static let allowed: Set<[Int]> = [
        [kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard], [kHIDPage_GenericDesktop, kHIDUsage_GD_Keypad],
        [kHIDPage_GenericDesktop, kHIDUsage_GD_Mouse], [kHIDPage_GenericDesktop, kHIDUsage_GD_Pointer],
        [kHIDPage_Digitizer, kHIDUsage_Dig_TouchPad],
    ]

    private func check(_ builtIn: Bool?, _ page: Int, _ usage: Int) {
        let expected = builtIn == true && Self.allowed.contains([page, usage])
        #expect(isBuiltInInput(builtIn: builtIn, usagePage: page, usage: usage) == expected,
                "builtIn \(String(describing: builtIn)) usage \(page)/\(usage)")
    }

    /// Every built-in flag over the low pages and usages, where all real keyboards and pointers live.
    @Test func exhaustiveOverLowUsages() {
        for builtIn in [true, false, nil] as [Bool?] {
            for page in -1...0x20 { for usage in -1...0x40 { check(builtIn, page, usage) } }
        }
    }

    /// Random pages and usages across the full 16-bit range.
    @Test(arguments: [1, 2, 3, 42, 2026] as [UInt64])
    func randomUsages(seed: UInt64) {
        var g = SplitMix(seed)
        for _ in 0..<2_000 {
            let builtIn: Bool? = [true, false, nil][Int(g.next() % 3)]
            check(builtIn, Int(g.next() % 0x1_0000), Int(g.next() % 0x1_0000))
        }
    }

    @Test func presenceReadNeverSeizes() {
        #expect(HardwareReader.hidOpenOptions == IOOptionBits(kIOHIDOptionsTypeNone))
        #expect(HardwareReader.hidOpenOptions & IOOptionBits(kIOHIDOptionsTypeSeizeDevice) == 0)
    }
}
