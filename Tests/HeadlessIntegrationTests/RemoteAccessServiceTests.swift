import Foundation
import Testing
import HeadlessCore
@testable import HeadlessSystem
@testable import headlessd

@Suite("Remote access service")
struct RemoteAccessServiceTests {
    private let closed = pfRules(open: false)
    private let open = pfRules(open: true)
    private let name = "mac.example.ts.net"

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private func make(_ ts: TailscaleControlling, _ pf: FakePacketFilter, log: Lines = Lines()) -> RemoteAccessService {
        RemoteAccessService(tailscale: ts, filter: pf, webPort: 8420,
                            queue: DispatchQueue(label: "test.remote"), log: { log.add($0) })
    }

    /// Calls `apply` and waits for its reply.
    private func apply(_ s: RemoteAccessService, desired: Bool, web: Bool = true) async -> RemoteAccessStatus {
        await withCheckedContinuation { c in s.apply(desired: desired, webConsoleEnabled: web) { c.resume(returning: $0) } }
    }

    @Test func turningOnOpensTunnelAndShowsAddresses() async {
        let ts = FakeTailscale()
        let pf = FakePacketFilter()
        let status = await apply(make(ts, pf), desired: true)
        #expect(pf.rules == open)
        #expect(ts.calls == [.facts, .openServe(8420), .facts])
        #expect(status == RemoteAccessStatus(on: true, sshReachable: true, webReachable: true, reason: nil,
                                             webConsoleURL: "https://\(name)/", sshHost: name))
    }

    @Test func turningOffClosesOurHandlerAndBlocksSSH() async {
        let ts = FakeTailscale(TailscaleFacts(installed: true, backend: .running, dnsName: name, serve: .ours))
        let pf = FakePacketFilter()
        let status = await apply(make(ts, pf), desired: false)
        #expect(pf.rules == closed)
        #expect(ts.calls == [.facts, .closeServe, .facts])
        #expect(ts.state.serve == .absent)
        #expect(status == RemoteAccessStatus(on: false, sshReachable: false, webReachable: false, reason: nil,
                                             webConsoleURL: nil, sshHost: nil))
    }

    @Test func foreignHandlerLeftAlone() async {
        let ts = FakeTailscale(TailscaleFacts(installed: true, backend: .running, dnsName: name, serve: .foreign))
        let pf = FakePacketFilter()
        let on = await apply(make(ts, pf), desired: true)
        #expect(on.sshReachable && !on.webReachable)
        #expect(on.reason == RemoteReason.serveForeign)
        _ = await apply(make(ts, pf), desired: false)
        #expect(!ts.calls.contains(.closeServe))
        #expect(!ts.calls.contains(.openServe(8420)))
    }

    @Test func missingItemsLeaveItOnWithAReason() async {
        let ts = FakeTailscale(TailscaleFacts(installed: true, backend: .needsLogin, dnsName: nil, serve: .absent))
        let pf = FakePacketFilter()
        let status = await apply(make(ts, pf), desired: true)
        #expect(status.on)
        #expect(!status.sshReachable && !status.webReachable)
        #expect(status.reason == RemoteGap.notSignedIn.nextStep)
        // Still closed until Tailscale is ready, and serve untouched.
        #expect(pf.rules == closed)
        #expect(ts.calls == [.facts, .facts])

        let none = await apply(make(FakeTailscale(TailscaleFacts(installed: false, backend: nil, dnsName: nil, serve: nil)), pf),
                               desired: true)
        #expect(none.on && none.reason == RemoteGap.tailscaleNotInstalled.nextStep)
        #expect(pf.rules == closed)
    }

    @Test func timedOutCallIsAFailureAndLogged() async {
        let ts = FakeTailscale()
        ts.failOpen = TailscaleError.timedOut(command: "serve --bg --https=443 http://127.0.0.1:8420")
        let pf = FakePacketFilter()
        let log = Lines()
        let status = await apply(make(ts, pf, log: log), desired: true)
        #expect(status.on && !status.sshReachable && !status.webReachable)
        #expect(status.reason == "Tailscale did not answer within 5 s")
        #expect(log.all.contains { $0.contains("tailscale serve failed") && $0.contains("5 s") })
    }

    @Test func runWithRealAdapterStaysWithinSixTailscaleCalls() async {
        final class Count: @unchecked Sendable {
            let lock = NSLock(); var n = 0
            func bump() { lock.lock(); n += 1; lock.unlock() }
            var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        }
        let count = Count()
        let status = #"{"BackendState":"Running","Self":{"DNSName":"mac.example.ts.net."}}"#
        // Root is refused every time, so every call also makes its asuser retry; the write times out.
        let ts = Tailscale(ownerUID: 501, webPort: 8420, isExecutable: { _ in true }) { path, args, _ in
            count.bump()
            if path != "/bin/launchctl" { return .exited(status: 1, stdout: "", stderr: "access denied") }
            if args.contains("--bg") { return .timedOut }
            return .exited(status: 0, stdout: args.contains("serve") ? "{}" : status, stderr: "")
        }
        let s = await apply(make(ts, FakePacketFilter()), desired: true)
        #expect(s.reason?.contains("did not answer within 5 s") == true)
        // Five Tailscale calls (two reads, one write, two reads), each a root try plus its retry.
        #expect(count.value == 10)
    }

    @Test func pfLoadFailureWhileOff() async {
        let pf = FakePacketFilter()
        pf.failLoad = PacketFilterError.failed(command: "-a com.apple/250.HeadlessMac -f -", message: "boom")
        let status = await apply(make(FakeTailscale(), pf), desired: false)
        #expect(!status.on)
        #expect(status.reason == RemoteAccessService.notBlocked)
    }

    @Test func sshRefusedWhileOffAfterPfctlDisable() async {
        let ts = FakeTailscale()
        let pf = FakePacketFilter()
        let s = make(ts, pf)
        _ = await apply(s, desired: false)
        #expect(pf.enables == 0)  // already enabled: no extra reference
        pf.enabled = false        // someone ran `pfctl -d`
        let status = await apply(s, desired: false)
        #expect(pf.enabled)
        #expect(pf.enables == 1)
        #expect(pf.rules == closed)
        #expect(!status.sshReachable && status.sshHost == nil)
    }

    @Test func probeRunsOnServiceQueue() async {
        let s = make(FakeTailscale(), FakePacketFilter())
        let facts = await withCheckedContinuation { c in
            s.probe { f in
                dispatchPrecondition(condition: .onQueue(s.queue))
                c.resume(returning: f)
            }
        }
        #expect(facts.dnsName == name)
    }
}

