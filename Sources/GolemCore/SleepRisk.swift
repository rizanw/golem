/// Lid state as reported by the power adapter; `.none` for Macs with no lid.
public enum LidState: String, Codable, Equatable, Sendable {
    case open, closed, none
}

public struct SleepRiskInput: Equatable, Sendable {
    public let lid: LidState
    /// The `SleepDisabled` value the Mac would have after the ledger is restored.
    public let restoredSleepDisabled: Bool
    public let onMains: Bool
    public let externalDisplay: Bool
    public init(lid: LidState, restoredSleepDisabled: Bool, onMains: Bool, externalDisplay: Bool) {
        self.lid = lid
        self.restoredSleepDisabled = restoredSleepDisabled
        self.onMains = onMains
        self.externalDisplay = externalDisplay
    }
}

/// True when the lid is closed, the restored setting allows sleep, and the Mac is not in clamshell mode
/// (mains plus external display).
public func wouldSleep(_ i: SleepRiskInput) -> Bool {
    let clamshell = i.onMains && i.externalDisplay
    return i.lid == .closed && !i.restoredSleepDisabled && !clamshell
}

public let sleepWarning =
    "Turning headless mode off with the lid closed will put this Mac to sleep, and you will not be able to reach it until it wakes."

/// A command that turns headless mode off must be confirmed when the Mac would sleep.
public func needsConfirmation(_ c: Command, risk: SleepRiskInput, confirm: Bool) -> Bool {
    guard case .setMode(false) = c else { return false }
    return !confirm && wouldSleep(risk)
}
