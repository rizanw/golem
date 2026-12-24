import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd

private let owner = PeerIdentity(uid: 501)

private struct Rig {
    let store: FakeStore
    let power = FakePowerControl()
    let source = FakePowerSource(.mains)
    let agent = FakeAgent()
    let c: Controller

    init(state: State? = nil, ledger: [LedgerEntry] = [], sleepDisabled: Bool = false, lid: LidState = .closed) {
        store = FakeStore(state, ledger: ledger)
        power.sleepDisabledValue = sleepDisabled
        power.lid = lid
        c = Controller(store: store, power: power, source: source, agent: agent, log: { _ in })
    }

    @discardableResult
    func send(_ cmd: Command, confirm: Bool = false, peer: PeerIdentity = owner) -> Response {
        c.handle(.command(cmd, confirm: confirm), peer: peer)
    }
}

private func isOK(_ r: Response) -> Bool { if case .ok = r { return true } else { return false } }

@Suite("Controller command path")
struct ControllerTests {
    @Test func onSetsSleepDisabledHoldsAssertionAndRecordsLedger() {
        let r = Rig()
        #expect(isOK(r.send(.setMode(true))))
        #expect(r.power.sleepDisabledValue)
        #expect(r.power.assertionHeld)
        #expect(r.store.saved?.headlessMode == true)
        #expect(r.store.savedLedger == [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1"),
                                        LedgerEntry(setting: "autorestart", before: "0", applied: "1")])
        #expect(r.agent.pushes.last == Desired(active: [.display, .input, .mic], snapshots: [:]))
        // Only SleepDisabled, autorestart and the assertion: no sleep or displaysleep timers, no sleep, no wake.
        #expect(r.power.calls == [.setAutorestart(true), .setSleepDisabled(true), .holdIdleAssertion(true)])
    }

    @Test func offRestoresPriorValueAndReleasesAssertion() {
        let r = Rig()
        r.send(.setMode(true))
        r.power.lid = .open
        guard case .ok(let report) = r.send(.setMode(false)) else { Issue.record("expected ok"); return }
        #expect(report.leftUnchanged.isEmpty)
        #expect(r.power.sleepDisabledValue == false)
        #expect(r.power.assertionHeld == false)
        #expect(r.store.savedLedger.isEmpty)
        #expect(r.agent.pushes.last == Desired(active: [], snapshots: [:]))
    }

    @Test func offKeepsPriorSleepDisabledOne() {
        let r = Rig(sleepDisabled: true, lid: .open)
        r.send(.setMode(true))
        #expect(r.store.savedLedger.first == LedgerEntry(setting: "SleepDisabled", before: "1", applied: "1"))
        r.send(.setMode(false))
        #expect(r.power.sleepDisabledValue == true)
    }

    @Test func offLeavesHandChangedSettingAlone() {
        let r = Rig(lid: .open)
        r.send(.setMode(true))
        r.power.sleepDisabledValue = false     // changed by hand with pmset
        r.power.calls = []
        guard case .ok(let report) = r.send(.setMode(false)) else { Issue.record("expected ok"); return }
        #expect(report.leftUnchanged == ["SleepDisabled"])
        #expect(r.power.calls == [.holdIdleAssertion(false), .setAutorestart(false)])
        #expect(r.c.lastChangedByHand == ["SleepDisabled"])
        #expect(r.store.savedLedger.isEmpty)
    }

    @Test func nothingChangesWhileOff() {
        let r = Rig()
        r.send(.setThreshold(30))
        r.send(.setProtection(.mic, false))
        r.send(.setMode(false))
        r.c.systemEvent(.tick)
        r.c.systemEvent(.powerSourceChanged)
        r.c.systemEvent(.didWake)
        #expect(r.power.calls.isEmpty)
        #expect(r.store.savedLedger.isEmpty)
        #expect(r.store.saved?.lowBatteryThreshold == 30)
    }

    @Test func noLidMacUsesSameMechanisms() {
        let r = Rig(lid: .none)
        #expect(isOK(r.send(.setMode(true))))
        #expect(r.power.sleepDisabledValue && r.power.assertionHeld)
        #expect(isOK(r.send(.setMode(false))))   // no lid: no confirmation needed
        #expect(!r.power.sleepDisabledValue && !r.power.assertionHeld)
    }

    @Test func rollbackOnPowerFailureWhenTurningOn() {
        let r = Rig()
        r.power.failSetSleepDisabled = PowerControlError("pmset refused")
        let resp = r.send(.setMode(true))
        #expect(resp == .error(.system("pmset refused")))
        #expect(r.c.state.headlessMode == false)
        #expect(r.store.saved?.headlessMode == false)
        #expect(r.store.savedLedger.isEmpty)
        #expect(r.power.assertionHeld == false)
        #expect(r.power.autorestartValue == false)   // set before SleepDisabled failed, put back
        #expect(r.agent.pushes.last == Desired(active: [], snapshots: [:]))
    }

    @Test func rollbackOnPowerFailureWhenTurningOff() {
        let r = Rig(lid: .open)
        r.send(.setMode(true))
        let ledger = r.store.savedLedger
        r.power.failSetSleepDisabled = PowerControlError("pmset refused")
        #expect(r.send(.setMode(false)) == .error(.system("pmset refused")))
        #expect(r.c.state.headlessMode)
        #expect(r.store.saved?.headlessMode == true)
        #expect(r.store.savedLedger == ledger)
        #expect(r.power.sleepDisabledValue && r.power.assertionHeld)
        #expect(r.agent.pushes.last?.active == [.display, .input, .mic])
    }

    @Test func persistFailureChangesNothing() {
        let r = Rig()
        r.store.failSave = PowerControlError("disk full")
        guard case .error(.system) = r.send(.setMode(true)) else { Issue.record("expected system error"); return }
        #expect(r.c.state.headlessMode == false)
        #expect(r.power.calls.isEmpty)
    }

    @Test func persistHappensBeforePowerPolicy() {
        let r = Rig()
        var savedBeforePower: Bool?
        r.power.failSetSleepDisabled = nil
        // Inspect the store when the first power call arrives.
        let probe = ProbePower(r.power) { savedBeforePower = r.store.saved?.headlessMode }
        let c = Controller(store: r.store, power: probe, source: r.source, agent: r.agent, log: { _ in })
        _ = c.handle(.command(.setMode(true), confirm: false), peer: owner)
        #expect(savedBeforePower == true)
    }

    @Test func offWithLidClosedNeedsConfirmation() {
        let r = Rig(lid: .closed)
        r.send(.setMode(true))
        r.power.calls = []
        #expect(r.send(.setMode(false)) == .error(.confirmationRequired(warning: sleepWarning)))
        #expect(r.c.state.headlessMode && r.power.calls.isEmpty)
        #expect(isOK(r.send(.setMode(false), confirm: true)))
        #expect(!r.c.state.headlessMode)
    }

    @Test func protectionChangeWithModeOnIsPushedBeforeReply() {
        let r = Rig()
        r.send(.setMode(true))
        #expect(isOK(r.send(.setProtection(.input, false))))
        #expect(r.agent.pushes.last?.active == [.display, .mic])
    }

    @Test func thresholdOutOfRangeChangesNothing() {
        let r = Rig()
        #expect(r.send(.setThreshold(60)) == .error(.command(.thresholdOutOfRange)))
        #expect(r.store.saves == 0)
    }

    /// An unchanged snapshot is neither saved nor pushed, so a failing engage cannot loop with the agent.
    @Test func unchangedSnapshotIsNotSavedOrPushed() {
        let r = Rig()
        r.send(.setMode(true), confirm: true)
        let saves = r.store.saves, pushes = r.agent.pushes.count
        #expect(isOK(r.c.handle(.snapshot(.input, nil), peer: owner)))
        #expect(r.store.saves == saves)
        #expect(r.agent.pushes.count == pushes)
        #expect(isOK(r.c.handle(.snapshot(.display, .display(brightness: 0.4)), peer: owner)))
        #expect(r.store.saves == saves + 1)
        #expect(r.agent.pushes.count == pushes + 1)
    }

    @Test func otherUsersAreNotAuthorised() {
        let r = Rig()
        #expect(r.send(.setMode(true), peer: PeerIdentity(uid: 502)) == .error(.notAuthorised))
        #expect(r.c.handle(.status, peer: PeerIdentity(uid: 502)) == .error(.notAuthorised))
        #expect(isOK(r.c.handle(.status, peer: .root)))
        // The agent's requests are authorised too, so no other user can store a snapshot.
        #expect(r.c.handle(.agentHello(AgentInfo(uid: 502, inputMonitoringGranted: true)),
                           peer: PeerIdentity(uid: 502)) == .error(.notAuthorised))
        #expect(r.c.handle(.subscribe, peer: PeerIdentity(uid: 502)) == .error(.notAuthorised))
        #expect(r.c.handle(.snapshot(.display, .display(brightness: 0.1)), peer: PeerIdentity(uid: 502)) == .error(.notAuthorised))
        #expect(r.c.handle(.agentState([.display: .applied(reason: nil)]), peer: PeerIdentity(uid: 502)) == .error(.notAuthorised))
        #expect(r.store.saved?.deviceSnapshots[.display] == nil)
        #expect(r.c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true)),
                           peer: PeerIdentity(uid: 501)) == .desired(Desired(active: [], snapshots: [:])))
    }

    @Test func tickCorrectsDriftWhileOn() {
        let r = Rig()
        r.send(.setMode(true))
        r.power.sleepDisabledValue = false
        r.c.systemEvent(.tick)
        #expect(r.power.sleepDisabledValue)
    }

    @Test func restartWithModeOnKeepsOriginalLedgerValue() {
        let r = Rig()
        r.send(.setMode(true))
        // After a daemon restart SleepDisabled is already 1; the ledger keeps the original before value of 0.
        let c2 = Controller(store: r.store, power: r.power, source: r.source, agent: r.agent, log: { _ in })
        _ = c2.handle(.command(.setMode(true), confirm: false), peer: owner)
        #expect(r.store.savedLedger.first == LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1"))
        #expect(r.store.savedLedger.count == 2)
    }

    @Test func stateResetClearedByNextCommand() {
        let r = Rig()
        r.store.stateReset = true
        let c = Controller(store: r.store, power: r.power, source: r.source, agent: r.agent, log: { _ in })
        guard case .ok(let s1) = c.handle(.status, peer: owner) else { Issue.record(); return }
        #expect(s1.stateReset)
        _ = c.handle(.command(.setThreshold(25), confirm: false), peer: owner)
        guard case .ok(let s2) = c.handle(.status, peer: owner) else { Issue.record(); return }
        #expect(!s2.stateReset)
    }
}

