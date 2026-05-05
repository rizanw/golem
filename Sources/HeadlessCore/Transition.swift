/// An owner command that changes settings.
public enum Command: Codable, Equatable, Sendable {
    case setMode(Bool)
    case setProtection(Protection, Bool)
    case setThreshold(Int)
    case setRemoteAccess(Bool)
}

public enum CommandError: String, Error, Codable, Equatable, Sendable {
    case thresholdOutOfRange = "threshold_out_of_range"
    /// The owner password is shorter than `OwnerPassword.minLength`.
    case passwordTooShort = "password_too_short"
    /// Heartbeat URL refusals; their fixed texts are in `heartbeatReason`.
    case heartbeatNotHTTP = "heartbeat_not_http"
    case heartbeatNoHost = "heartbeat_no_host"
    case heartbeatHasSpaces = "heartbeat_has_spaces"
    case heartbeatNotRoundTrip = "heartbeat_not_round_trip"
    case heartbeatOff = "heartbeat_off"
    /// Hardware refusals; their sentences are in `hardwareMessage`.
    case noBattery = "no_battery"
    case noBuiltInDisplay = "no_built_in_display"
    case noBuiltInInput = "no_built_in_input"
    case noBuiltInMic = "no_built_in_mic"
}

extension CommandError {
    /// The owner-facing sentence for a hardware refusal; nil for every other case.
    public var hardwareMessage: String? {
        switch self {
        case .noBattery: "this Mac has no battery"
        case .noBuiltInDisplay: "this Mac has no built-in display"
        case .noBuiltInInput: "this Mac has no built-in keyboard or trackpad"
        case .noBuiltInMic: "this Mac has no built-in microphone"
        default: nil
        }
    }
}

/// Validates and applies one command as a pure function. Changes only the named field.
public func apply(_ c: Command, to s: State) -> Result<State, CommandError> {
    var next = s
    switch c {
    case .setMode(let on):
        next.headlessMode = on
    case .setProtection(let p, let enabled):
        next.protections[p] = enabled
    case .setThreshold(let n):
        guard State.thresholdRange.contains(n) else { return .failure(.thresholdOutOfRange) }
        next.lowBatteryThreshold = n
    case .setRemoteAccess(let on):
        // Never touches headless mode, the ledger or the power policy.
        next.remoteAccess = on
    }
    return .success(next)
}
