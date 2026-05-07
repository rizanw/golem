/// What fixing an unmet item requires beyond the terminal.
public enum Needs: String, Codable, Equatable, Sendable {
    case nothing, remoteLogin
    /// Screen Sharing or an external display.
    case screen
}

public enum ItemState: Equatable, Sendable {
    case met
    case unmet(action: String, needs: Needs)
    case cannotBeMet(reason: String)
}

public struct Item: Equatable, Sendable {
    public let name: String
    public let state: ItemState
    public init(name: String, state: ItemState) {
        self.name = name
        self.state = state
    }
}

/// Everything the readiness check needs, gathered by the CLI.
public struct Facts: Equatable, Sendable {
    public let appleSilicon: Bool
    public let macOSMajor: Int
    public let daemonUp: Bool
    public let agent: AgentInfo?
    public let fileVault: Bool
    public let autoLoginUID: UInt32?
    public let ownerUID: UInt32?
    public let autorestartSupported: Bool
    public let powerAttachStart: Bool

    public init(appleSilicon: Bool, macOSMajor: Int, daemonUp: Bool, agent: AgentInfo?, fileVault: Bool,
                autoLoginUID: UInt32?, ownerUID: UInt32?, autorestartSupported: Bool, powerAttachStart: Bool) {
        self.appleSilicon = appleSilicon
        self.macOSMajor = macOSMajor
        self.daemonUp = daemonUp
        self.agent = agent
        self.fileVault = fileVault
        self.autoLoginUID = autoLoginUID
        self.ownerUID = ownerUID
        self.autorestartSupported = autorestartSupported
        self.powerAttachStart = powerAttachStart
    }
}

public enum Readiness {
    /// The current macOS major release; the previous one is also supported.
    public static let currentMacOSMajor = 27
    public static var supportedMacOSMajors: ClosedRange<Int> { (currentMacOSMajor - 1)...currentMacOSMajor }

    public static let cannotRecoverWarning =
        "This Mac cannot recover unattended after a restart: FileVault is on or automatic login is off."
    public static let manualPowerOnWarning =
        "After a drained battery this Mac needs a manual power-on: it cannot wake or start by itself on returning mains power."
    public static let diskReadableWarning =
        "FileVault is off: the disk is readable by anyone who takes this Mac."
}

/// Items (each met or unmet) and warnings (never items) for the readiness check.
/// Automatic login being off is a warning only; the auto-login item is unmet only when
/// automatic login is on for a user other than the owner.
public func readiness(_ f: Facts) -> (items: [Item], warnings: [String]) {
    var items: [Item] = []

    items.append(Item(name: "Daemon running", state: f.daemonUp ? .met : .unmet(
        action: "Run `sudo headless install` to load the daemon (com.headlessmac.daemon).",
        needs: .remoteLogin)))

    items.append(Item(name: "Agent running", state: f.agent != nil ? .met : .unmet(
        action: "Log in as the Owner so launchd starts the agent (com.headlessmac.agent).",
        needs: .remoteLogin)))

    items.append(Item(name: "Input Monitoring granted", state: f.agent?.inputMonitoringGranted == true ? .met : .unmet(
        action: "Allow HeadlessMacAgent in System Settings > Privacy & Security > Input Monitoring.",
        needs: .screen)))

    let supported = f.appleSilicon && Readiness.supportedMacOSMajors.contains(f.macOSMajor)
    items.append(Item(name: "Supported platform", state: supported ? .met : .cannotBeMet(
        reason: "Headless_Mac supports Apple Silicon on macOS \(Readiness.supportedMacOSMajors.lowerBound) or \(Readiness.currentMacOSMajor); it runs here with behaviour not guaranteed.")))

    let autoLoginOK = f.autoLoginUID == nil || f.autoLoginUID == f.ownerUID
    items.append(Item(name: "Automatic login user is the Owner", state: autoLoginOK ? .met : .unmet(
        action: "Set automatic login to the Owner: `sudo sysadminctl -autologin set -userName <owner>`.",
        needs: .remoteLogin)))

    var warnings: [String] = []
    if f.fileVault || f.autoLoginUID == nil { warnings.append(Readiness.cannotRecoverWarning) }
    if !f.autorestartSupported && !f.powerAttachStart { warnings.append(Readiness.manualPowerOnWarning) }
    if !f.fileVault { warnings.append(Readiness.diskReadableWarning) }
    return (items, warnings)
}

/// Exit code of `headless check`: 1 when any item is unmet; `cannotBeMet` and warnings never change it.
public func readinessExitCode(_ items: [Item]) -> Int32 {
    items.contains { if case .unmet = $0.state { true } else { false } } ? 1 : 0
}