/// Forwards to a fake and runs `onFirstCall` before the first mutating power call.
private final class ProbePower: PowerControlling {
    let inner: FakePowerControl
    var onFirstCall: (() -> Void)?
    init(_ inner: FakePowerControl, _ onFirstCall: @escaping () -> Void) {
        self.inner = inner
        self.onFirstCall = onFirstCall
    }
    private func fire() { onFirstCall?(); onFirstCall = nil }
    func sleepDisabled() -> Bool { inner.sleepDisabled() }
    func setSleepDisabled(_ on: Bool) throws { fire(); try inner.setSleepDisabled(on) }
    func holdIdleAssertion(_ on: Bool) { fire(); inner.holdIdleAssertion(on) }
    func lidState() -> LidState { inner.lidState() }
    func lidPresence() -> Presence { inner.lidPresence() }
    func autorestart() -> Bool? { inner.autorestart() }
    func setAutorestart(_ on: Bool) throws { fire(); try inner.setAutorestart(on) }
    func sleepNow() throws { fire(); try inner.sleepNow() }
    func scheduleWake(at d: Date) throws { fire(); try inner.scheduleWake(at: d) }
    func cancelScheduledWake() { fire(); inner.cancelScheduledWake() }
    func declareUserActivity() { fire(); inner.declareUserActivity() }
}

