import Foundation

// Raw facts from the process and socket reader, and the two list replies of the web console
// (`GET /api/processes`, `GET /api/ports`). Replies use snake_case keys and write unknown values
// as explicit `null`; encode them with `WireJSON.encoder()`.
//
// Nothing here carries a process's arguments or environment: `RawProcess` has no field for
// them, so no reply can leak them.

// MARK: - Raw facts

/// One running process as the reader saw it. Optional fields are reads that failed.
public struct RawProcess: Equatable, Sendable {
    public var pid: Int32
    public var parentPid: Int32
    public var uid: UInt32
    public var user: String?
    public var hasTerminal: Bool
    public var startedAt: Date
    /// Program location; `nil` for `kernel_task` or a failed read.
    public var path: String?
    /// `pbi_name`, used as the name when there is no path.
    public var bsdName: String
    /// Processor time spent so far, in nanoseconds (already converted from mach ticks).
    public var cpuTimeNs: UInt64?
    /// `ri_phys_footprint`.
    public var memoryBytes: UInt64?

    public init(
        pid: Int32, parentPid: Int32, uid: UInt32, user: String?, hasTerminal: Bool,
        startedAt: Date, path: String?, bsdName: String, cpuTimeNs: UInt64?, memoryBytes: UInt64?
    ) {
        self.pid = pid
        self.parentPid = parentPid
        self.uid = uid
        self.user = user
        self.hasTerminal = hasTerminal
        self.startedAt = startedAt
        self.path = path
        self.bsdName = bsdName
        self.cpuTimeNs = cpuTimeNs
        self.memoryBytes = memoryBytes
    }

    /// The last part of the path, else `pbi_name`.
    public var name: String {
        if let path, let last = path.split(separator: "/").last { return String(last) }
        return bsdName
    }
}

public enum PortProtocol: String, Codable, Hashable, Sendable, CaseIterable { case tcp, udp }

/// One open socket of a process.
public struct RawSocket: Equatable, Sendable {
    /// The kernel socket address (`soi_so`); equal when two processes share one socket.
    public var soiSo: UInt64
    public var proto: PortProtocol
    public var localPort: UInt16
    /// 0 when the socket has no remote end.
    public var remotePort: UInt16
    /// TCP only.
    public var listening: Bool
    /// The local address is `127.0.0.0/8` or `::1`.
    public var loopback: Bool

    public init(soiSo: UInt64, proto: PortProtocol, localPort: UInt16, remotePort: UInt16, listening: Bool, loopback: Bool) {
        self.soiSo = soiSo
        self.proto = proto
        self.localPort = localPort
        self.remotePort = remotePort
        self.listening = listening
        self.loopback = loopback
    }
}

/// A port in the kernel table, with no holder.
public struct PortKey: Hashable, Sendable {
    public var proto: PortProtocol
    public var port: UInt16
    public init(proto: PortProtocol, port: UInt16) {
        self.proto = proto
        self.port = port
    }
}

/// `{"port": 8080, "protocol": "tcp"}`
public struct PortRef: Codable, Equatable, Sendable {
    public var port: UInt16
    public var proto: PortProtocol
    public init(port: UInt16, proto: PortProtocol) {
        self.port = port
        self.proto = proto
    }
    enum CodingKeys: String, CodingKey {
        case port
        case proto = "protocol"
    }
}

// MARK: - Processes reply

public enum CPUState: String, Codable, Equatable, Sendable { case measured, measuring, unknown }

public struct ProcessGroupRef: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable { case app, service }
    public var key: String
    public var name: String
    public var kind: Kind
    public init(key: String, name: String, kind: Kind) {
        self.key = key
        self.name = name
        self.kind = kind
    }
}

public struct ProcessRow: Codable, Equatable, Sendable {
    public var pid: Int32
    public var startedAt: Date
    public var name: String
    public var path: String?
    public var user: String?
    public var cpuPercent: Double?
    public var cpuState: CPUState
    public var memoryBytes: UInt64?
    /// `nil` when the process's sockets cannot be read.
    public var ports: [PortRef]?
    public var group: ProcessGroupRef?
    public var system: Bool

