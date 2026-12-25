import Foundation
import GolemCore
import GolemSystem

/// Wires the controller to the socket server, power-source and wake notifications and the 30-second tick.
/// Everything runs on `queue`, the controller's serial queue.
final class Daemon: @unchecked Sendable {
    static let tickInterval: TimeInterval = 30

    let queue: DispatchQueue
    let controller: Controller
    let server: IPCServer
    let web: WebServer
    let sampler: ActivitySampler
    let remote: RemoteAccessService
    let heartbeat: HeartbeatService
    let log: (String) -> Void
    let source: PowerSourcing
    let wake: WakeNotifying
    let tickInterval: TimeInterval
    private var timer: DispatchSourceTimer?

    init(store: StateStoring, power: PowerControlling, source: PowerSourcing, wake: WakeNotifying,
         socketPath: String = IPCServer.defaultPath, queue: DispatchQueue,
         now: @escaping () -> Date = Date.init, externalDisplay: @escaping () -> Bool = { false },
         stats: SystemStatsProviding? = nil, tickInterval: TimeInterval = Daemon.tickInterval,
         webPort: UInt16 = WebServer.port, sampler: ActivitySampler? = nil,
         tailscale: TailscaleControlling, filter: PacketFiltering,
         remoteQueue: DispatchQueue = DispatchQueue(label: "golemd.remote"),
         heartbeatClient: HeartbeatSending = HeartbeatClient(),
         heartbeatQueue: DispatchQueue = DispatchQueue(label: "golemd.heartbeat"),
         heartbeatTimer: HeartbeatTimer? = nil,
         log: @escaping (String) -> Void = { FileHandle.standardError.write(Data(("golemd: " + $0 + "\n").utf8)) }) {
        self.queue = queue
        self.source = source
        self.wake = wake
        self.tickInterval = tickInterval
        self.log = log
        server = IPCServer(path: socketPath, queue: queue, log: log)
        controller = Controller(store: store, power: power, source: source, agent: server, queue: queue,
                                now: now, externalDisplay: externalDisplay, stats: stats, log: log)
        server.controller = controller
        // The lists are read on the sampler's own queue, never the controller's.
        let sampler = sampler ?? ActivitySampler(reader: ProcessReader(), catalog: LaunchdCatalog(), frontPages: FrontPageClient())
        self.sampler = sampler
        web = WebServer(controller: controller, sampler: sampler, queue: queue, clock: now, port: webPort, log: log)
        remote = RemoteAccessService(tailscale: tailscale, filter: filter, webPort: webPort,
                                     queue: remoteQueue, log: log)
        let controller = controller
        remote.onStatus = { s in queue.async { controller.remoteStatus = s } }
        controller.remote = remote
        controller.webConsoleEnabled = { [weak web] in web?.boundPort != nil }
        // The heartbeat sender runs on its own queue; nothing on `queue` ever waits on it.
        heartbeat = HeartbeatService(client: heartbeatClient,
                                     timer: heartbeatTimer ?? DispatchHeartbeatTimer(queue: heartbeatQueue),
                                     queue: heartbeatQueue, now: now, log: log)
        heartbeat.onSuccess = { at, gen in queue.async { controller.heartbeatSucceeded(at: at, generation: gen) } }
        let heartbeat = heartbeat
        controller.heartbeat = heartbeat
        controller.onHeartbeatChanged = { url, gen in heartbeat.configure(url: url, generation: gen) }
        controller.onPasswordChanged = { [weak self] r in
            defer { self?.reconcileRemote() }
            try self?.web.passwordChanged(r)
        }
    }

    /// Queues a remote access run with the stored setting. Must be called on `queue`: the setting and
    /// whether the web console listens are read here, so a port that could not be bound is never published.
    func reconcileRemote() {
        dispatchPrecondition(condition: .onQueue(queue))
        remote.apply(desired: controller.state.remoteAccess, webConsoleEnabled: web.boundPort != nil)
    }

    /// The 30-second tick: the battery guard, then a remote access run (never skipped).
    func tick() {
        dispatchPrecondition(condition: .onQueue(queue))
        controller.systemEvent(.tick)
        reconcileRemote()
    }

    /// Must be called on `queue`. Re-applies headless mode before the socket accepts anything.
    func start() throws {
        dispatchPrecondition(condition: .onQueue(queue))
        controller.start()
        // No owner password, no listener. A bind failure is logged; headless mode keeps working.
        if let record = controller.store.loadPassword() {
            do { try web.start(record: record) } catch { log("web console not started: \(error)") }
        }
        // pf state does not survive a reboot, so enable it again, then restore the stored remote access setting.
        remote.enableFilter()
        reconcileRemote()
        try server.start()
        let q = queue
        source.observe { [unowned self] in
            q.async { self.controller.systemEvent(.powerSourceChanged) }
        }
        // When a URL is saved, a heartbeat goes out at once at start.
        heartbeat.configure(url: controller.heartbeatURL, generation: controller.heartbeatGeneration)
        wake.observeWake(on: queue) { [weak self] in
            self?.controller.systemEvent(.didWake)
            self?.heartbeat.wake()
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + tickInterval, repeating: tickInterval, leeway: .seconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
        heartbeat.stop()
        web.stop()
        server.stop()
    }
}