@Suite("Sleep warning without display detection")
struct ConfirmWithoutDisplayTests {
    @Test func lidClosedOnMainsStillNeedsConfirmation() {
        let store = FakeStore()
        let power = FakePowerControl()
        power.lid = .closed
        let agent = FakeAgent()
        // The daemon's wiring: externalDisplay is always false.
        let c = Controller(store: store, power: power, source: FakePowerSource(.mains), agent: agent,
                           externalDisplay: { false }, log: { _ in })
        _ = c.handle(.command(.setMode(true), confirm: false), peer: .root)
        #expect(c.handle(.command(.setMode(false), confirm: false), peer: .root)
                == .error(.confirmationRequired(warning: sleepWarning)))
        #expect(c.state.headlessMode)
    }
}

/// A Controller on its own queue, wired to a RemoteAccessService with fakes.
private final class RemoteControllerRig: @unchecked Sendable {
    let queue = DispatchQueue(label: "test.controller.remote")
    let store: FakeStore
    let tailscale: FakeTailscale
    let filter = FakePacketFilter()
    let remote: RemoteAccessService
    let c: Controller

    init(on: Bool = false, web: Bool = true, tailscale: FakeTailscale = FakeTailscale()) {
        var s = State.initial
        s.remoteAccess = on
        store = FakeStore(s)
        self.tailscale = tailscale
        remote = RemoteAccessService(tailscale: tailscale, filter: filter, webPort: 8420,
                                     queue: DispatchQueue(label: "test.controller.remote.service"))
        c = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(.mains),
                       queue: queue, log: { _ in })
        c.remote = remote
        c.webConsoleEnabled = { web }
        let c = c, q = queue
        remote.onStatus = { s in q.async { c.remoteStatus = s } }
    }

    func send(_ on: Bool, confirm: Bool = false, peer: PeerIdentity = owner) -> Response {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var got: Response?
        nonisolated(unsafe) var replies = 0
        queue.async { [c] in
            c.handleRemoteAccess(on: on, confirm: confirm, peer: peer) { r in
                replies += 1
                got = r
                done.signal()
            }
        }
        done.wait()
        settle()
        #expect(replies == 1)
        return got!
    }

    /// Waits for queued runs and their status to land.
    func settle() {
        remote.queue.sync {}
        queue.sync {}
    }

    var stored: Bool? { store.saved?.remoteAccess }
}

