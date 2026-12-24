import Foundation
import IOKit.hid
import GolemCore
import GolemSystem

extension IPCClient: DaemonLink {}

/// Lid open/close events, behind a protocol so tests can fire them.
protocol LidNotifying: AnyObject {
    /// Calls `handler` on `queue` each time the lid opens or closes.
    func observeLid(on queue: DispatchQueue, _ handler: @escaping () -> Void)
}

/// Polls `AppleClamshellState` (the same value `PowerControl.lidState` reads) and reports each change.
final class ClamshellPoller: LidNotifying, @unchecked Sendable {
    let interval: TimeInterval
    private let read: () -> LidState
    private var timer: DispatchSourceTimer?

    init(interval: TimeInterval = 2, read: @escaping () -> LidState = { PowerControl().lidState() }) {
        self.interval = interval
        self.read = read
    }

    func observeLid(on queue: DispatchQueue, _ handler: @escaping () -> Void) {
        guard timer == nil else { return }
        var lastState = read()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
        t.setEventHandler { [read] in
            let now = read()
            if now != lastState {
                lastState = now
                handler()
            }
        }
        t.resume()
        timer = t
    }
}

/// The agent that runs in the owner's login session. It keeps two connections to the daemon: a request
/// connection for `agentHello`, `snapshot` and `agentState`, and a subscribe connection on which the daemon
/// pushes `Desired`. If either fails, both are closed and it reconnects after `retryInterval` (2 seconds by
/// default), so a daemon restart never needs the agent restarted.
final class Agent: @unchecked Sendable {
    let path: String
    let retryInterval: TimeInterval
    let queue: DispatchQueue
    let reconciler: Reconciler
    let info: () -> AgentInfo
    /// Whether Input Monitoring is granted now, read every `accessInterval`; nil never polls.
    let access: (() -> Bool)?
    let accessInterval: TimeInterval
    let log: (String) -> Void

    // Read and written only on `queue`.
    private var request: IPCClient?
    private var subscription: IPCClient?
    private var stopped = false
    /// Set on each new session, because the daemon may have restarted and forgotten the last `agentState`.
    private var needsReport = false
    /// The Input Monitoring value in the last hello, so a change is sent once.
    private var reportedAccess: Bool?
    private var accessTimer: DispatchSourceTimer?
    private var wake: WakeNotifying?
    private var lid: LidNotifying?

    init(path: String = IPCClient.defaultPath, retryInterval: TimeInterval = 2,
         queue: DispatchQueue = DispatchQueue(label: "golem-agent.reconcile"),
         drivers: [Protection: ProtectionDriver],
         info: @escaping () -> AgentInfo = Agent.currentInfo,
         access: (() -> Bool)? = nil, accessInterval: TimeInterval = 2,
         log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("golem-agent: " + $0 + "\n").utf8)) }) {
        self.path = path
        self.retryInterval = retryInterval
        self.queue = queue
        self.reconciler = Reconciler(drivers: drivers, log: log)
        self.info = info
        self.access = access
        self.accessInterval = accessInterval
        self.log = log
    }

    static func currentInfo() -> AgentInfo {
        AgentInfo(uid: getuid(),
                  inputMonitoringGranted: HIDSeizer.accessGranted(),
                  hardware: HardwareReader().read(),
                  version: GolemVersion.current)
    }

    /// Starts the connection thread, and re-engages protections after wake, on a lid change and whenever
    /// a driver reports that its device changed.
    func start(wake: WakeNotifying? = nil, lid: LidNotifying? = nil) {
        queue.sync {
            self.wake = wake
            self.lid = lid
        }
        wake?.observeWake(on: queue) { [weak self] in self?.reapply() }
        lid?.observeLid(on: queue) { [weak self] in self?.reapply() }
        for (p, driver) in reconciler.drivers {
            let q = queue
            driver.observeChanges { [weak self] in
                guard let self else { return }
                q.async { self.reapply(only: [p]) }
            }
        }
        startAccessTimer()
        let t = Thread { [self] in connectLoop() }
        t.name = "golem-agent.connection"
        t.start()
    }

    /// Ends the connection thread. Used by tests.
    func stop() {
        queue.sync {
            stopped = true
            accessTimer?.cancel()
            accessTimer = nil
            subscription?.shutdown()
        }
    }

    /// The owner can grant or revoke Input Monitoring at any time, and macOS sends no notice of it.
    private func startAccessTimer() {
        guard let access else { return }
        queue.sync {
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + accessInterval, repeating: accessInterval, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.accessChecked(access()) }
            t.resume()
            accessTimer = t
        }
    }

    /// Sends a new hello when the permission changed, and retries the input protection once it is granted.
    private func accessChecked(_ granted: Bool) {
        guard let link = request, granted != reportedAccess else { return }
        do {
            let hello = info()
            switch try link.send(.agentHello(hello)) {
            case .desired: break
            case .error(let e): throw AgentError.daemon(e)
            default: throw AgentError.unexpectedReply
            }
            reportedAccess = hello.inputMonitoringGranted
        } catch { return drop(error) }
        if reportedAccess == true { reapply(only: [.input]) }
    }

    var connected: Bool { queue.sync { request != nil } }

    private func connectLoop() {
        while !queue.sync(execute: { stopped }) {
            do {
                try session()
            } catch {
                if !queue.sync(execute: { stopped }) { log("\(error); retrying in \(Int(retryInterval))s") }
            }
            queue.sync {
                request = nil
                subscription = nil
            }
            if queue.sync(execute: { stopped }) { return }
            Thread.sleep(forTimeInterval: retryInterval)
        }
    }

    /// One connected session. It never returns normally; it throws when either connection ends.
    private func session() throws {
        let req = try IPCClient(path: path)
        let hello = info()
        switch try req.send(.agentHello(hello)) {
        case .desired: break
        case .error(let e): throw AgentError.daemon(e)
        default: throw AgentError.unexpectedReply
        }
        let sub = try IPCClient(path: path)
        try queue.sync {
            if stopped { throw IPCClientError.closed }
            request = req
            subscription = sub
            needsReport = true
            reportedAccess = hello.inputMonitoringGranted
        }
        var next = try sub.subscribe()
        while true {
            switch next {
            case .desired(let d): queue.async { [self] in reconcile(d) }
            case .error(let e): throw AgentError.daemon(e)
            default: throw AgentError.unexpectedReply
            }
            next = try sub.receive()
        }
    }

    private func reconcile(_ d: Desired) {
        guard let link = request else { return }
        do {
            try reconciler.apply(d, link: link)
            if needsReport {
                try reconciler.report(link: link)
                needsReport = false
            }
        } catch { drop(error) }
    }

    private func reapply(only: Set<Protection>? = nil) {
        guard let link = request else { return }
        do { try reconciler.reapply(only: only, link: link) } catch { drop(error) }
    }

    /// A failed request closes both connections. The connection thread then reconnects, and the daemon
    /// sends the current `Desired` again on the new subscribe connection.
    private func drop(_ error: Error) {
        log("lost golemd: \(error)")
        request = nil
        subscription?.shutdown()
    }
}
