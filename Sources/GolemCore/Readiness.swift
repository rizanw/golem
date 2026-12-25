/// What the owner needs, beyond a terminal, to fix an unmet item.
public enum Needs: String, Codable, Equatable, Sendable {
    case nothing, remoteLogin
    /// Screen Sharing or an external display.
    case screen
}

public enum ItemState: Equatable, Sendable {
    case met
    case unmet(action: String, needs: Needs)
    case cannotBeMet(reason: String)
    /// Not knowable yet, e.g. a grant only the agent can read while the agent is not running.
    /// Never fails the check.
    case unknown(reason: String)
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
    /// `cli` from this build, `daemon` and `agent` over IPC, `homebrew` from disk; nil where unknown.
    public let versions: Versions

    public init(appleSilicon: Bool, macOSMajor: Int, daemonUp: Bool, agent: AgentInfo?, fileVault: Bool,
                autoLoginUID: UInt32?, ownerUID: UInt32?, autorestartSupported: Bool, powerAttachStart: Bool,
                versions: Versions = Versions()) {
        self.appleSilicon = appleSilicon
        self.macOSMajor = macOSMajor
        self.daemonUp = daemonUp
        self.agent = agent
        self.fileVault = fileVault
        self.autoLoginUID = autoLoginUID
        self.ownerUID = ownerUID
        self.autorestartSupported = autorestartSupported
        self.powerAttachStart = powerAttachStart
        self.versions = versions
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
    public static let reinstallAction = "Run `sudo /opt/homebrew/bin/golem install` again."
    public static let grantUnknownReason = "known once the agent runs"
}

/// Builds the readiness check: a list of items, and warnings that are shown but never count as items.
/// Automatic login being off is only a warning; the automatic login item is unmet only when
/// automatic login is on for a user other than the owner.
public func readiness(_ f: Facts) -> (items: [Item], warnings: [String]) {
    var items: [Item] = []

    items.append(Item(name: "Daemon running", state: f.daemonUp ? .met : .unmet(
        action: "Run `\(kegInstallCommand)` to load the daemon (xyz.rzndwb.golem.daemon).",
        needs: .remoteLogin)))

    items.append(Item(name: "Agent running", state: f.agent != nil ? .met : .unmet(
        action: "Log in as the owner so launchd starts the agent (xyz.rzndwb.golem.agent).",
        needs: .remoteLogin)))

    let grant: ItemState = switch f.agent?.inputMonitoringGranted {
    case nil: .unknown(reason: Readiness.grantUnknownReason)
    case true?: .met
    case false?: .unmet(action: "Allow GolemAgent in System Settings > Privacy & Security > Input Monitoring.",
                        needs: .screen)
    }
    items.append(Item(name: "Input Monitoring granted", state: grant))

    let supported = f.appleSilicon && Readiness.supportedMacOSMajors.contains(f.macOSMajor)
    items.append(Item(name: "Supported platform", state: supported ? .met : .cannotBeMet(
        reason: "Golem supports Apple Silicon on macOS \(Readiness.supportedMacOSMajors.lowerBound) or \(Readiness.currentMacOSMajor); it runs here with behaviour not guaranteed.")))

    let autoLoginOK = f.autoLoginUID == nil || f.autoLoginUID == f.ownerUID
    items.append(Item(name: "Automatic login user is the owner", state: autoLoginOK ? .met : .unmet(
        action: "Set automatic login to the owner: `sudo sysadminctl -autologin set -userName <owner>`.",
        needs: .remoteLogin)))

    let agentUp = f.agent != nil
    items.append(Item(name: "Versions match", state: !versionSkew(f.versions, daemonUp: f.daemonUp, agentUp: agentUp)
        ? .met
        : .unmet(action: "Versions differ (\(versionList(f.versions, daemonUp: f.daemonUp, agentUp: agentUp))). "
                    + Readiness.reinstallAction,
                 needs: .remoteLogin)))

    var warnings: [String] = []
    if f.fileVault || f.autoLoginUID == nil { warnings.append(Readiness.cannotRecoverWarning) }
    if !f.autorestartSupported && !f.powerAttachStart { warnings.append(Readiness.manualPowerOnWarning) }
    if !f.fileVault { warnings.append(Readiness.diskReadableWarning) }
    return (items, warnings)
}

/// `cli 1.2.3, daemon 1.2.3, agent unknown, homebrew 1.2.4`; a stopped daemon or agent shows `unknown`.
public func versionList(_ v: Versions, daemonUp: Bool, agentUp: Bool) -> String {
    let parts: [(String, String?)] = [("cli", v.cli), ("daemon", daemonUp ? v.daemon : nil),
                                      ("agent", agentUp ? v.agent : nil), ("homebrew", v.homebrew)]
    return parts.map { "\($0.0) \($0.1 ?? "unknown")" }.joined(separator: ", ")
}

/// Exit code of `golem check`: 1 when any item is unmet; `cannotBeMet`, `unknown` and warnings never change it.
public func readinessExitCode(_ items: [Item]) -> Int32 {
    items.contains { if case .unmet = $0.state { true } else { false } } ? 1 : 0
}