private func report(_ r: Response) -> StatusReport? { if case .ok(let s) = r { return s } else { return nil } }

@Suite("Controller remote access command", .serialized)
struct ControllerRemoteAccessTests {
    @Test func offToOnOpensAndRepliesWithTheRunStatus() {
        let r = RemoteControllerRig()
        let reply = r.send(true)
        let s = report(reply)?.remoteAccess
        #expect(s?.on == true && s?.sshReachable == true && s?.webReachable == true)
        #expect(s?.webConsoleURL == "https://mac.example.ts.net/")
        #expect(s?.sshHost == "mac.example.ts.net")
        #expect(r.stored == true)
        #expect(r.filter.rules == pfRules(open: true))
        #expect(r.tailscale.calls == [.facts, .facts, .openServe(8420), .facts])  // probe, then the run
        #expect(r.queue.sync { r.c.statusReport().remoteAccess } == s)
    }

    @Test func missingItemsBlockAndLeaveItOff() {
        let r = RemoteControllerRig(tailscale: FakeTailscale(
            TailscaleFacts(installed: true, backend: .needsLogin, dnsName: nil, serve: .absent)))
        let reply = r.send(true)
        #expect(reply == .error(.remoteAccessBlocked([.notSignedIn, .notConnected])))
        #expect(r.stored == false)
        #expect(r.filter.loaded.isEmpty)
        #expect(r.tailscale.calls == [.facts])

        let none = RemoteControllerRig(tailscale: FakeTailscale(
            TailscaleFacts(installed: false, backend: nil, dnsName: nil, serve: nil)))
        #expect(none.send(true) == .error(.remoteAccessBlocked([.tailscaleNotInstalled])))
        #expect(none.stored == false)
    }

    @Test func failedOrTimedOutProbeTurnsOnWithTheFailureAsReason() {
        let ts = FakeTailscale()
        ts.failFacts = "`tailscale status --json` did not answer within 5 s"
        let r = RemoteControllerRig(tailscale: ts)
        let s = report(r.send(true))?.remoteAccess
        #expect(s?.on == true && s?.sshReachable == false && s?.webReachable == false)
        #expect(s?.reason == "`tailscale status --json` did not answer within 5 s")
        #expect(r.stored == true)
        #expect(r.tailscale.calls == [.facts])     // no run; the next tick retries
    }

    @Test func onToOffNeedsConfirmation() {
        let r = RemoteControllerRig(on: true)
        let reply = r.send(false)
        #expect(reply == .error(.confirmationRequired(warning: Controller.remoteOffWarning)))
        #expect(Controller.remoteOffWarning.contains("SSH sessions already open stay connected"))
        #expect(r.stored == true)
        #expect(r.tailscale.calls.isEmpty && r.filter.loaded.isEmpty)
    }

