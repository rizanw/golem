import Foundation

/// What the daemon wants the agent to enforce. Pushed on every state change.
public struct Desired: Codable, Equatable, Sendable {
    public let active: Set<Protection>
    public let snapshots: DeviceSnapshots
    public init(active: Set<Protection>, snapshots: DeviceSnapshots) {
        self.active = active
        self.snapshots = snapshots
    }

    enum CodingKeys: String, CodingKey { case active, snapshots }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // A Set has no fixed order, so encode in `Protection.allCases` order to keep the output stable.
        try c.encode(Protection.allCases.filter(active.contains), forKey: .active)
        try c.encode(snapshots, forKey: .snapshots)
    }
}

/// One request line on the daemon socket.
///
/// Wire shape: a flat object tagged by `type`, snake_case keys, e.g.
/// `{"type":"command","command":"set_threshold","percent":15,"confirm":false}`.
public enum Request: Codable, Equatable, Sendable {
    case status
    case command(Command, confirm: Bool)
    case readiness
    case subscribe
    case agentHello(AgentInfo)
    case snapshot(Protection, Snapshot?)
    case agentState([Protection: AppliedState])
    /// Sets the owner password. Wire: `{"type":"set_password","password":"…"}`.
    case setPassword(String)
    /// Sets, changes or (nil) clears the heartbeat URL. Wire: `{"type":"set_heartbeat_url","url":"…"|null}`;
    /// the `url` key is required. Not a `Command`: the URL never enters `State`.
    case setHeartbeatURL(String?)
    /// The full heartbeat URL, for the CLI only. Wire: `{"type":"heartbeat_settings"}`.
    case heartbeatSettings
    /// Sends one test heartbeat now and answers with its outcome. Wire: `{"type":"test_heartbeat"}`.
    case testHeartbeat

    enum CodingKeys: String, CodingKey {
        case type, command, on, protection, enabled, percent, confirm, agent, snapshot, states, password, url
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .status:
            try c.encode("status", forKey: .type)
        case .command(let cmd, let confirm):
            try c.encode("command", forKey: .type)
            switch cmd {
            case .setMode(let on):
                try c.encode("set_mode", forKey: .command)
                try c.encode(on, forKey: .on)
            case .setProtection(let p, let enabled):
                try c.encode("set_protection", forKey: .command)
                try c.encode(p, forKey: .protection)
                try c.encode(enabled, forKey: .enabled)
            case .setThreshold(let n):
                try c.encode("set_threshold", forKey: .command)
                try c.encode(n, forKey: .percent)
            case .setRemoteAccess(let on):
                try c.encode("set_remote_access", forKey: .command)
                try c.encode(on, forKey: .on)
            }
            try c.encode(confirm, forKey: .confirm)
        case .readiness:
            try c.encode("readiness", forKey: .type)
        case .subscribe:
            try c.encode("subscribe", forKey: .type)
        case .agentHello(let info):
            try c.encode("agent_hello", forKey: .type)
            try c.encode(info, forKey: .agent)
        case .snapshot(let p, let s):
            try c.encode("snapshot", forKey: .type)
            try c.encode(p, forKey: .protection)
            try c.encode(s, forKey: .snapshot)
        case .agentState(let states):
            try c.encode("agent_state", forKey: .type)
            try c.encode(states, forKey: .states)
        case .setPassword(let p):
            try c.encode("set_password", forKey: .type)
            try c.encode(p, forKey: .password)
        case .setHeartbeatURL(let url):
            try c.encode("set_heartbeat_url", forKey: .type)
            try c.encode(url, forKey: .url)
        case .heartbeatSettings:
            try c.encode("heartbeat_settings", forKey: .type)
        case .testHeartbeat:
            try c.encode("test_heartbeat", forKey: .type)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "status": self = .status
        case "readiness": self = .readiness
        case "subscribe": self = .subscribe
        case "agent_hello": self = .agentHello(try c.decode(AgentInfo.self, forKey: .agent))
        case "snapshot":
            self = .snapshot(try c.decode(Protection.self, forKey: .protection),
                             try c.decodeIfPresent(Snapshot.self, forKey: .snapshot))
        case "agent_state": self = .agentState(try c.decode([Protection: AppliedState].self, forKey: .states))
        case "set_password": self = .setPassword(try c.decode(String.self, forKey: .password))
        case "set_heartbeat_url":
            guard c.contains(.url) else {
                throw DecodingError.keyNotFound(CodingKeys.url, .init(codingPath: c.codingPath, debugDescription: "set_heartbeat_url needs url"))
            }
            self = .setHeartbeatURL(try c.decodeNil(forKey: .url) ? nil : try c.decode(String.self, forKey: .url))
        case "heartbeat_settings": self = .heartbeatSettings
        case "test_heartbeat": self = .testHeartbeat
        case "command":
            let name = try c.decode(String.self, forKey: .command)
            let cmd: Command
            switch name {
            case "set_mode": cmd = .setMode(try c.decode(Bool.self, forKey: .on))
            case "set_protection":
                cmd = .setProtection(try c.decode(Protection.self, forKey: .protection),
                                     try c.decode(Bool.self, forKey: .enabled))
            case "set_threshold": cmd = .setThreshold(try c.decode(Int.self, forKey: .percent))
            case "set_remote_access": cmd = .setRemoteAccess(try c.decode(Bool.self, forKey: .on))
            default:
                throw DecodingError.dataCorruptedError(forKey: .command, in: c, debugDescription: "unknown command \(name)")
            }
            self = .command(cmd, confirm: try c.decodeIfPresent(Bool.self, forKey: .confirm) ?? false)
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown request type \(type)")
        }
    }
}

