import Foundation

/// Whether a hardware item exists on the Mac. A failed read is `unknown`, never `absent`.
public enum Presence: Equatable, Sendable {
    case present, absent, unknown
}

/// What the agent reads in the owner's GUI session: built-in display, input and mic.
public struct AgentHardware: Equatable, Sendable {
    public var builtInDisplay: Presence
    public var builtInInput: Presence
    public var builtInMic: Presence

    public init(builtInDisplay: Presence, builtInInput: Presence, builtInMic: Presence) {
        self.builtInDisplay = builtInDisplay
        self.builtInInput = builtInInput
        self.builtInMic = builtInMic
    }
}

/// The hardware profile of the status report.
public struct HardwareProfile: Equatable, Sendable {
    public var battery: Presence
    public var lid: Presence
    public var builtInDisplay: Presence
    public var builtInInput: Presence
    public var builtInMic: Presence

    public init(battery: Presence, lid: Presence, builtInDisplay: Presence,
                builtInInput: Presence, builtInMic: Presence) {
        self.battery = battery
        self.lid = lid
        self.builtInDisplay = builtInDisplay
        self.builtInInput = builtInInput
        self.builtInMic = builtInMic
    }

    /// Nothing read yet.
    public static let unknown = HardwareProfile(battery: .unknown, lid: .unknown, builtInDisplay: .unknown,
                                                builtInInput: .unknown, builtInMic: .unknown)
}

/// `hasInternalBattery` is nil when the power source list could not be read.
public func batteryPresence(hasInternalBattery: Bool?) -> Presence {
    switch hasInternalBattery {
    case nil: return .unknown
    case false?: return .absent
    case true?: return .present
    }
}

/// `clamshellState` is nil when `IOPMrootDomain` has no `AppleClamshellState` property; its value
/// (open or closed) does not matter, only that the property exists.
public func lidPresence(rootDomainFound: Bool, clamshellState: Bool?) -> Presence {
    guard rootDomainFound else { return .unknown }
    return clamshellState == nil ? .absent : .present
}

/// Combines the daemon's reads with the agent's. A lid means a built-in panel, even when the
/// panel is offline with the lid closed; with no agent reading yet, the agent's items are unknown.
public func hardwareProfile(battery: Presence, lid: Presence, agent: AgentHardware?) -> HardwareProfile {
    let display: Presence = lid == .present ? .present : (agent?.builtInDisplay ?? .unknown)
    return HardwareProfile(battery: battery, lid: lid, builtInDisplay: display,
                           builtInInput: agent?.builtInInput ?? .unknown,
                           builtInMic: agent?.builtInMic ?? .unknown)
}

/// Wire form: `true` = present, `false` = absent, `null` = unknown.
extension Presence: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .unknown } else { self = try c.decode(Bool.self) ? .present : .absent }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .present: try c.encode(true)
        case .absent: try c.encode(false)
        case .unknown: try c.encodeNil()
        }
    }
}

/// Wire shape: `{"built_in_display":true,"built_in_input":false,"built_in_mic":null}`, every key present.
extension AgentHardware: Codable {
    enum CodingKeys: String, CodingKey {
        case builtInDisplay = "built_in_display"
        case builtInInput = "built_in_input"
        case builtInMic = "built_in_mic"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(builtInDisplay: try c.decodeIfPresent(Presence.self, forKey: .builtInDisplay) ?? .unknown,
                  builtInInput: try c.decodeIfPresent(Presence.self, forKey: .builtInInput) ?? .unknown,
                  builtInMic: try c.decodeIfPresent(Presence.self, forKey: .builtInMic) ?? .unknown)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(builtInDisplay, forKey: .builtInDisplay)
        try c.encode(builtInInput, forKey: .builtInInput)
        try c.encode(builtInMic, forKey: .builtInMic)
    }
}

/// Wire shape: `{"battery":true,"lid":false,"built_in_display":null,
/// "built_in_input":true,"built_in_mic":false}`, every key always written, unknown as `null`.
extension HardwareProfile: Codable {
    enum CodingKeys: String, CodingKey {
        case battery, lid
        case builtInDisplay = "built_in_display"
        case builtInInput = "built_in_input"
        case builtInMic = "built_in_mic"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ key: CodingKeys) throws -> Presence {
            try c.decodeIfPresent(Presence.self, forKey: key) ?? .unknown
        }
        self.init(battery: try read(.battery), lid: try read(.lid), builtInDisplay: try read(.builtInDisplay),
                  builtInInput: try read(.builtInInput), builtInMic: try read(.builtInMic))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(battery, forKey: .battery)
        try c.encode(lid, forKey: .lid)
        try c.encode(builtInDisplay, forKey: .builtInDisplay)
        try c.encode(builtInInput, forKey: .builtInInput)
        try c.encode(builtInMic, forKey: .builtInMic)
    }
}

/// Refuses a command that targets missing hardware, before anything is stored.
/// Only `setProtection(p, on)` with `p`'s device absent and `setThreshold` with no battery are refused;
/// switching a protection off always passes, and present or unknown hardware never refuses.
public func hardwareRefusal(_ c: Command, _ hw: HardwareProfile) -> CommandError? {
    switch c {
    case .setProtection(.display, true): hw.builtInDisplay == .absent ? .noBuiltInDisplay : nil
    case .setProtection(.input, true): hw.builtInInput == .absent ? .noBuiltInInput : nil
    case .setProtection(.mic, true): hw.builtInMic == .absent ? .noBuiltInMic : nil
    case .setThreshold: hw.battery == .absent ? .noBattery : nil
    case .setProtection(_, false), .setMode, .setRemoteAccess: nil
    }
}