    @Test func confirmedOffRepliesOffThenClosesTheTunnel() {
        let ts = FakeTailscale(TailscaleFacts(installed: true, backend: .running, dnsName: "mac.example.ts.net", serve: .ours))
        let r = RemoteControllerRig(on: true, tailscale: ts)
        // Hold the run, so the reply is seen to leave before the tunnel closes.
        let gate = DispatchSemaphore(value: 0)
        ts.onFacts = { gate.wait() }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var got: Response?
        r.queue.async { [c = r.c] in c.handleRemoteAccess(on: false, confirm: true, peer: owner) { got = $0; done.signal() } }
        done.wait()
        #expect(ts.state.serve == .ours)            // still open when the reply left
        let s = report(got!)?.remoteAccess
        #expect(s == .off)
        #expect(s?.webConsoleURL == nil && s?.sshHost == nil)
        #expect(r.stored == false)
        ts.onFacts = nil
        gate.signal(); gate.signal()
        r.settle()
        #expect(ts.state.serve == .absent)
        #expect(r.filter.rules == pfRules(open: false))
    }

    @Test func sameValueRepliesCurrentStatusWithoutProbeOrRun() {
        let off = RemoteControllerRig(on: false)
        #expect(report(off.send(false))?.remoteAccess == .off)
        #expect(off.tailscale.calls.isEmpty && off.filter.loaded.isEmpty)

        let on = RemoteControllerRig(on: true)
        let cached = RemoteAccessStatus(on: true, sshReachable: true, webReachable: false, reason: RemoteReason.serveForeign,
                                        webConsoleURL: nil, sshHost: "mac.example.ts.net")
        on.queue.sync { on.c.remoteStatus = cached }
        #expect(report(on.send(true))?.remoteAccess == cached)
        #expect(on.tailscale.calls.isEmpty && on.filter.loaded.isEmpty)
        #expect(on.store.saves == 0)
    }

    @Test func strangerRefused() {
        let r = RemoteControllerRig()
        #expect(r.send(true, peer: PeerIdentity(uid: 777)) == .error(.notAuthorised))
        #expect(r.tailscale.calls.isEmpty)
    }

    @Test func handleRefusesSetRemoteAccess() {
        let r = Rig()
        #expect(r.send(.setRemoteAccess(true)) == .error(.system("set_remote_access must go through handleRemoteAccess")))
        #expect(r.store.saved == nil)
    }
}

private struct StoreFailure: Error {}

@Suite("Controller heartbeat settings")
struct ControllerHeartbeatTests {
    let url = "https://hc-ping.com/abc-123"
    let url2 = "http://kuma.lan:3001/api/push/XYZ?status=up"

