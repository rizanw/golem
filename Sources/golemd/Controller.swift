import Foundation
import GolemCore
import GolemSystem
import SystemConfiguration

/// Who is on the other end of a socket connection, from `LOCAL_PEERCRED`.
struct PeerIdentity: Equatable, Sendable {
    let uid: UInt32
    static let root = PeerIdentity(uid: 0)
}

/// Events from the system rather than from a client.
enum SystemEvent: Equatable, Sendable {
    case powerSourceChanged, didWake, tick, agentConnected
}

/// Where the controller pushes the desired protections: the IPC server's subscribe connections.
protocol AgentPushing: AnyObject {
    func push(_ d: Desired)
    /// True while at least one agent subscribe connection is open.
    var agentConnected: Bool { get }
}

/// Setting names used in the ledger.
enum Setting {
    static let sleepDisabled = "SleepDisabled"
    static let autorestart = "autorestart"
}

/// The daemon's single serial path: every command and system event passes through here.
/// Not thread-safe; the caller runs it on one serial queue.
final class Controller: @unchecked Sendable {
    let store: StateStoring
    let power: PowerControlling
    let source: PowerSourcing
    weak var agent: AgentPushing?
    let now: () -> Date
    /// Whether an external display is attached; used only for the sleep warning. The daemon always passes
    /// `{ false }`: macOS has no reliable source for this, and a wrong `true` would skip the warning.
    let externalDisplay: () -> Bool
    /// Battery health, CPU, memory and temperature for `status`; nil leaves those fields null.
    let stats: SystemStatsProviding?
    let log: (String) -> Void
    /// The controller's serial queue; PBKDF2 work hops back here before touching state.
    let queue: DispatchQueue
    /// PBKDF2 rounds for a new owner password record; tests lower it.
    var passwordRounds = OwnerPassword.defaultRounds
    /// The queue that hashes a new password. Low priority by default, since hashing is slow.
    var hashQueue: DispatchQueue = .global(qos: .utility)
    /// The Bonjour host name for the web console address; nil when the system has none.
    var localHostName: () -> String? = Controller.systemLocalHostName
    /// Called on `queue` after a new owner password record is saved; the web server clears its sessions
    /// and starts if stopped. A throw (e.g. port in use) is reported in the reply's `error`.
    var onPasswordChanged: ((PasswordRecord) throws -> Void)?

    var state: State
    var ledger: [LedgerEntry]
    /// Shown by `status` until the next successful state-changing command.
    private(set) var stateReset: Bool
    private(set) var agentInfo: AgentInfo?
    private(set) var agentStates: [Protection: AppliedState] = [:]
    /// The closing status of the last remote access run, shown by `statusReport()`.
    var remoteStatus: RemoteAccessStatus = .off
    /// Set by `Daemon`: the reconcile service, and whether the web console listens (read on `queue`).
    var remote: RemoteAccessService?
    var webConsoleEnabled: () -> Bool = { false }
    /// The saved heartbeat URL; nil when off, or when `heartbeat.json` was unreadable at start.
    private(set) var heartbeatURL: String?
    /// True while the stored file is the unreadable one found at start; the next set or clear replaces it.
    private(set) var heartbeatUnreadable = false
    /// Bumped by every change or clear; replies from an older generation never count.
    private(set) var heartbeatGeneration = 0
    /// The last 2xx to a scheduled or test send of the current generation.
    private(set) var heartbeatLastSuccess: Date?
    /// Called on `queue` after each accepted set or clear, identical re-sets included; `Daemon` wires it to
    /// `HeartbeatService.configure` so a heartbeat goes out at once.
    var onHeartbeatChanged: ((String?, Int) -> Void)?
    /// Set by `Daemon`: the heartbeat sender that runs test sends.
    var heartbeat: HeartbeatService?
    /// This daemon's version, reported on `readiness` and in `status`.
    var daemonVersion = GolemVersion.current
    /// The Golem version Homebrew installed, read on every status report; nil when there is none.
    var homebrewVersion: () -> String? = { Homebrew.installedVersion() }
    /// Settings left alone when headless mode last turned off, because they had been changed by hand.
    private(set) var lastChangedByHand: [String] = []

