import Foundation
import GolemCore
import GolemSystem

enum ActivityList: Sendable { case processes, ports }

/// One shared, recent sample of processes and listening ports, gathered on request.
///
/// Runs on its own serial queue, never the controller's. There is no timer: with no request
/// there is no gathering. One sample feeds both lists.
final class ActivitySampler: @unchecked Sendable {
    let queue = DispatchQueue(label: "golemd.activity-sampler", qos: .utility)

    private let reader: ProcessReading
    private let catalog: LaunchdCataloging
    private let clock: () -> Date
    private let cores: Int
    /// Finds out which ports hold a web app; `nil` asks no port.
    private let webApps: WebAppChecker?

    init(reader: ProcessReading, catalog: LaunchdCataloging, clock: @escaping () -> Date = Date.init,
         cores: Int = ProcessInfo.processInfo.activeProcessorCount, frontPages: FrontPageAsking? = nil) {
        self.reader = reader
        self.catalog = catalog
        self.clock = clock
        self.cores = max(cores, 1)
        webApps = frontPages.map { [queue] in WebAppChecker(client: $0, queue: queue, clock: clock) }
    }

    /// A sample younger than this is reused, with its encoded bytes.
    static let reuseFor: TimeInterval = 1.5
    /// A processor-time counter older than this gives `measuring`, not a long average.
    static let counterMaxAge: TimeInterval = 10

    /// The last sample, encoded once; only `age_ms` changes per reply.
    private var cached: Encoded?
    /// Processor time per process at the last sample, keyed by number and start time.
    private var counters: [CounterKey: UInt64] = [:]
    private var countersAt: Date?
    /// How many samples were gathered; tests read it.
    private(set) var reads = 0

    /// Answers one list request on the sampler's queue; `done` is called there.
    ///
    /// The sample is reused when under 1.5 s old, or when it was finished after this request
    /// arrived: requests that wait during a read share its result.
    func reply(_ list: ActivityList, done: @escaping @Sendable (HTTPResponse) -> Void) {
        let asked = clock()
        queue.async { [self] in
            let enc: Encoded
            if let c = cached, c.finishedAt >= asked || clock().timeIntervalSince(c.at) < Self.reuseFor {
                enc = c
            } else {
                enc = Encoded(takeSample(), finishedAt: clock())
                cached = enc
            }
            done(enc.response(list, ageMs: max(0, Int((clock().timeIntervalSince(enc.at) * 1000).rounded()))))
            // After the reply, and only for the ports list: no port is asked unless someone looks at it.
            if list == .ports, let rows = enc.portRows { webApps?.check(rows) }
        }
    }

    // MARK: Sampling (on `queue`)

    /// One gathered sample. A list that could not be read carries its reason instead.
    struct Sample {
        var at: Date
        var processes: Result<[ProcessRow], ListError>
        var ports: Result<[PortRow], ListError>
    }

    struct ListError: Error, Equatable { var reason: String }

    func takeSample() -> Sample {
        dispatchPrecondition(condition: .onQueue(queue))
        let at = clock()
        let procs: [RawProcess]
        do {
            procs = try reader.processes()
        } catch {
            // Without the process list neither view can be trusted.
            let e = ListError(reason: "Cannot read the list of processes: \(error)")
            return Sample(at: at, processes: .failure(e), ports: .failure(e))
        }

        reads += 1
        let cpu = processorUse(procs, at: at)
        let labels = catalog.labels(forUsers: Set(procs.map(\.uid)))
        let groups = groupKeys(procs, labels: labels)
        var sockets: [Int32: [RawSocket]] = [:]
        for p in procs {
            if let s = reader.sockets(of: p.pid) { sockets[p.pid] = s }
        }

        let rows = procs.map { p in
            ProcessRow(
                pid: p.pid, startedAt: p.startedAt, name: p.name, path: p.path, user: p.user,
                cpuPercent: cpu[p.pid]?.percent, cpuState: cpu[p.pid]?.state ?? .unknown,
                memoryBytes: p.memoryBytes,
                ports: sockets[p.pid].map(listeningPorts),
                group: groups[p.pid].map(Self.groupRef),
                system: isSystemProcess(path: p.path, pid: p.pid))
        }.sorted { $0.pid < $1.pid }

        let ports: Result<[PortRow], ListError>
        do {
            let kernel = try reader.openPorts()
            ports = .success(portRows(processes: procs, sockets: sockets, kernelPorts: kernel, groups: groups).map {
                var row = $0
                row.web = webApps?.answer(for: row)
                return row
            })
        } catch {
            // A partial list could make a used port look free, so none is sent.
            ports = .failure(ListError(reason: "Cannot read the kernel's port table: \(error)"))
        }
        return Sample(at: at, processes: .success(rows), ports: ports)
    }