    private func rig(saved: String? = nil, unreadable: Bool = false, logs: LogLines = LogLines())
        -> (Controller, FakeStore, () -> [(String?, Int)]) {
        let store = FakeStore()
        store.heartbeat = saved
        if unreadable { store.failLoadHeartbeat = StoreFailure() }
        let c = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(.mains), log: { logs.add($0) })
        let calls = Calls()
        c.onHeartbeatChanged = { calls.add(($0, $1)) }
        return (c, store, { calls.items })
    }

    final class Calls: @unchecked Sendable {
        var items: [(String?, Int)] = []
        func add(_ c: (String?, Int)) { items.append(c) }
    }

    private func report(_ r: Response) -> StatusReport? { if case .ok(let s) = r { s } else { nil } }

    @Test func offByDefaultAndStatusSaysOff() {
        let (c, _, _) = rig()
        #expect(c.heartbeatURL == nil)
        #expect(c.statusReport().heartbeat == .off)
        #expect(c.handle(.heartbeatSettings, peer: owner) == .heartbeatSettings(url: nil))
    }

    @Test func loadsTheSavedURLAtStart() {
        let (c, _, _) = rig(saved: url)
        #expect(c.heartbeatURL == url)
        #expect(c.statusReport().heartbeat == HeartbeatStatus(on: true, host: "hc-ping.com", lastSuccessAt: nil))
        #expect(c.handle(.heartbeatSettings, peer: owner) == .heartbeatSettings(url: url))
    }

    @Test func unreadableFileCountsAsOffAndIsLoggedOnceWithNoContent() {
        let logs = LogLines()
        let (c, _, _) = rig(saved: url, unreadable: true, logs: logs)
        #expect(c.heartbeatURL == nil)
        #expect(c.statusReport().heartbeat == .off)
        #expect(logs.lines == ["heartbeat setting unreadable; heartbeat is off"])
    }

    @Test func setSavesBumpsTheGenerationAndReportsTheMaskedHost() throws {
        let (c, store, calls) = rig()
        let r = c.handle(.setHeartbeatURL("  \(url)\n"), peer: owner)
        let s = try #require(report(r))
        #expect(s.heartbeat == HeartbeatStatus(on: true, host: "hc-ping.com", lastSuccessAt: nil))
        #expect(store.heartbeat == url)
        #expect(store.heartbeatSaves == 1)
        #expect(c.heartbeatGeneration == 1)
        #expect(calls().map(\.0) == [url])
        #expect(calls().map(\.1) == [1])
        let json = String(decoding: try WireJSON.encoder().encode(r), as: UTF8.self)
        #expect(!json.contains("abc-123"))
    }

    @Test func changeAndClearBumpTheGenerationAndResetTheLastSuccess() {
        let (c, store, calls) = rig(saved: url)
        c.heartbeatSucceeded(at: Date(timeIntervalSince1970: 1), generation: 0)
        #expect(c.heartbeatLastSuccess != nil)
        _ = c.handle(.setHeartbeatURL(url2), peer: owner)
        #expect(c.heartbeatGeneration == 1)
        #expect(c.heartbeatLastSuccess == nil)
        #expect(store.heartbeat == url2)
        c.heartbeatSucceeded(at: Date(timeIntervalSince1970: 2), generation: 1)
        _ = c.handle(.setHeartbeatURL(nil), peer: owner)
        #expect(c.heartbeatGeneration == 2)
        #expect(c.heartbeatLastSuccess == nil)
        #expect(store.heartbeat == nil)
        #expect(c.statusReport().heartbeat == .off)
        #expect(calls().map(\.0) == [url2, nil])
        #expect(calls().map(\.1) == [1, 2])
    }

    @Test func identicalReSetSkipsTheSaveButStillTellsTheService() {
        let (c, store, calls) = rig(saved: url)
        let at = Date(timeIntervalSince1970: 5)
        c.heartbeatSucceeded(at: at, generation: 0)
        _ = c.handle(.setHeartbeatURL(url), peer: owner)
        #expect(store.heartbeatSaves == 0)
        #expect(c.heartbeatGeneration == 0)
        #expect(c.heartbeatLastSuccess == at)
        #expect(calls().map(\.0) == [url])
        #expect(calls().map(\.1) == [0])
    }

    @Test func setOrClearWhileUnreadableReplacesTheFile() {
        let (c, store, _) = rig(unreadable: true)
        _ = c.handle(.setHeartbeatURL(nil), peer: owner)
        #expect(store.heartbeatSaves == 1)   // removes the unreadable file
        #expect(c.heartbeatGeneration == 1)
        _ = c.handle(.setHeartbeatURL(nil), peer: owner)
        #expect(store.heartbeatSaves == 1)   // now readable and already off
    }

    @Test func failedSaveKeepsTheOldSetting() {
        let (c, store, calls) = rig(saved: url)
        store.failSaveHeartbeat = StoreFailure()
        #expect(c.handle(.setHeartbeatURL(url2), peer: owner) == .error(.system("could not save the heartbeat setting")))
        #expect(c.handle(.setHeartbeatURL(nil), peer: owner) == .error(.system("could not save the heartbeat setting")))
        #expect(c.heartbeatURL == url)
        #expect(c.heartbeatGeneration == 0)
        #expect(calls().isEmpty)
        #expect(c.handle(.heartbeatSettings, peer: owner) == .heartbeatSettings(url: url))
    }

    @Test(arguments: [
        ("ftp://x.com/a", CommandError.heartbeatNotHTTP),
        ("https://x.com/a b", .heartbeatHasSpaces),
        ("https:///path", .heartbeatNoHost),
    ])
    func invalidURLIsRefusedAndChangesNothing(raw: String, error: CommandError) {
        let (c, store, calls) = rig(saved: url)
        #expect(c.handle(.setHeartbeatURL(raw), peer: owner) == .error(.command(error)))
        #expect(store.heartbeatSaves == 0)
        #expect(c.heartbeatURL == url)
        #expect(calls().isEmpty)
    }

    @Test func otherUsersAreNotAuthorised() {
        let (c, store, calls) = rig(saved: url)
        let stranger = PeerIdentity(uid: 502)
        #expect(c.handle(.setHeartbeatURL(url2), peer: stranger) == .error(.notAuthorised))
        #expect(c.handle(.heartbeatSettings, peer: stranger) == .error(.notAuthorised))
        #expect(store.heartbeat == url)
        #expect(calls().isEmpty)
        #expect(c.handle(.heartbeatSettings, peer: .root) == .heartbeatSettings(url: url))
    }

    @Test func urlNeverEntersState() {
        let (c, store, _) = rig()
        _ = c.handle(.setHeartbeatURL(url), peer: owner)
        #expect(store.saves == 0)
        #expect(!String(decoding: (try? c.state.encoded()) ?? Data(), as: UTF8.self).contains("hc-ping"))
    }

    @Test func testWithNoURLIsRefusedAtOnce() {
        let (c, _, _) = rig()
        var got: Response?
        c.handleHeartbeatTest(peer: owner) { got = $0 }
        #expect(got == .error(.command(.heartbeatOff)))
        var other: Response?
        c.handleHeartbeatTest(peer: PeerIdentity(uid: 502)) { other = $0 }
        #expect(other == .error(.notAuthorised))
    }

    @Test func testMustGoThroughHandleHeartbeatTest() {
        let (c, _, _) = rig(saved: url)
        #expect(c.handle(.testHeartbeat, peer: owner) == .error(.system("test_heartbeat must go through handleHeartbeatTest")))
    }

    @Test func heartbeatSucceededRecordsOnlyTheCurrentGeneration() {
        let (c, _, _) = rig(saved: url)
        _ = c.handle(.setHeartbeatURL(url2), peer: owner)   // generation 1
        c.heartbeatSucceeded(at: Date(timeIntervalSince1970: 9), generation: 0)
        #expect(c.heartbeatLastSuccess == nil)
        #expect(c.statusReport().heartbeat.lastSuccessAt == nil)
        let at = Date(timeIntervalSince1970: 10)
        c.heartbeatSucceeded(at: at, generation: 1)
        #expect(c.statusReport().heartbeat == HeartbeatStatus(on: true, host: "kuma.lan", lastSuccessAt: at))
        _ = c.handle(.setHeartbeatURL(nil), peer: owner)
        c.heartbeatSucceeded(at: at, generation: 2)
        #expect(c.statusReport().heartbeat == .off)
    }

    /// Stale replies reaching `heartbeatSucceeded` never count.
    @Test(arguments: 0..<100)
    func staleRepliesNeverCountInTheController(seed: Int) {
        var rng = SplitMix(UInt64(seed) &+ 7)
        let (c, _, _) = rig()
        var expected: Date?
        for i in 0..<30 {
            if Bool.random(using: &rng) {
                let next = [url, url2, nil].randomElement(using: &rng)!
                let before = c.heartbeatGeneration
                _ = c.handle(.setHeartbeatURL(next), peer: owner)
                if c.heartbeatGeneration != before { expected = nil }
            } else {
                let gen = Int.random(in: max(0, c.heartbeatGeneration - 2)...c.heartbeatGeneration, using: &rng)
                let at = Date(timeIntervalSince1970: Double(i))
                c.heartbeatSucceeded(at: at, generation: gen)
                if gen == c.heartbeatGeneration, c.heartbeatURL != nil { expected = at }
            }
            #expect(c.heartbeatLastSuccess == expected)
        }
    }
}