    init(store: StateStoring, power: PowerControlling, source: PowerSourcing, agent: AgentPushing? = nil,
         queue: DispatchQueue = .main, now: @escaping () -> Date = Date.init, externalDisplay: @escaping () -> Bool = { false },
         stats: SystemStatsProviding? = nil,
         log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("golemd: " + $0 + "\n").utf8)) }) {
        self.store = store
        self.power = power
        self.source = source
        self.agent = agent
        self.now = now
        self.externalDisplay = externalDisplay
        self.stats = stats
        self.log = log
        self.queue = queue
        self.state = store.load()
        self.ledger = store.loadLedger()
        self.stateReset = store.stateReset
        do {
            self.heartbeatURL = try store.loadHeartbeat()
        } catch {
            // Never log the content or the error text, which may quote it.
            self.heartbeatUnreadable = true
            log("heartbeat setting unreadable; heartbeat is off")
        }
    }

    // MARK: Requests

    func handle(_ request: Request, peer: PeerIdentity) -> Response {
        // Every request, the agent's included, comes from root or the owner.
        guard isAuthorised(peer) else { return .error(.notAuthorised) }
        switch request {
        case .status:
            return .ok(statusReport())
        case .readiness:
            // A disconnected agent's last answer is not current: its permission may have changed since.
            return .readiness(agent?.agentConnected == true ? agentInfo : nil, daemonVersion: daemonVersion)
        case .command(.setRemoteAccess, _):
            // Answered asynchronously by `handleRemoteAccess`; the IPC server and WebAPI route it there.
            return .error(.system("set_remote_access must go through handleRemoteAccess"))
        case .command(let c, let confirm):
            return run(c, confirm: confirm)
        case .subscribe:
            return .desired(desired)
        case .agentHello(let info):
            agentInfo = info
            return .desired(desired)
        case .snapshot(let p, let s):
            // A snapshot is persisted before the agent engages; nil (sent after a restore) clears it.
            // The new `Desired` is pushed in the same pass, before the reply.
            var next = state
            next.deviceSnapshots[p] = s
            // Nothing new (e.g. the input protection's nil snapshot re-sent while its engage keeps failing): no save, no push.
            // Pushing an unchanged `Desired` would make the agent capture and send it again, in a loop.
            guard next != state else { return .ok(statusReport()) }
            do {
                try store.save(next)
                state = next
            } catch {
                return .error(.system("could not save snapshot: \(error)"))
            }
            agent?.push(desired)
            return .ok(statusReport())
        case .agentState(let states):
            agentStates = states
            return .ok(statusReport())
        case .setPassword:
            // Answered asynchronously by `handleSetPassword`; the IPC server routes it there.
            return .error(.system("set_password must go through handleSetPassword"))
        case .setHeartbeatURL(let raw):
            return handleHeartbeatURL(raw, peer: peer)
        case .heartbeatSettings:
            return heartbeatSettings(peer: peer)
        case .testHeartbeat:
            // Answered asynchronously by `handleHeartbeatTest`; the IPC server routes it there.
            return .error(.system("test_heartbeat must go through handleHeartbeatTest"))
        }
    }

    // MARK: Heartbeat

    /// Sets, changes or (nil) clears the heartbeat URL. A change (a different value, or any
    /// set or clear while the stored file is unreadable) is saved first, then bumps the generation and forgets
    /// the last success. An identical re-set skips the save but still calls `onHeartbeatChanged`.
    /// A failed save keeps the old setting and schedule.
    func handleHeartbeatURL(_ raw: String?, peer: PeerIdentity) -> Response {
        guard isAuthorised(peer) else { return .error(.notAuthorised) }
        var next: String? = nil
        if let raw {
            switch HeartbeatURL.validate(raw) {
            case .success(let url): next = url
            case .failure(let e): return .error(.command(e))
            }
        }
        if heartbeatUnreadable || next != heartbeatURL {
            do {
                try store.saveHeartbeat(next)
            } catch {
                return .error(.system("could not save the heartbeat setting"))
            }
            heartbeatURL = next
            heartbeatUnreadable = false
            heartbeatGeneration += 1
            heartbeatLastSuccess = nil
        }
        onHeartbeatChanged?(heartbeatURL, heartbeatGeneration)
        return .ok(statusReport())
    }

    /// Sends one test heartbeat outside the schedule. With no URL it refuses at once with `heartbeatOff`.
    /// `reply` is called once, on `queue`, with `.heartbeatTest`; a 2xx also reaches `heartbeatSucceeded`
    /// through the service's `onSuccess`, like a scheduled send.
    func handleHeartbeatTest(peer: PeerIdentity, reply: @escaping (Response) -> Void) {
        guard isAuthorised(peer) else { return reply(.error(.notAuthorised)) }
        guard heartbeatURL != nil else { return reply(.error(.command(.heartbeatOff))) }
        guard let heartbeat else { return reply(.error(.system("heartbeat is not ready"))) }
        // Called only on `queue`, like everything else the Controller touches.
        nonisolated(unsafe) let reply = reply
        heartbeat.test { [queue] result in
            queue.async { reply(.heartbeatTest(result)) }
        }
    }

    /// The full saved URL, or nil when off. Reachable from IPC only; `WebAPI` never routes here.
    func heartbeatSettings(peer: PeerIdentity) -> Response {
        guard isAuthorised(peer) else { return .error(.notAuthorised) }
        return .heartbeatSettings(url: heartbeatURL)
    }

    /// A 2xx from `HeartbeatService`, hopped onto `queue`. Only the current generation counts, so a late reply
    /// for an older URL is dropped here as well as in the service.
    func heartbeatSucceeded(at: Date, generation: Int) {
        guard generation == heartbeatGeneration, heartbeatURL != nil else { return }
        heartbeatLastSuccess = at
    }

    /// The status report's heartbeat row: the masked host, never the URL.
    var heartbeatStatus: HeartbeatStatus {
        guard let url = heartbeatURL else { return .off }
        return HeartbeatStatus(on: true, host: HeartbeatURL.mask(url), lastSuccessAt: heartbeatLastSuccess)
    }

    // MARK: Owner password

    /// Checks the peer and the length, hashes on `hashQueue`, then back on
    /// `queue` saves `web-password.json` and calls `onPasswordChanged`. `reply` is called once, on `queue`.
    /// A refused or unsaved password leaves the old record and sessions as they were.
    func handleSetPassword(_ password: String, peer: PeerIdentity, reply: @escaping (Response) -> Void) {
        guard isAuthorised(peer) else { return reply(.error(.notAuthorised)) }
        if let e = OwnerPassword.validate(password) { return reply(.error(.command(e))) }
        let rounds = passwordRounds
        // Called only on `queue`, like everything else the Controller touches.
        nonisolated(unsafe) let reply = reply
        hashQueue.async { [self] in
            let record = OwnerPassword.hash(password, salt: OwnerPassword.newSalt(), rounds: rounds)
            queue.async { [self] in
                do {
                    try store.savePassword(record)
                } catch {
                    return reply(.error(.system("could not save the password: \(error)")))
                }
                var listenerError: String? = nil
                do {
                    try onPasswordChanged?(record)
                } catch {
                    log("web console could not start: \(error)")
                    listenerError = "\(error)"
                }
                reply(.webConsole(addresses: webConsoleAddresses(), error: listenerError))
            }
        }
    }

    // MARK: Remote access

    static let remoteOffWarning = "New connections over Tailscale will be refused, and the web console's Tailscale address "
        + "will stop working. SSH sessions already open stay connected until they end."

    /// Turns remote access on or off. `reply` is called once, on `queue`.
    /// - off → on: probes off-queue. A failed read turns it on with the failure as the reason (the tick
    ///   retries); missing items refuse it and leave it off; otherwise it turns on and replies once the
    ///   service's run has finished.
    /// - on → off: needs `confirm`; replies before the run that closes remote access, so a reply sent
    ///   over Tailscale gets out first.
    /// - off → off and on → on: the current status, no probe and no run.
    func handleRemoteAccess(on: Bool, confirm: Bool, peer: PeerIdentity, reply: @escaping (Response) -> Void) {
        guard isAuthorised(peer) else { return reply(.error(.notAuthorised)) }
        guard on != state.remoteAccess else { return reply(.ok(statusReport())) }

        if !on {
            guard confirm else { return reply(.error(.confirmationRequired(warning: Self.remoteOffWarning))) }
            if let e = saveRemoteAccess(false) { return reply(e) }
            remoteStatus = .off
            reply(.ok(statusReport()))
            remote?.apply(desired: false, webConsoleEnabled: webConsoleEnabled())
            return
        }

        guard let remote else { return reply(.error(.system("remote access is not available"))) }
        // Called only on `queue`, like everything else the Controller touches.
        nonisolated(unsafe) let reply = reply
        remote.probe { facts in
            self.queue.async { [self] in
                if let failure = facts.readFailure {
                    log("remote access: probe failed: \(failure)")
                    if let e = saveRemoteAccess(true) { return reply(e) }
                    remoteStatus = GolemCore.remoteStatus(on: true, facts: facts,
                                                             webConsoleEnabled: webConsoleEnabled(), failure: failure)
                    return reply(.ok(statusReport()))
                }
                let missing = missingItems(facts)
                guard missing.isEmpty else { return reply(.error(.remoteAccessBlocked(missing))) }
                if let e = saveRemoteAccess(true) { return reply(e) }
                remote.apply(desired: true, webConsoleEnabled: webConsoleEnabled()) { status in
                    self.queue.async { [self] in
                        remoteStatus = status
                        reply(.ok(statusReport()))
                    }
                }
            }
        }
    }

    /// Persists the setting through the pure transition; an error reply when it could not be saved.
    private func saveRemoteAccess(_ on: Bool) -> Response? {
        guard case .success(let next) = apply(.setRemoteAccess(on), to: state) else { return nil }
        do {
            try store.save(next)
        } catch {
            return .error(.system("could not save state: \(error)"))
        }
        state = next
        stateReset = false
        return nil
    }

    /// `http://<LocalHostName>.local:8420/`, or none when the Mac has no Bonjour name.
    func webConsoleAddresses() -> [String] {
        guard let name = localHostName(), !name.isEmpty else { return [] }
        return ["http://\(name).local:\(WebServer.port)/"]
    }

    static func systemLocalHostName() -> String? {
        SCDynamicStoreCopyLocalHostName(nil) as String?
    }

    func isAuthorised(_ peer: PeerIdentity) -> Bool {
        peer.uid == 0 || peer.uid == store.ownerUID()
    }

    var desired: Desired {
        Desired(active: state.activeProtections, snapshots: state.deviceSnapshots)
    }

    /// The current hardware profile. `agentInfo` survives a disconnect, so the last agent
    /// reading stays until the next hello.
    var hardware: HardwareProfile {
        hardwareProfile(battery: source.batteryPresence(), lid: power.lidPresence(), agent: agentInfo?.hardware)
    }

    // MARK: Command path

    /// Runs a state-changing command in order: transition, ledger, persist, power policy, push, reply.
    private func run(_ c: Command, confirm: Bool) -> Response {
        let prevState = state
        let prevLedger = ledger

        // Missing hardware is refused first; nothing is stored.
        if let e = hardwareRefusal(c, hardware) { return .error(.command(e)) }

        // Turning headless mode off may let the Mac sleep, so ask for confirmation before anything changes.
        if case .setMode(false) = c, prevState.headlessMode,
           needsConfirmation(c, risk: sleepRisk(), confirm: confirm) {
            return .error(.confirmationRequired(warning: sleepWarning))
        }

        var next: State
        switch apply(c, to: prevState) {
        case .success(let s): next = s
        case .failure(let e): return .error(.command(e))
        }

        // Ledger: `before` values are read from the Mac before the persist step.
        var nextLedger = prevLedger
        var restore: [String: String] = [:]
        var changedByHand: [String] = []
        switch (prevState.headlessMode, next.headlessMode) {
        case (false, true):
            nextLedger = ledgerEngage(prevLedger, current: currentSettings(), applying: appliedSettings)
        case (true, false):
            var current = currentSettings()
            // A battery guard sleep cleared SleepDisabled itself; that is not a change by hand.
            if prevState.guardEpisodeActive { current[Setting.sleepDisabled] = appliedSettings[Setting.sleepDisabled] }
            let r = ledgerRelease(prevLedger, current: current)
            nextLedger = r.ledger
            restore = r.restore
            changedByHand = r.changedByHand
            // Headless mode off ends any battery guard episode.
            next.guardEpisodeActive = false
        default:
            break
        }

        // Persist before acting, so a stop leaves the old or the new state.
        do {
            try persist(next, nextLedger)
        } catch {
            try? persist(prevState, prevLedger)
            return .error(.system("could not save state: \(error)"))
        }
        state = next
        ledger = nextLedger

        do {
            try applyPowerPolicy(from: prevState, to: next, restore: restore)
        } catch {
            // Roll back: previous state and ledger saved again, previous power policy and protections back.
            try? persist(prevState, prevLedger)
            state = prevState
            ledger = prevLedger
            // Settings this command recorded and may already have written go back to their `before` value.
            let added = nextLedger.filter { e in !prevLedger.contains(where: { $0.setting == e.setting }) }
            let undo = ledgerRelease(added, current: currentSettings()).restore
            try? applyPowerPolicy(from: next, to: prevState, restore: undo)
            agent?.push(desired)
            return .error(.system("\(error)"))
        }

        if !changedByHand.isEmpty {
            log("left unchanged (changed by hand while headless mode was on): \(changedByHand.joined(separator: ", "))")
        }
        lastChangedByHand = changedByHand
        stateReset = false
        agent?.push(desired)
        var report = statusReport()
        report.leftUnchanged = changedByHand
        return .ok(report)
    }

    func persist(_ s: State, _ l: [LedgerEntry]) throws {
        try store.saveLedger(l)
        try store.save(s)
    }

    /// The values headless mode sets while on.
    /// `autorestart` is recorded only where the Mac supports it, since `currentSettings` omits it otherwise.
    var appliedSettings: [String: String] { [Setting.sleepDisabled: "1", Setting.autorestart: "1"] }

    func currentSettings() -> [String: String] {
        var c = [Setting.sleepDisabled: power.sleepDisabled() ? "1" : "0"]
        if let a = power.autorestart() { c[Setting.autorestart] = a ? "1" : "0" }
        return c
    }

    /// Writes one ledger setting back to the Mac.
    private func write(_ setting: String, _ value: String) throws {
        switch setting {
        case Setting.sleepDisabled: try power.setSleepDisabled(value == "1")
        case Setting.autorestart: try power.setAutorestart(value == "1")
        default: log("unknown ledger setting \(setting); left alone")
        }
    }

    /// Mode on: `SleepDisabled` set and the idle assertion held (lid state is not consulted).
    /// Turning off: ledger values written back and the assertion released.
    /// Mode off and staying off: nothing is touched. No sleep timer is ever written.
    private func applyPowerPolicy(from prev: State, to next: State, restore: [String: String]) throws {
        switch (prev.headlessMode, next.headlessMode) {
        case (_, true):
            try ensureAutorestart()
            // During a battery guard episode the guard owns the sleep setting.
            if !next.guardEpisodeActive { try ensureAwake() }
        case (true, false):
            power.holdIdleAssertion(false)
            if prev.guardEpisodeActive { power.cancelScheduledWake() }
            for (setting, value) in restore.sorted(by: { $0.key < $1.key }) {
                try write(setting, value)
            }
        case (false, false):
            break
        }
    }

    /// Start again by itself after a full drain, where the Mac supports it.
    func ensureAutorestart() throws {
        if power.autorestart() == false { try power.setAutorestart(true) }
    }

    /// Idempotent: writes `SleepDisabled` only when it differs, so a tick corrects drift without churn.
    func ensureAwake() throws {
        if !power.sleepDisabled() { try power.setSleepDisabled(true) }
        power.holdIdleAssertion(true)
    }

    /// The `SleepDisabled` value the Mac would have once the ledger is released.
    func sleepRisk() -> SleepRiskInput {
        var current = currentSettings()
        if state.guardEpisodeActive { current[Setting.sleepDisabled] = appliedSettings[Setting.sleepDisabled] }
        let release = ledgerRelease(ledger, current: current)
        let restored = release.restore[Setting.sleepDisabled] ?? current[Setting.sleepDisabled] ?? "0"
        let onMains: Bool
        switch source.current() {
        case .mains, .noBattery: onMains = true
        case .battery: onMains = false
        }
        return SleepRiskInput(lid: power.lidState(), restoredSleepDisabled: restored == "1",
                              onMains: onMains, externalDisplay: externalDisplay())
    }

    // MARK: Start-up

    /// Picks up where the daemon left off, using the saved state as is. If headless mode was on, its settings
    /// are applied again: a setting missing from the ledger is recorded now, one already there keeps its
    /// original value. If headless mode was off, nothing on the Mac is touched.
    func start() {
        defer { agent?.push(desired) }
        guard state.headlessMode else { return }
        let nextLedger = ledgerEngage(ledger, current: currentSettings(), applying: appliedSettings)
        if nextLedger != ledger {
            do {
                try store.saveLedger(nextLedger)
                ledger = nextLedger
            } catch {
                log("could not save ledger at start: \(error)")
            }
        }
        do { try ensureAutorestart() } catch { log("could not set autorestart: \(error)") }
        // The guard decides: awake on mains or above the threshold, the sleep sequence otherwise.
        evaluateGuard()
    }

    // MARK: System events

    /// Power-source changes, wakes and the 30-second tick all re-evaluate the battery guard,
    /// which also re-asserts the awake policy when it decides to stay awake.
    func systemEvent(_ event: SystemEvent) {
        switch event {
        case .agentConnected:
            agent?.push(desired)
        case .tick:
            evaluateGuard()
            // Keeps `cpu_load_percent` a load over the last tick rather than since the previous `status`.
            _ = stats?.sample()
        case .powerSourceChanged:
            evaluateGuard()
        case .didWake:
            evaluateGuard(didWake: true)
        }
    }

    // MARK: Status

    /// The status report. An active protection is `applied: false` with a reason
    /// while no agent is connected; `state_reset` is an in-memory flag.
    func statusReport() -> StatusReport {
        let sys = stats?.sample() ?? SystemSample(
            thermalState: SystemStatsMath.thermalStateName(ProcessInfo.processInfo.thermalState))
        let (src, statePct) = StatusReport.source(of: source.current())
        let pct = source.batteryPercent() ?? statePct
        let active = state.activeProtections
        let connected = agent?.agentConnected ?? false
        var prots: [Protection: StatusReport.ProtectionStatus] = [:]
        for p in Protection.allCases {
            let isActive = active.contains(p)
            var applied = false
            var reason: String? = nil
            if isActive {
                if !connected {
                    reason = "no agent connected"
                } else {
                    switch agentStates[p] {
                    case .applied(let r)?: applied = true; reason = r
                    case .notApplied(let r)?: reason = r
                    case nil: reason = "not yet reported by agent"
                    }
                }
            }
            prots[p] = .init(enabled: state.protections[p] ?? false, active: isActive, applied: applied, reason: reason)
        }
        // `cli` is left for the command line to fill; a disconnected agent's last version is not current.
        let versions = Versions(daemon: daemonVersion, agent: connected ? agentInfo?.version : nil,
                                homebrew: homebrewVersion())
        return StatusReport(
            headlessMode: state.headlessMode,
            protections: prots,
            powerSource: src,
            batteryPercent: pct,
            batteryHealthPercent: sys.batteryHealthPercent,
            batteryCycles: sys.batteryCycles,
            cpuLoadPercent: sys.cpuLoadPercent,
            memoryUsedBytes: sys.memoryUsedBytes,
            memoryTotalBytes: sys.memoryTotalBytes,
            temperatureC: sys.temperatureC,
            thermalState: sys.thermalState,
            lastGuardSleep: state.guardRecord.map { .init(at: $0.at, batteryPercent: $0.batteryPercent) },
            lowBatteryThreshold: state.lowBatteryThreshold,
            stateReset: stateReset,
            remoteAccess: remoteStatus,
            heartbeat: heartbeatStatus,
            hardware: hardware,
            versions: versions,
            versionSkew: versionSkew(versions, daemonUp: true, agentUp: connected),
            localHost: localHostName().flatMap { $0.isEmpty ? nil : "\($0).local" },
            localWebURL: webConsoleAddresses().first
        )
    }
}
