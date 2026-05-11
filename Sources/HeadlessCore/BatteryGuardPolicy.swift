/// The power source as the battery guard sees it.
public enum PowerState: Equatable, Sendable {
    case mains
    case battery(percent: Int)
    case noBattery
}

public enum GuardDecision: Equatable, Sendable {
    case stayAwake, sleep
}

/// Sleep only with headless mode on and on battery at or below the threshold.
/// Lid state is deliberately not an input.
public func guardDecision(mode: Bool, power: PowerState, threshold: Int) -> GuardDecision {
    guard mode, case .battery(let p) = power, p <= threshold else { return .stayAwake }
    return .sleep
}
