import Foundation

/// launchd's process number; it holds sockets for services it starts on demand.
public let launchdPid: Int32 = 1

/// The holder text for a port only launchd holds.
public let serviceManagerHolderName = "macOS service manager (launchd)"

extension RawSocket {
    /// A listening port: TCP in the listen state, or UDP with a local port and no remote port.
    public var isListening: Bool {
        guard localPort != 0 else { return false }
        switch proto {
        case .tcp: return listening
        case .udp: return remotePort == 0
        }
    }

    public var portKey: PortKey { PortKey(proto: proto, port: localPort) }
}

extension GroupKey {
    /// The app group's name: the app's name without `.app`, or the service label.
    public var displayName: String {
        switch self {
        case .app(let path):
            let last = path.split(separator: "/").last.map(String.init) ?? path
            return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
        case .service(let label):
            return label
        }
    }
}

/// The listening ports of one process, for its row; IPv4 and IPv6 merged, sorted.
public func listeningPorts(_ sockets: [RawSocket]) -> [PortRef] {
    Set(sockets.filter(\.isListening).map(\.portKey))
        .sorted { ($0.port, $0.proto.rawValue) < ($1.port, $1.proto.rawValue) }
        .map { PortRef(port: $0.port, proto: $0.proto) }
}

private enum Holder: Hashable {
    case group(GroupKey)
    case process(Int32)
    case serviceManager
}

/// Turns sockets into listening port rows, one per protocol, port and holder.
///
/// - `sockets`: what the reader saw per process number; a process whose sockets could not be read is absent.
/// - `kernelPorts`: the kernel table; a port no process was seen holding gets an unknown holder.
/// - `groups`: from `groupKeys`. The holder is the app group, else the process.
///
/// The system rule is never consulted. When launchd and a service hold the same socket
/// (same `soi_so`), only the service is shown; a port only launchd holds gets no link.
public func portRows(
    processes: [RawProcess],
    sockets: [Int32: [RawSocket]],
    kernelPorts: Set<PortKey>,
    groups: [Int32: GroupKey]
) -> [PortRow] {
    let byPid = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })

    // Sockets that a running service holds, so launchd's copy of them is dropped.
    // Keyed by port too, so a reused kernel address on another port never hides one.
    struct SocketID: Hashable { let so: UInt64; let key: PortKey }
    var heldByService: Set<SocketID> = []
    for (pid, list) in sockets where pid != launchdPid {
        for s in list where s.isListening { heldByService.insert(SocketID(so: s.soiSo, key: s.portKey)) }
    }

    struct Bucket { var loopbackOnly = true; var pids: Set<Int32> = [] }
    var buckets: [PortKey: [Holder: Bucket]] = [:]
    for (pid, list) in sockets {
        for s in list where s.isListening {
            if pid == launchdPid && heldByService.contains(SocketID(so: s.soiSo, key: s.portKey)) { continue }
            let holder: Holder = if pid == launchdPid { .serviceManager }
                else if let g = groups[pid] { .group(g) }
                else { .process(pid) }
            var b = buckets[s.portKey, default: [:]][holder, default: Bucket()]
            b.loopbackOnly = b.loopbackOnly && s.loopback
            b.pids.insert(pid)
            buckets[s.portKey, default: [:]][holder] = b
        }
    }

    var rows: [PortRow] = []
    for (key, holders) in buckets {
        for (holder, b) in holders {
            let reach: PortReach = b.loopbackOnly ? .local : .network
            switch holder {
            case .serviceManager:
                rows.append(PortRow(port: key.port, proto: key.proto, reach: reach,
                                    holderName: serviceManagerHolderName, holderKind: .serviceManager,
                                    pid: nil, startedAt: nil))
            case .group, .process:
                // Link to the longest-running process holding the port; ties go to the lower number.
                let oldest = b.pids.compactMap { byPid[$0] }
                    .min { ($0.startedAt, $0.pid) < ($1.startedAt, $1.pid) }
                let name: String? = switch holder {
                case .group(let g): g.displayName
                case .process(let pid): byPid[pid]?.name
                case .serviceManager: nil
                }
                rows.append(PortRow(port: key.port, proto: key.proto, reach: reach,
                                    holderName: name, holderKind: name == nil ? .unknown : .process,
                                    pid: oldest?.pid, startedAt: oldest?.startedAt))
            }
        }
    }

    for key in kernelPorts where buckets[key] == nil {
        rows.append(PortRow(port: key.port, proto: key.proto, reach: nil, holderName: nil,
                            holderKind: .unknown, pid: nil, startedAt: nil))
    }

    return rows.sorted {
        ($0.port, $0.proto.rawValue, $0.holderName ?? "", $0.pid ?? -1)
            < ($1.port, $1.proto.rawValue, $1.holderName ?? "", $1.pid ?? -1)
    }
}
