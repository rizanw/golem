import Foundation
import GolemCore

/// Decides which ports to ask for a front page and when, and keeps the answers. Used only on `queue`.
///
/// It has no timer: each request for the ports list starts the checks that are due, and a later list
/// carries their answers.
final class WebAppChecker: @unchecked Sendable {
    /// macOS sharing services, never web apps: SSH, file sharing (SMB, AFP) and Screen Sharing.
    static let systemPorts: Set<UInt16> = [22, 445, 548, 5900]
    /// The usual ports of databases and message services, which may log or count a stray request.
    static let skippedPorts: Set<UInt16> = [1433, 1521, 3306, 5432, 5672, 6379, 9092, 11211, 27017]
    /// How long a port without a web app is left alone, longer each time; the last one repeats.
    static let waits: [TimeInterval] = [5, 10, 20, 40, 60]
    static let maxRunning = 8
    /// A port that opens while someone looks at the list is left alone this long: the temporary ports of a
    /// test run come and go within seconds, and a stray request could break the test.
    static let settleFor: TimeInterval = 3
    /// With no list requested for this long, every port is asked again: behind Docker one process holds
    /// the ports of all containers, so an unchanged holder proves little after a while. The old answers
    /// stay until the new ones arrive, so links do not vanish and return when the owner comes back.
    static let recheckAfter: TimeInterval = 60

    private struct Holder: Hashable {
        var pid: Int32?
        var startedAt: Date?
        init(_ r: PortRow) { pid = r.pid; startedAt = r.startedAt }
    }

    private struct Entry {
        var id: Int
        let holders: Set<Holder>
        var web: Bool?
        /// Known to be a web app since the last long pause, so not asked again.
        var settled = false
        var misses = 0
        var dueAt: Date
    }

    private let client: FrontPageAsking
    private let queue: DispatchQueue
    private let clock: () -> Date
    private var entries: [UInt16: Entry] = [:]
    /// Ports with a check in flight, kept apart from `entries` so a forgotten port is not asked twice at once.
    private var running: Set<UInt16> = []
    private var listedAt: Date?
    private var nextID = 0

    init(client: FrontPageAsking, queue: DispatchQueue, clock: @escaping () -> Date) {
        self.client = client
        self.queue = queue
        self.clock = clock
    }

    static func mayAsk(_ r: PortRow) -> Bool {
        r.proto == .tcp && r.reach != nil && r.port != WebServer.port
            && !systemPorts.contains(r.port) && !skippedPorts.contains(r.port)
    }

    /// What is known about the row's port; `nil` when it was never asked or has not answered yet.
    func answer(for row: PortRow) -> Bool? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard Self.mayAsk(row), let e = entries[row.port], e.holders.contains(Holder(row)) else { return nil }
        return e.web
    }

    /// Takes the ports now listed, forgets those that changed, and starts the checks that are due.
    func check(_ rows: [PortRow]) {
        dispatchPrecondition(condition: .onQueue(queue))
        let now = clock()
        let paused = listedAt.map { now.timeIntervalSince($0) > Self.recheckAfter } ?? false
        let firstLook = listedAt == nil || paused
        listedAt = now

        var listed: [UInt16: Set<Holder>] = [:]
        for r in rows where Self.mayAsk(r) { listed[r.port, default: []].insert(Holder(r)) }
        entries = entries.filter { listed[$0.key] == $0.value.holders }
        if paused {
            for port in entries.keys {
                nextID += 1   // an answer still on its way is from before the pause
                entries[port]?.id = nextID
                entries[port]?.settled = false
                entries[port]?.misses = 0
                entries[port]?.dueAt = now
            }
        }
        for (port, holders) in listed where entries[port] == nil {
            nextID += 1
            entries[port] = Entry(id: nextID, holders: holders, dueAt: firstLook ? now : now.addingTimeInterval(Self.settleFor))
        }

        let due = entries.filter { !$0.value.settled && $0.value.dueAt <= now && !running.contains($0.key) }
            .sorted { ($0.value.dueAt, $0.key) < ($1.value.dueAt, $1.key) }
        for (port, entry) in due.prefix(max(0, Self.maxRunning - running.count)) {
            running.insert(port)
            client.ask(port: port) { [weak self, queue] web in
                queue.async { [weak self] in self?.answered(port, id: entry.id, web: web) }
            }
        }
    }

    private func answered(_ port: UInt16, id: Int, web: Bool) {
        running.remove(port)
        // The port was let go or changed hands meanwhile: the answer is about something else.
        guard var e = entries[port], e.id == id else { return }
        e.web = web
        e.settled = web
        if !web {
            e.dueAt = clock().addingTimeInterval(Self.waits[min(e.misses, Self.waits.count - 1)])
            e.misses += 1
        }
        entries[port] = e
    }
}