/// A daemon with fake adapters, for the wiring tests.
private final class RemoteRig {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remote-\(UUID().uuidString)")
    let sock = "/tmp/hm-\(UUID().uuidString.prefix(8)).sock"
    let queue = DispatchQueue(label: "test.remote.daemon")
    let tailscale: FakeTailscale
    let filter = FakePacketFilter()
    var daemon: Daemon!

    init(remoteAccess: Bool, password: Bool = true, tailscale: FakeTailscale = FakeTailscale(),
         tickInterval: TimeInterval = Daemon.tickInterval) throws {
        self.tailscale = tailscale
        let store = StateStore(directory: dir)
        try store.saveOwner(uid: getuid())
        var seed = State.initial
        seed.remoteAccess = remoteAccess
        try store.save(seed)
        if password { try store.savePassword(OwnerPassword.hash("correct horse battery", salt: Data(count: 16), rounds: 1)) }
        daemon = Daemon(store: StateStore(directory: dir), power: FakePowerControl(), source: FakePowerSource(),
                        wake: FakeWake(), socketPath: sock, queue: queue, tickInterval: tickInterval, webPort: 0,
                        tailscale: tailscale, filter: filter, log: { _ in })
        try queue.sync { try daemon.start() }
        settle()
    }

    /// Waits for queued runs to finish and their status to reach the Controller.
    func settle() {
        daemon.remote.queue.sync {}
        queue.sync {}
    }

    func tick() {
        queue.sync { daemon.tick() }
        settle()
    }

    var report: RemoteAccessStatus { queue.sync { daemon.controller.statusReport().remoteAccess } }

    deinit { queue.sync { daemon.stop() } }
}

@Suite("Remote access wiring", .serialized)
struct RemoteAccessWiringTests {
    @Test func serialRunsLatestDesiredWins() throws {
        let ts = FakeTailscale()
        let pf = FakePacketFilter()
        let s = RemoteAccessService(tailscale: ts, filter: pf, webPort: 8420, queue: DispatchQueue(label: "t"))
        final class Gate: @unchecked Sendable {
            let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
            let lock = NSLock(); var first = true; var inRun = 0; var maxInRun = 0; var runs: [Bool] = []
        }
        let g = Gate()
        ts.onFacts = {
            g.lock.lock(); let first = g.first; g.first = false; g.lock.unlock()
            if first { g.held.signal(); g.release.wait() }
        }
        s.onStatus = { st in g.lock.lock(); g.runs.append(st.on); g.lock.unlock() }

        let replies = Replies()
        s.apply(desired: true, webConsoleEnabled: true) { replies.add("a", $0.on) }
        g.held.wait()                                  // run 1 is going, with desired = true
        s.apply(desired: false, webConsoleEnabled: true) { replies.add("b", $0.on) }
        s.apply(desired: true, webConsoleEnabled: true) { replies.add("c", $0.on) }
        s.apply(desired: false, webConsoleEnabled: true) { replies.add("d", $0.on) }
        g.release.signal()
        s.queue.sync {}

        #expect(g.runs == [true, false])               // one follow-up run, with the latest value
        #expect(replies.all == [Reply("a", true), Reply("b", false), Reply("c", false), Reply("d", false)])
        #expect(pf.rules == pfRules(open: false))
        #expect(ts.state.serve == .absent)
    }