/// One response line on the daemon socket, tagged by `type`.
public enum Response: Codable, Equatable, Sendable {
    case ok(StatusReport)
    /// The agent the daemon knows of, and the daemon's own version (nil from an older daemon).
    /// Wire: `{"type":"readiness","agent":…|null,"daemon_version":"1.2.3"}`, `daemon_version` omitted when nil.
    case readiness(AgentInfo?, daemonVersion: String?)
    case desired(Desired)
    case error(IPCError)
    /// Reply to `set_password`: the web console addresses, plus `error` when the
    /// password was saved but the listener could not be restarted. Wire:
    /// `{"type":"web_console","addresses":[…],"error":"…"}`, with `error` omitted on success.
    case webConsole(addresses: [String], error: String?)
    /// Reply to `heartbeat_settings`: the full saved URL, or null when off.
    /// Wire: `{"type":"heartbeat_settings","url":"…"|null}`.
    case heartbeatSettings(url: String?)
    /// Reply to `test_heartbeat`. Wire: `{"type":"heartbeat_test","result":{"type":"success","status":200}}`.
    case heartbeatTest(HeartbeatTestResult)

    enum CodingKeys: String, CodingKey {
        case type, status, agent, desired, error, addresses, url, result
        case daemonVersion = "daemon_version"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ok(let r):
            try c.encode("ok", forKey: .type)
            try c.encode(r, forKey: .status)
        case .readiness(let a, let daemonVersion):
            try c.encode("readiness", forKey: .type)
            try c.encode(a, forKey: .agent)
            try c.encodeIfPresent(daemonVersion, forKey: .daemonVersion)
        case .desired(let d):
            try c.encode("desired", forKey: .type)
            try c.encode(d, forKey: .desired)
        case .error(let e):
            try c.encode("error", forKey: .type)
            try c.encode(e, forKey: .error)
        case .webConsole(let addresses, let error):
            try c.encode("web_console", forKey: .type)
            try c.encode(addresses, forKey: .addresses)
            try c.encodeIfPresent(error, forKey: .error)
        case .heartbeatSettings(let url):
            try c.encode("heartbeat_settings", forKey: .type)
            try c.encode(url, forKey: .url)
        case .heartbeatTest(let r):
            try c.encode("heartbeat_test", forKey: .type)
            try c.encode(r, forKey: .result)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "ok": self = .ok(try c.decode(StatusReport.self, forKey: .status))
        case "readiness":
            self = .readiness(try c.decodeIfPresent(AgentInfo.self, forKey: .agent),
                              daemonVersion: try c.decodeIfPresent(String.self, forKey: .daemonVersion))
        case "desired": self = .desired(try c.decode(Desired.self, forKey: .desired))
        case "error": self = .error(try c.decode(IPCError.self, forKey: .error))
        case "web_console":
            self = .webConsole(addresses: try c.decode([String].self, forKey: .addresses),
                               error: try c.decodeIfPresent(String.self, forKey: .error))
        case "heartbeat_settings": self = .heartbeatSettings(url: try c.decodeIfPresent(String.self, forKey: .url))
        case "heartbeat_test": self = .heartbeatTest(try c.decode(HeartbeatTestResult.self, forKey: .result))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown response type \(type)")
        }
    }
}

