import Foundation

/// The status report, derived in the daemon and never persisted.
/// Encodes with stable snake_case keys, a `schema_version`, and explicit `null` for unavailable values.
public struct StatusReport: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public struct ProtectionStatus: Codable, Equatable, Sendable {
        public var enabled: Bool
        public var active: Bool
        public var applied: Bool
        public var reason: String?

        public init(enabled: Bool, active: Bool, applied: Bool, reason: String?) {
            self.enabled = enabled
            self.active = active
            self.applied = applied
            self.reason = reason
        }

        enum CodingKeys: String, CodingKey { case enabled, active, applied, reason }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(enabled, forKey: .enabled)
            try c.encode(active, forKey: .active)
            try c.encode(applied, forKey: .applied)
            try c.encode(reason, forKey: .reason)
        }
    }

    public struct GuardSleep: Codable, Equatable, Sendable {
        public var at: Date
        public var batteryPercent: Int
        public init(at: Date, batteryPercent: Int) {
            self.at = at
            self.batteryPercent = batteryPercent
        }
        enum CodingKeys: String, CodingKey {
            case at
            case batteryPercent = "battery_percent"
        }
    }

    public enum Source: String, Codable, Equatable, Sendable { case mains, battery }

    public var schemaVersion: Int
    public var headlessMode: Bool
    public var protections: [Protection: ProtectionStatus]
    public var powerSource: Source
    public var batteryPercent: Int?
    public var batteryHealthPercent: Int?
    public var batteryCycles: Int?
    public var cpuLoadPercent: Double?
    public var memoryUsedBytes: UInt64?
    public var memoryTotalBytes: UInt64?
    public var temperatureC: Double?
    public var thermalState: String
    public var lastGuardSleep: GuardSleep?
    public var lowBatteryThreshold: Int
    public var stateReset: Bool
    /// Settings this command left alone when it turned headless mode off, because they were changed by hand;
    /// empty for `status`.
    public var leftUnchanged: [String]
    /// Remote access state and reachability. An additive key, so `schema_version` stays 1.
    public var remoteAccess: RemoteAccessStatus
    /// Heartbeat on/off, masked host and last success. An additive key, so `schema_version` stays 1.
    public var heartbeat: HeartbeatStatus
    /// Battery, lid, built-in display, input and mic. An additive key, so `schema_version` stays 1.
    public var hardware: HardwareProfile

    public init(
        schemaVersion: Int = StatusReport.currentSchemaVersion,
        headlessMode: Bool,
        protections: [Protection: ProtectionStatus],
        powerSource: Source,
        batteryPercent: Int?,
        batteryHealthPercent: Int?,
        batteryCycles: Int?,
        cpuLoadPercent: Double?,
        memoryUsedBytes: UInt64?,
        memoryTotalBytes: UInt64?,
        temperatureC: Double?,
        thermalState: String,
        lastGuardSleep: GuardSleep?,
        lowBatteryThreshold: Int,
        stateReset: Bool,
        leftUnchanged: [String] = [],
        remoteAccess: RemoteAccessStatus = .off,
        heartbeat: HeartbeatStatus = .off,
        hardware: HardwareProfile = .unknown
    ) {
        self.schemaVersion = schemaVersion
        self.headlessMode = headlessMode
        self.protections = protections
        self.powerSource = powerSource
        self.batteryPercent = batteryPercent
        self.batteryHealthPercent = batteryHealthPercent
        self.batteryCycles = batteryCycles
        self.cpuLoadPercent = cpuLoadPercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.temperatureC = temperatureC
        self.thermalState = thermalState
        self.lastGuardSleep = lastGuardSleep
        self.lowBatteryThreshold = lowBatteryThreshold
        self.stateReset = stateReset
        self.leftUnchanged = leftUnchanged
        self.remoteAccess = remoteAccess
        self.heartbeat = heartbeat
        self.hardware = hardware
    }

    /// `noBattery` reports `mains`; `battery_percent` is null with no battery.
    public static func source(of power: PowerState) -> (Source, Int?) {
        switch power {
        case .mains: return (.mains, nil)
        case .noBattery: return (.mains, nil)
        case .battery(let p): return (.battery, p)
        }
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case headlessMode = "headless_mode"
        case protections
        case powerSource = "power_source"
        case batteryPercent = "battery_percent"
        case batteryHealthPercent = "battery_health_percent"
        case batteryCycles = "battery_cycles"
        case cpuLoadPercent = "cpu_load_percent"
        case memoryUsedBytes = "memory_used_bytes"
        case memoryTotalBytes = "memory_total_bytes"
        case temperatureC = "temperature_c"
        case thermalState = "thermal_state"
        case lastGuardSleep = "last_guard_sleep"
        case lowBatteryThreshold = "low_battery_threshold"
        case stateReset = "state_reset"
        case leftUnchanged = "left_unchanged"
        case remoteAccess = "remote_access"
        case heartbeat
        case hardware
    }

    /// A report from an older daemon has no `hardware` key and decodes as all unknown.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        headlessMode = try c.decode(Bool.self, forKey: .headlessMode)
        protections = try c.decode([Protection: ProtectionStatus].self, forKey: .protections)
        powerSource = try c.decode(Source.self, forKey: .powerSource)
        batteryPercent = try c.decodeIfPresent(Int.self, forKey: .batteryPercent)
        batteryHealthPercent = try c.decodeIfPresent(Int.self, forKey: .batteryHealthPercent)
        batteryCycles = try c.decodeIfPresent(Int.self, forKey: .batteryCycles)
        cpuLoadPercent = try c.decodeIfPresent(Double.self, forKey: .cpuLoadPercent)
        memoryUsedBytes = try c.decodeIfPresent(UInt64.self, forKey: .memoryUsedBytes)
        memoryTotalBytes = try c.decodeIfPresent(UInt64.self, forKey: .memoryTotalBytes)
        temperatureC = try c.decodeIfPresent(Double.self, forKey: .temperatureC)
        thermalState = try c.decode(String.self, forKey: .thermalState)
        lastGuardSleep = try c.decodeIfPresent(GuardSleep.self, forKey: .lastGuardSleep)
        lowBatteryThreshold = try c.decode(Int.self, forKey: .lowBatteryThreshold)
        stateReset = try c.decode(Bool.self, forKey: .stateReset)
        leftUnchanged = try c.decode([String].self, forKey: .leftUnchanged)
        remoteAccess = try c.decode(RemoteAccessStatus.self, forKey: .remoteAccess)
        heartbeat = try c.decode(HeartbeatStatus.self, forKey: .heartbeat)
        hardware = try c.decodeIfPresent(HardwareProfile.self, forKey: .hardware) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(headlessMode, forKey: .headlessMode)
        try c.encode(protections, forKey: .protections)
        try c.encode(powerSource, forKey: .powerSource)
        try c.encode(batteryPercent, forKey: .batteryPercent)
        try c.encode(batteryHealthPercent, forKey: .batteryHealthPercent)
        try c.encode(batteryCycles, forKey: .batteryCycles)
        try c.encode(cpuLoadPercent, forKey: .cpuLoadPercent)
        try c.encode(memoryUsedBytes, forKey: .memoryUsedBytes)
        try c.encode(memoryTotalBytes, forKey: .memoryTotalBytes)
        try c.encode(temperatureC, forKey: .temperatureC)
        try c.encode(thermalState, forKey: .thermalState)
        try c.encode(lastGuardSleep, forKey: .lastGuardSleep)
        try c.encode(lowBatteryThreshold, forKey: .lowBatteryThreshold)
        try c.encode(stateReset, forKey: .stateReset)
        try c.encode(leftUnchanged, forKey: .leftUnchanged)
        try c.encode(remoteAccess, forKey: .remoteAccess)
        try c.encode(heartbeat, forKey: .heartbeat)
        try c.encode(hardware, forKey: .hardware)
    }
}