    public init(
        pid: Int32, startedAt: Date, name: String, path: String?, user: String?,
        cpuPercent: Double?, cpuState: CPUState, memoryBytes: UInt64?,
        ports: [PortRef]?, group: ProcessGroupRef?, system: Bool
    ) {
        self.pid = pid
        self.startedAt = startedAt
        self.name = name
        self.path = path
        self.user = user
        self.cpuPercent = cpuPercent
        self.cpuState = cpuState
        self.memoryBytes = memoryBytes
        self.ports = ports
        self.group = group
        self.system = system
    }

    enum CodingKeys: String, CodingKey {
        case pid, name, path, user, ports, group, system
        case startedAt = "started_at"
        case cpuPercent = "cpu_percent"
        case cpuState = "cpu_state"
        case memoryBytes = "memory_bytes"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pid, forKey: .pid)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(name, forKey: .name)
        try c.encode(path, forKey: .path)
        try c.encode(user, forKey: .user)
        try c.encode(cpuPercent, forKey: .cpuPercent)
        try c.encode(cpuState, forKey: .cpuState)
        try c.encode(memoryBytes, forKey: .memoryBytes)
        try c.encode(ports, forKey: .ports)
        try c.encode(group, forKey: .group)
        try c.encode(system, forKey: .system)
    }
}

public struct ProcessListReply: Codable, Equatable, Sendable {
    public var at: Date
    /// How old the sample was when the reply was sent.
    public var ageMs: Int
    public var processes: [ProcessRow]

    public init(at: Date, ageMs: Int, processes: [ProcessRow]) {
        self.at = at
        self.ageMs = ageMs
        self.processes = processes
    }

    enum CodingKeys: String, CodingKey {
        case at, processes
        case ageMs = "age_ms"
    }
}

// MARK: - Ports reply

/// Port reach: describes the address, not the firewall.
public enum PortReach: String, Codable, Equatable, Sendable { case network, local }

public enum PortHolderKind: String, Codable, Equatable, Sendable {
    case process
    case serviceManager = "service_manager"
    case unknown
}

public struct PortRow: Codable, Equatable, Sendable {
    public var port: UInt16
    public var proto: PortProtocol
    /// `nil` for a port only the kernel table has, whose address was not seen.
    public var reach: PortReach?
    /// The app group or process name; `nil` when the holder is unknown.
    public var holderName: String?
    public var holderKind: PortHolderKind
    /// The longest-running process holding the port; `nil` when there is nothing to link to.
    public var pid: Int32?
    public var startedAt: Date?
    /// Whether the port answers with a web page; `nil` when it was not asked or has not answered yet.
    public var web: Bool?

    public init(
        port: UInt16, proto: PortProtocol, reach: PortReach?, holderName: String?,
        holderKind: PortHolderKind, pid: Int32?, startedAt: Date?, web: Bool? = nil
    ) {
        self.port = port
        self.proto = proto
        self.reach = reach
        self.holderName = holderName
        self.holderKind = holderKind
        self.pid = pid
        self.startedAt = startedAt
        self.web = web
    }

    enum CodingKeys: String, CodingKey {
        case port, reach, pid, web
        case proto = "protocol"
        case holderName = "holder_name"
        case holderKind = "holder_kind"
        case startedAt = "started_at"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(port, forKey: .port)
        try c.encode(proto, forKey: .proto)
        try c.encode(reach, forKey: .reach)
        try c.encode(holderName, forKey: .holderName)
        try c.encode(holderKind, forKey: .holderKind)
        try c.encode(pid, forKey: .pid)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(web, forKey: .web)
    }
}

public struct PortListReply: Codable, Equatable, Sendable {
    public var at: Date
    public var ageMs: Int
    public var ports: [PortRow]

    public init(at: Date, ageMs: Int, ports: [PortRow]) {
        self.at = at
        self.ageMs = ageMs
        self.ports = ports
    }

    enum CodingKeys: String, CodingKey {
        case at, ports
        case ageMs = "age_ms"
    }
}