/// Wire shape: `{"code":"confirmation_required","message":"…"}`; command errors use their own code,
/// e.g. `{"code":"threshold_out_of_range","message":null}`. A refused remote access turn-on also carries
/// `missing`: `{"code":"remote_access_blocked","message":null,"missing":["not_signed_in"]}`.
public enum IPCError: Error, Codable, Equatable, Sendable {
    case notAuthorised
    case confirmationRequired(warning: String)
    case command(CommandError)
    case system(String)
    /// Remote access was not turned on; the items are in `RemoteGap` case order.
    case remoteAccessBlocked([RemoteGap])

    enum CodingKeys: String, CodingKey { case code, message, missing }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let (code, message): (String, String?) = switch self {
        case .notAuthorised: ("not_authorised", nil)
        case .confirmationRequired(let w): ("confirmation_required", w)
        case .command(let e): (e.rawValue, nil)
        case .system(let m): ("system", m)
        case .remoteAccessBlocked: ("remote_access_blocked", nil)
        }
        try c.encode(code, forKey: .code)
        try c.encode(message, forKey: .message)
        if case .remoteAccessBlocked(let missing) = self { try c.encode(missing, forKey: .missing) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let code = try c.decode(String.self, forKey: .code)
        let message = try c.decodeIfPresent(String.self, forKey: .message)
        switch code {
        case "not_authorised": self = .notAuthorised
        case "confirmation_required": self = .confirmationRequired(warning: message ?? "")
        case "system": self = .system(message ?? "")
        case "remote_access_blocked": self = .remoteAccessBlocked(try c.decode([RemoteGap].self, forKey: .missing))
        default:
            guard let e = CommandError(rawValue: code) else {
                throw DecodingError.dataCorruptedError(forKey: .code, in: c, debugDescription: "unknown error code \(code)")
            }
            self = .command(e)
        }
    }
}

/// Wire and `state.json` shape: `{"kind":"display","brightness":0.7}`, `{"kind":"mic","muted":false,"volume":0.5}`
/// or `{"kind":"input","keys":[{"from":30064771129,"to":30064771113}]}`.
extension Snapshot {
    enum CodingKeys: String, CodingKey { case kind, brightness, muted, volume, keys }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .display(let b):
            try c.encode("display", forKey: .kind)
            try c.encode(b, forKey: .brightness)
        case .mic(let muted, let volume):
            try c.encode("mic", forKey: .kind)
            try c.encode(muted, forKey: .muted)
            try c.encode(volume, forKey: .volume)
        case .input(let keys):
            try c.encode("input", forKey: .kind)
            try c.encode(keys, forKey: .keys)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "display": self = .display(brightness: try c.decode(Float.self, forKey: .brightness))
        case "mic": self = .mic(muted: try c.decode(Bool.self, forKey: .muted), volume: try c.decode(Float.self, forKey: .volume))
        case "input": self = .input(keys: try c.decode([KeyMapping].self, forKey: .keys))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown snapshot kind \(kind)")
        }
    }
}

/// Wire shape: `{"applied":true,"reason":null}` or `{"applied":false,"reason":"…"}`.
extension AppliedState {
    enum CodingKeys: String, CodingKey { case applied, reason }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .applied(let r):
            try c.encode(true, forKey: .applied)
            try c.encode(r, forKey: .reason)
        case .notApplied(let r):
            try c.encode(false, forKey: .applied)
            try c.encode(r, forKey: .reason)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let reason = try c.decodeIfPresent(String.self, forKey: .reason)
        if try c.decode(Bool.self, forKey: .applied) {
            self = .applied(reason: reason)
        } else {
            guard let reason else {
                throw DecodingError.dataCorruptedError(forKey: .reason, in: c, debugDescription: "notApplied needs a reason")
            }
            self = .notApplied(reason: reason)
        }
    }
}

/// The wire format: one JSON object per line, sorted keys, ISO 8601 dates.
public enum WireJSON {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Encodes `value` as one line terminated by `\n`.
    public static func line<T: Encodable>(_ value: T) throws -> Data {
        var data = try encoder().encode(value)
        data.append(0x0A)
        return data
    }

    public static func decode<T: Decodable>(_ type: T.Type, from line: Data) throws -> T {
        try decoder().decode(type, from: line)
    }
}