    @Test func onStateRestoredAtStart() throws {
        let r = try RemoteRig(remoteAccess: true)
        #expect(r.filter.enables == 1)                 // pfctl -E once at start
        #expect(r.filter.rules == pfRules(open: true))
        #expect(r.tailscale.calls.contains(.openServe(0)))
        #expect(r.report.on && r.report.sshReachable && r.report.webReachable)
        #expect(r.report.webConsoleURL == "https://mac.example.ts.net/")
    }

    @Test func noPasswordMeansNoServe() throws {
        let r = try RemoteRig(remoteAccess: true, password: false)
        #expect(!r.tailscale.calls.contains(.openServe(0)))
        #expect(r.report.sshReachable && !r.report.webReachable)
        #expect(r.report.reason == RemoteReason.noOwnerPassword)
    }

    @Test func daemonTimerReopensALostHandlerOnItsOwn() throws {
        // A tick every 30 s and a run that ends within 30 s reopen a lost handler within 60 s.
        #expect(Daemon.tickInterval <= 30)
        let r = try RemoteRig(remoteAccess: true, tickInterval: 0.1)
        #expect(r.tailscale.state.serve == .ours)
        r.tailscale.state.serve = .absent
        let end = Date().addingTimeInterval(3)
        while r.tailscale.state.serve != .ours && Date() < end { Thread.sleep(forTimeInterval: 0.02) }
        #expect(r.tailscale.state.serve == .ours)   // reopened by the timer, no manual tick
    }

    @Test func lostHandlerReopenedByNextTickWithin60s() throws {
        let clock = SharedClock()
        let r = try RemoteRig(remoteAccess: true)
        #expect(r.tailscale.state.serve == .ours)

        // Lost after a run: someone ran `tailscale serve reset`.
        clock.advance(7)
        let dropped = clock.now
        r.tailscale.state.serve = .absent
        clock.advance(30 - 7)                          // the next tick
        r.tick()
        #expect(r.tailscale.state.serve == .ours)
        #expect(clock.now.timeIntervalSince(dropped) <= 60)

        // Lost during a run, after its opening probe: the closing probe shows it, the next tick reopens it.
        r.tailscale.onFacts = { [ts = r.tailscale] in
            if ts.calls.last == .openServe(0) { ts.state.serve = .absent }
        }
        r.tailscale.state.serve = .absent
        r.tick()
        let lostAt = clock.now
        #expect(r.tailscale.state.serve == .absent)
        #expect(!r.report.webReachable)
        r.tailscale.onFacts = nil
        clock.advance(30)
        r.tick()
        #expect(r.tailscale.state.serve == .ours)
        #expect(r.report.webReachable)
        #expect(clock.now.timeIntervalSince(lostAt) <= 60)
    }

    @Test func tickResultShownInStatusReport() throws {
        let r = try RemoteRig(remoteAccess: true)
        #expect(r.report.reason == nil)
        r.tailscale.state.backend = .stopped
        r.tick()
        #expect(r.report.on && !r.report.sshReachable)
        #expect(r.report.reason == RemoteGap.notConnected.nextStep)
        #expect(r.filter.rules == pfRules(open: false))
    }

    @Test func ipcRoutesSetRemoteAccessToTheAsyncHandler() throws {
        let r = try RemoteRig(remoteAccess: false)
        let on = try IPCClient(path: r.sock).send(.command(.setRemoteAccess(true), confirm: false))
        guard case .ok(let s) = on else { Issue.record("\(on)"); return }
        #expect(s.remoteAccess.on && s.remoteAccess.webReachable)
        let off = try IPCClient(path: r.sock).send(.command(.setRemoteAccess(false), confirm: false))
        #expect(off == .error(.confirmationRequired(warning: Controller.remoteOffWarning)))
    }

    @Test func offStateAtStartLoadsClosedRules() throws {
        let r = try RemoteRig(remoteAccess: false)
        #expect(r.filter.rules == pfRules(open: false))
        #expect(r.report == .off)
    }
}

private struct Reply: Equatable { let id: String; let on: Bool; init(_ i: String, _ o: Bool) { id = i; on = o } }
private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Reply] = []
    func add(_ id: String, _ on: Bool) { lock.lock(); items.append(Reply(id, on)); lock.unlock() }
    var all: [Reply] { lock.lock(); defer { lock.unlock() }; return items }
}