@Suite("Hardware refusal in the command path")
struct HardwareRefusalControllerTests {
    /// A desktop with every built-in device absent, on a real `StateStore` in a temp directory.
    private func desktop(_ dir: URL) -> (Controller, FakeAgent, FakePowerControl) {
        let power = FakePowerControl()
        power.lidPresenceValue = .absent
        let source = FakePowerSource(.mains)
        source.batteryPresenceValue = .absent
        let agent = FakeAgent()
        let store = StateStore(directory: dir)
        try? store.saveOwner(uid: owner.uid)
        let c = Controller(store: store, power: power, source: source, agent: agent,
                           log: { _ in })
        _ = c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true,
                                           hardware: AgentHardware(builtInDisplay: .absent, builtInInput: .absent,
                                                                   builtInMic: .absent))),
                     peer: owner)
        return (c, agent, power)
    }

    /// Every file in `dir`, by name, with its exact bytes.
    private func snapshot(_ dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
            out[name] = try Data(contentsOf: dir.appendingPathComponent(name))
        }
        return out
    }

    @Test(arguments: [
        (Command.setProtection(.display, true), CommandError.noBuiltInDisplay),
        (.setProtection(.input, true), .noBuiltInInput),
        (.setProtection(.mic, true), .noBuiltInMic),
        (.setThreshold(30), .noBattery),
    ])
    func refusedCommandLeavesStateAndStateJSONByteIdentical(_ cmd: Command, _ expected: CommandError) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (c, agent, power) = desktop(dir)
        // Store a state first, so `state.json` exists with the owner's choices.
        #expect(c.handle(.command(.setProtection(.mic, false), confirm: false), peer: owner).isOK)
        #expect(c.handle(.command(.setMode(true), confirm: false), peer: owner).isOK)
        let before = try snapshot(dir)
        #expect(before["state.json"] != nil)
        let state = c.state
        let pushes = agent.pushes.count
        power.calls = []

        #expect(c.handle(.command(cmd, confirm: true), peer: owner) == .error(.command(expected)))
        #expect(c.state == state)
        #expect(try snapshot(dir) == before)
        #expect(agent.pushes.count == pushes)
        #expect(power.calls.isEmpty)
    }

    @Test func offAndUnrelatedCommandsPassOnADesktop() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (c, _, _) = desktop(dir)
        for p in Protection.allCases {
            #expect(c.handle(.command(.setProtection(p, false), confirm: false), peer: owner).isOK)
            #expect(c.state.protections[p] == false)
        }
        #expect(c.handle(.command(.setMode(true), confirm: false), peer: owner).isOK)
    }

    @Test func unknownHardwarePassesThrough() {
        // No agent hello and an unreadable battery: everything is unknown, so nothing is refused.
        let source = FakePowerSource(.mains)
        source.batteryPresenceValue = .unknown
        let power = FakePowerControl()
        power.lidPresenceValue = .unknown
        let store = FakeStore()
        let c = Controller(store: store, power: power, source: source, agent: FakeAgent(), log: { _ in })
        #expect(c.handle(.command(.setThreshold(30), confirm: false), peer: owner).isOK)
        #expect(c.handle(.command(.setProtection(.mic, true), confirm: false), peer: owner).isOK)
        #expect(store.saved?.lowBatteryThreshold == 30)
    }
}

