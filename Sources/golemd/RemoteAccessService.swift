import Foundation
import GolemCore
import GolemSystem

/// Brings Tailscale and pf in line with the desired remote access setting and works out the status.
/// Every call runs on `queue`, never the controller's; `done` is called there too.
final class RemoteAccessService: @unchecked Sendable {
    /// Shown when the closed rules could not be loaded.
    static let notBlocked = "remote login over Tailscale may not be blocked"

    let queue: DispatchQueue
    private let tailscale: TailscaleControlling
    private let filter: PacketFiltering
    private let webPort: UInt16
    private let log: (String) -> Void
    /// Called on `queue` with every run's closing status; `Daemon` copies it into the controller's cached status.
    var onStatus: ((RemoteAccessStatus) -> Void)?

    // Guarded by `lock`: the latest request, the replies waiting for the next run, and whether a run is
    // queued or running.
    private let lock = NSLock()
    private var latest: (desired: Bool, webConsoleEnabled: Bool)?
    private var waiting: [(RemoteAccessStatus) -> Void] = []
    private var busy = false

    init(tailscale: TailscaleControlling, filter: PacketFiltering, webPort: UInt16, queue: DispatchQueue,
         log: @escaping (String) -> Void = { _ in }) {
        self.tailscale = tailscale
        self.filter = filter
        self.webPort = webPort
        self.queue = queue
        self.log = log
    }

    /// Reads Tailscale's state on the service queue.
    func probe(done: @escaping @Sendable (TailscaleFacts) -> Void) {
        queue.async { [self] in done(tailscale.facts()) }
    }

    /// Probes, plans with `remotePlan`, runs the steps, probes again and reports `remoteStatus`, all on
    /// the service queue.
    ///
    /// Runs are serial. A request made while a run is going queues one follow-up run; later
    /// requests join it, and it uses the latest values asked for. So no request is dropped, a tick
    /// included, and `done` gets the status of the run that started after the request.
    func apply(desired: Bool, webConsoleEnabled: Bool, done: @escaping (RemoteAccessStatus) -> Void = { _ in }) {
        lock.lock()
        latest = (desired, webConsoleEnabled)
        waiting.append(done)
        let start = !busy
        busy = true
        lock.unlock()
        if start { queue.async { [self] in drain() } }
    }

    /// Runs until no request is left, one run per batch of requests.
    private func drain() {
        while true {
            lock.lock()
            guard let request = latest else {
                busy = false
                lock.unlock()
                return
            }
            latest = nil
            let replies = waiting
            waiting = []
            lock.unlock()

            let status = run(desired: request.desired, webConsoleEnabled: request.webConsoleEnabled)
            onStatus?(status)
            replies.forEach { $0(status) }
        }
    }

    /// `pfctl -E` once at daemon start, before the first run: pf state does not survive a reboot.
    func enableFilter() {
        queue.async { [self] in
            do { try filter.enable() } catch { log("remote access: enabling pf failed: \(error)") }
        }
    }

    /// One run; must be called on `queue`. At most five Tailscale calls (two reads, one write, two reads),
    /// each with its own 5 s limit, plus up to three `pfctl` calls.
    func run(desired: Bool, webConsoleEnabled: Bool) -> RemoteAccessStatus {
        dispatchPrecondition(condition: .onQueue(queue))
        var failures: [String] = []
        func attempt(_ what: String, orElse reason: String? = nil, _ body: () throws -> Void) {
            do { try body() } catch {
                log("remote access: \(what) failed: \(error)")
                failures.append(reason ?? (error as? TailscaleError)?.reason ?? String(describing: error))
            }
        }

        let facts = tailscale.facts()
        for step in remotePlan(desired: desired, facts: facts, webConsoleEnabled: webConsoleEnabled) {
            switch step {
            case .loadRules(let open):
                attempt("loading pf rules", orElse: open ? nil : Self.notBlocked) { try filter.load(pfRules(open: open)) }
            case .openServe:
                attempt("tailscale serve") { try tailscale.openServe(toLocalPort: webPort) }
            case .closeServe:
                attempt("tailscale serve off") { try tailscale.closeServe() }
            }
        }
        // pf state does not survive a reboot, and someone may have run `pfctl -d`.
        attempt("enabling pf", orElse: desired ? nil : Self.notBlocked) {
            if try !filter.isEnabled() { try filter.enable() }
        }

        let closing = tailscale.facts()
        return remoteStatus(on: desired, facts: closing, webConsoleEnabled: webConsoleEnabled,
                            failure: failures.first ?? closing.readFailure)
    }
}