    static func groupRef(_ g: GroupKey) -> ProcessGroupRef {
        let kind: ProcessGroupRef.Kind = switch g {
        case .app: .app
        case .service: .service
        }
        return ProcessGroupRef(key: g.wireKey, name: g.displayName, kind: kind)
    }

    // MARK: Processor use

    struct CounterKey: Hashable { var pid: Int32; var startedAt: Date }

    /// Processor time since the previous sample ÷ (elapsed time × logical cores), as a percentage.
    /// `measuring` with no earlier counter for the same number and start time, or one over 10 s old;
    /// `unknown` when the time cannot be read. Never invented: measured values are 0…100.
    func processorUse(_ procs: [RawProcess], at: Date) -> [Int32: (percent: Double?, state: CPUState)] {
        let elapsed = countersAt.map { at.timeIntervalSince($0) } ?? 0
        let usable = elapsed > 0 && elapsed <= Self.counterMaxAge
        var next: [CounterKey: UInt64] = [:]
        var out: [Int32: (percent: Double?, state: CPUState)] = [:]
        for p in procs {
            guard let ns = p.cpuTimeNs else { out[p.pid] = (nil, .unknown); continue }
            let key = CounterKey(pid: p.pid, startedAt: p.startedAt)
            next[key] = ns
            guard usable, let before = counters[key], ns >= before else { out[p.pid] = (nil, .measuring); continue }
            let share = Double(ns - before) / (elapsed * 1e9 * Double(cores)) * 100
            out[p.pid] = ((min(max(share, 0), 100) * 10).rounded() / 10, .measured)
        }
        counters = next
        countersAt = at
        return out
    }

    // MARK: Replies

    /// A sample's two lists, each encoded once: the row array, or the whole 503 reply.
    enum Body { case rows(Data), failed(HTTPResponse) }

    struct Encoded {
        var at: Date
        var finishedAt: Date
        var processes: Body
        var ports: Body
        /// The rows behind `ports`; `nil` when they could not be read.
        var portRows: [PortRow]?

        init(_ s: Sample, finishedAt: Date) {
            at = s.at
            self.finishedAt = finishedAt
            let enc = WireJSON.encoder()
            func body<T: Encodable>(_ r: Result<T, ListError>) -> Body {
                switch r {
                case .success(let rows):
                    if let d = try? enc.encode(rows) { return .rows(d) }
                    return .failed(WebServer.json(500, APIError(error: "cannot encode the list")))
                case .failure(let e):
                    return .failed(WebServer.json(503, APIError(error: e.reason)))
                }
            }
            processes = body(s.processes)
            ports = body(s.ports)
            portRows = try? s.ports.get()
        }

        /// `{"age_ms":…,"at":…,"<list>":[…]}`, keys sorted like `WireJSON.encoder()`.
        func response(_ list: ActivityList, ageMs: Int) -> HTTPResponse {
            let (key, r) = switch list {
            case .processes: ("processes", processes)
            case .ports: ("ports", ports)
            }
            switch r {
            case .failed(let failed): return failed
            case .rows(let rows):
                let atJSON = (try? WireJSON.encoder().encode(at)) ?? Data("null".utf8)
                var body = Data("{\"age_ms\":\(ageMs),\"at\":".utf8)
                body.append(atJSON)
                body.append(Data(",\"\(key)\":".utf8))
                body.append(rows)
                body.append(Data("}".utf8))
                return HTTPResponse(status: 200, headers: [("Content-Type", "application/json")], body: body)
            }
        }
    }
}
