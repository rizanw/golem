import Foundation
import HeadlessCore

/// The agent's request connection to the daemon, behind a protocol so tests use a fake.
protocol DaemonLink: AnyObject {
    func send(_ request: Request) throws -> Response
}

enum AgentError: Error, Equatable, CustomStringConvertible {
    case daemon(IPCError)
    case unexpectedReply

    var description: String {
        switch self {
        case .daemon(let e): "headlessd refused: \(e)"
        case .unexpectedReply: "unexpected reply from headlessd"
        }
    }
}

/// Makes the three devices match the daemon's `Desired`, and puts them back afterwards.
/// Not thread-safe; the agent runs it on one serial queue.
final class Reconciler {
    let drivers: [Protection: ProtectionDriver]
    let log: (String) -> Void

    /// Protections whose driver engaged successfully.
    private(set) var engaged: Set<Protection> = []
    /// What was last reported to the daemon in `agentState`.
    private(set) var states: [Protection: AppliedState] = [:]
    private(set) var last: Desired?
    /// Snapshots this agent restored and cleared at the daemon. An older `Desired` already on the
    /// subscribe connection may still carry them; they are ignored until a `Desired` without them arrives.
    private var cleared: Set<Protection> = []

    init(drivers: [Protection: ProtectionDriver], log: @escaping (String) -> Void = { _ in }) {
        self.drivers = drivers
        self.log = log
    }

    /// Runs the steps from `plan`. A stored snapshot of an inactive Protection this agent has not engaged
    /// (left by an earlier agent, or by a mode change while no agent was connected) is restored too,
    /// so the device is never left protected. Throws when the daemon cannot be reached; the caller reconnects.
    func apply(_ d: Desired, link: DaemonLink) throws {
        last = d
        cleared = cleared.filter { d.snapshots[$0] != nil && !d.active.contains($0) }
        var snapshots = d.snapshots
        for p in cleared { snapshots[p] = nil }
        let leftover = Set(snapshots.keys).subtracting(d.active)
        let steps = plan(desired: Desired(active: d.active, snapshots: snapshots), engaged: engaged.union(leftover))
        for step in steps {
            switch step {
            case .capture(let p):
                // Persisted by the daemon before the device is touched.
                let s = drivers[p]?.capture()
                try expectOK(link.send(.snapshot(p, s)))
                snapshots[p] = s
            case .engage(let p):
                engage(p)
                if snapshots[p] == nil { snapshots[p] = try lateCapture(p, link: link) }
                try sendState(link)
            case .restore(let p):
                drivers[p]?.restore(snapshots[p])
                engaged.remove(p)
                states[p] = nil
                // A restore the device could not take yet keeps the stored snapshot, so it survives an agent
                // restart or reboot; a later pass retries it as a leftover.
                if drivers[p]?.restorePending != true, snapshots[p] != nil || d.snapshots[p] != nil {
                    try expectOK(link.send(.snapshot(p, nil)))
                    cleared.insert(p)
                }
                try sendState(link)
            }
        }
    }

    /// Wake, lid change or a driver's change report: engage active Protections again (all, or `only`),
    /// since the system or another program may have reset the device.
    func reapply(only: Set<Protection>? = nil, link: DaemonLink) throws {
        guard let d = last else { return }
        for p in Protection.allCases where engaged.contains(p) && d.active.contains(p) && only?.contains(p) != false {
            if d.snapshots[p] == nil { _ = try lateCapture(p, link: link) }
            engage(p)
        }
        try sendState(link)
        // Retries any Protection whose engage failed earlier.
        try apply(d, link: link)
    }

    /// A device that could not be read at capture time (the built-in display with the lid closed) is
    /// captured once it can be, and the snapshot sent to the daemon to persist.
    private func lateCapture(_ p: Protection, link: DaemonLink) throws -> Snapshot? {
        guard let s = drivers[p]?.capture() else { return nil }
        try expectOK(link.send(.snapshot(p, s)))
        return s
    }

    private func engage(_ p: Protection) {
        guard let driver = drivers[p] else {
            engaged.remove(p)
            states[p] = .notApplied(reason: "no driver for \(p.rawValue)")
            return
        }
        do {
            try driver.engage()
            engaged.insert(p)
            states[p] = .applied(reason: nil)
        } catch let n as NothingToEngage {
            engaged.insert(p)
            states[p] = .applied(reason: n.reason)
        } catch {
            engaged.remove(p)
            states[p] = .notApplied(reason: "\(error)")
            log("\(p.rawValue): \(error)")
        }
    }

    /// Sends the current `agentState`; used after a reconnect, since the daemon keeps it only in memory.
    func report(link: DaemonLink) throws {
        try sendState(link)
    }

    private func sendState(_ link: DaemonLink) throws {
        try expectOK(link.send(.agentState(states)))
    }

    private func expectOK(_ r: Response) throws {
        switch r {
        case .ok: return
        case .error(let e): throw AgentError.daemon(e)
        default: throw AgentError.unexpectedReply
        }
    }
}