private extension Response {
    var isOK: Bool { if case .ok = self { true } else { false } }
}

@Suite("Controller fills the versions it knows")
struct ControllerVersionTests {
    private func rig(homebrew: String?) -> Rig {
        let r = Rig()
        r.c.daemonVersion = "1.2.3"
        r.c.homebrewVersion = { homebrew }
        return r
    }

    @Test func readinessCarriesTheDaemonVersion() {
        let r = rig(homebrew: nil)
        #expect(r.c.handle(.readiness, peer: owner) == .readiness(nil, daemonVersion: "1.2.3"))
    }

    @Test func readinessLeavesOutADisconnectedAgent() {
        let r = rig(homebrew: nil)
        let info = AgentInfo(uid: 501, inputMonitoringGranted: false, version: "1.2.3")
        _ = r.c.handle(.agentHello(info), peer: owner)
        #expect(r.c.handle(.readiness, peer: owner) == .readiness(info, daemonVersion: "1.2.3"))
        r.agent.agentConnected = false
        #expect(r.c.handle(.readiness, peer: owner) == .readiness(nil, daemonVersion: "1.2.3"))
    }

    @Test func statusFillsDaemonAgentAndHomebrewButNotCLI() {
        let r = rig(homebrew: "1.2.3")
        _ = r.c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true, version: "1.2.3")), peer: owner)
        let report = r.c.statusReport()
        #expect(report.versions == Versions(cli: nil, daemon: "1.2.3", agent: "1.2.3", homebrew: "1.2.3"))
        #expect(report.versionSkew == false)
    }

    @Test func differingHomebrewVersionIsSkew() {
        let r = rig(homebrew: "1.2.4")
        _ = r.c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true, version: "1.2.3")), peer: owner)
        #expect(r.c.statusReport().versionSkew)
    }

    @Test func olderAgentWithoutVersionIsSkew() {
        let r = rig(homebrew: nil)
        _ = r.c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true)), peer: owner)
        let report = r.c.statusReport()
        #expect(report.versions.agent == nil)
        #expect(report.versionSkew)
    }

    @Test func disconnectedAgentIsUnknownAndLeftOut() {
        let r = rig(homebrew: "1.2.3")
        _ = r.c.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true, version: "0.9.0")), peer: owner)
        r.agent.agentConnected = false
        let report = r.c.statusReport()
        #expect(report.versions.agent == nil)
        #expect(report.versionSkew == false)
    }
}