/// Wire shape: `{"on":true,"reason":null,"ssh_host":"mac.tailnet.ts.net",
/// "ssh_reachable":true,"web_console_url":null,"web_reachable":false}`, every key present, explicit `null`s.
extension RemoteAccessStatus: Codable {
    public static let off = RemoteAccessStatus(on: false, sshReachable: false, webReachable: false,
                                               reason: nil, webConsoleURL: nil, sshHost: nil)

    enum CodingKeys: String, CodingKey {
        case on
        case sshReachable = "ssh_reachable"
        case webReachable = "web_reachable"
        case reason
        case webConsoleURL = "web_console_url"
        case sshHost = "ssh_host"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(on: try c.decode(Bool.self, forKey: .on),
                  sshReachable: try c.decode(Bool.self, forKey: .sshReachable),
                  webReachable: try c.decode(Bool.self, forKey: .webReachable),
                  reason: try c.decodeIfPresent(String.self, forKey: .reason),
                  webConsoleURL: try c.decodeIfPresent(String.self, forKey: .webConsoleURL),
                  sshHost: try c.decodeIfPresent(String.self, forKey: .sshHost))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(on, forKey: .on)
        try c.encode(sshReachable, forKey: .sshReachable)
        try c.encode(webReachable, forKey: .webReachable)
        try c.encode(reason, forKey: .reason)
        try c.encode(webConsoleURL, forKey: .webConsoleURL)
        try c.encode(sshHost, forKey: .sshHost)
    }
}
