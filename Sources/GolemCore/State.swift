import Foundation

/// One of the three safeguards of headless mode.
public enum Protection: String, CaseIterable, Codable, CodingKeyRepresentable, Sendable, Hashable {
    case display, input, mic
}

/// One remapped key: HID usage page in the high 32 bits, usage in the low 32.
public struct KeyMapping: Codable, Hashable, Sendable {
    public let from: UInt64
    public let to: UInt64
    public init(from: UInt64, to: UInt64) {
        self.from = from
        self.to = to
    }
}

/// A device setting captured before a protection engages, restored when it disengages.
public enum Snapshot: Codable, Equatable, Sendable {
    case display(brightness: Float)
    case mic(muted: Bool, volume: Float)
    /// The owner's own key mapping of the built-in keyboard, empty when there was none.
    case input(keys: [KeyMapping])
}

public typealias DeviceSnapshots = [Protection: Snapshot]

/// Time and battery level of the most recent battery guard sleep.
public struct GuardRecord: Codable, Equatable, Sendable {
    public let at: Date
    public let batteryPercent: Int
    public init(at: Date, batteryPercent: Int) {
        self.at = at
        self.batteryPercent = batteryPercent
    }
}

/// Whether the agent managed to apply a protection.
public enum AppliedState: Codable, Equatable, Sendable {
    case applied(reason: String?)
    case notApplied(reason: String)
}

/// What the user-session agent reports about itself.
public struct AgentInfo: Codable, Equatable, Sendable {
    public let uid: UInt32
    public let inputMonitoringGranted: Bool
    /// Built-in display, input and mic as the agent read them; nil from an agent older than the field.
    public let hardware: AgentHardware?
    /// The agent's own version; nil from an agent older than the field.
    public let version: String?
    public init(uid: UInt32, inputMonitoringGranted: Bool, hardware: AgentHardware? = nil, version: String? = nil) {
        self.uid = uid
        self.inputMonitoringGranted = inputMonitoringGranted
        self.hardware = hardware
        self.version = version
    }
    enum CodingKeys: String, CodingKey {
        case uid
        case inputMonitoringGranted = "input_monitoring_granted"
        case hardware
        case version
    }

    /// An `agent_hello` from an older agent has no `hardware` or `version` key and decodes them as nil.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(UInt32.self, forKey: .uid)
        inputMonitoringGranted = try c.decode(Bool.self, forKey: .inputMonitoringGranted)
        hardware = try c.decodeIfPresent(AgentHardware.self, forKey: .hardware)
        version = try c.decodeIfPresent(String.self, forKey: .version)
    }

    /// Omits `hardware` and `version` when nil, so such a hello is byte-identical to the older form.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uid, forKey: .uid)
        try c.encode(inputMonitoringGranted, forKey: .inputMonitoringGranted)
        try c.encodeIfPresent(hardware, forKey: .hardware)
        try c.encodeIfPresent(version, forKey: .version)
    }
}

/// Persisted owner settings and daemon state, stored as `state.json`.
public struct State: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public static let thresholdRange = 5...50
    public static let defaultThreshold = 20

    public var schemaVersion: Int
    public var headlessMode: Bool
    public var protections: [Protection: Bool]
    public var lowBatteryThreshold: Int
    public var guardRecord: GuardRecord?
    public var guardEpisodeActive: Bool
    public var deviceSnapshots: DeviceSnapshots
    /// The owner's last remote access choice; off on install and upgrade.
    public var remoteAccess: Bool

    public init(
        schemaVersion: Int = State.currentSchemaVersion,
        headlessMode: Bool,
        protections: [Protection: Bool],
        lowBatteryThreshold: Int,
        guardRecord: GuardRecord? = nil,
        guardEpisodeActive: Bool = false,
        deviceSnapshots: DeviceSnapshots = [:],
        remoteAccess: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.headlessMode = headlessMode
        self.protections = protections
        self.lowBatteryThreshold = lowBatteryThreshold
        self.guardRecord = guardRecord
        self.guardEpisodeActive = guardEpisodeActive
        self.deviceSnapshots = deviceSnapshots
        self.remoteAccess = remoteAccess
    }

    /// `state.json` uses the synthesised camelCase keys, unlike the snake_case wire format.
    enum CodingKeys: String, CodingKey {
        case schemaVersion, headlessMode, protections, lowBatteryThreshold, guardRecord, guardEpisodeActive
        case deviceSnapshots, remoteAccess
    }

    /// Decodes like the synthesised init, except that a `state.json` written before remote access
    /// existed has no `remoteAccess` key and decodes as off, so the schema version stays 1.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        headlessMode = try c.decode(Bool.self, forKey: .headlessMode)
        protections = try c.decode([Protection: Bool].self, forKey: .protections)
        lowBatteryThreshold = try c.decode(Int.self, forKey: .lowBatteryThreshold)
        guardRecord = try c.decodeIfPresent(GuardRecord.self, forKey: .guardRecord)
        guardEpisodeActive = try c.decode(Bool.self, forKey: .guardEpisodeActive)
        deviceSnapshots = try c.decode(DeviceSnapshots.self, forKey: .deviceSnapshots)
        remoteAccess = try c.decodeIfPresent(Bool.self, forKey: .remoteAccess) ?? false
    }

    /// Headless mode off, every protection enabled, and the default battery threshold.
    public static let initial = State(
        headlessMode: false,
        protections: Dictionary(uniqueKeysWithValues: Protection.allCases.map { ($0, true) }),
        lowBatteryThreshold: defaultThreshold
    )

    /// The bytes written to `state.json`. No trailing whitespace, so any truncated prefix is invalid JSON.
    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> State {
        try JSONDecoder().decode(State.self, from: data)
    }
}
