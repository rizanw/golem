import Foundation
import GolemCore
import IOKit
import IOKit.pwr_mgt

/// The system power settings and calls the daemon uses.
public protocol PowerControlling: AnyObject {
    func sleepDisabled() -> Bool
    /// `pmset -a disablesleep`
    func setSleepDisabled(_ on: Bool) throws
    /// Takes or releases a `PreventUserIdleSystemSleep` assertion.
    func holdIdleAssertion(_ on: Bool)
    /// `.open`, `.closed`, or `.none` for a Mac with no lid.
    func lidState() -> LidState
    /// Whether the Mac has a lid; unknown when `IOPMrootDomain` cannot be found.
    func lidPresence() -> Presence
    /// nil when unsupported on this Mac.
    func autorestart() -> Bool?
    /// `pmset -a autorestart`
    func setAutorestart(_ on: Bool) throws
    /// `pmset sleepnow`
    func sleepNow() throws
    /// `IOPMSchedulePowerEvent`; replaces any wake this adapter scheduled before.
    func scheduleWake(at: Date) throws
    func cancelScheduledWake()
    /// `IOPMAssertionDeclareUserActivity`, which wakes the display as if the user had touched the Mac.
    func declareUserActivity()
}

public struct PowerControlError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Values parsed from `pmset -g` output. Pure, so it is tested without a Mac's settings.
public struct PmsetSettings: Equatable, Sendable {
    public let sleepDisabled: Bool
    public let autorestart: Bool?

    public init(sleepDisabled: Bool, autorestart: Bool?) {
        self.sleepDisabled = sleepDisabled
        self.autorestart = autorestart
    }

    /// `SleepDisabled` is listed only once set; absent means 0. `autorestart` is absent where unsupported.
    public static func parse(_ output: String) -> PmsetSettings {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            values[String(parts[0])] = String(parts[1])
        }
        return PmsetSettings(
            sleepDisabled: values["SleepDisabled"] == "1",
            autorestart: values["autorestart"].map { $0 == "1" }
        )
    }
}

/// The real adapter: `pmset`, IOPMLib and the IOPMrootDomain registry entry.
public final class PowerControl: PowerControlling {
    static let pmset = "/usr/bin/pmset"
    static let wakeOwner = "xyz.rzndwb.golem.golemd"

    private var assertion: IOPMAssertionID = IOPMAssertionID(kIOPMNullAssertionID)
    private var activityAssertion: IOPMAssertionID = IOPMAssertionID(kIOPMNullAssertionID)
    private var scheduledWake: Date?

    public init() {}

    public func sleepDisabled() -> Bool { settings().sleepDisabled }

    public func setSleepDisabled(_ on: Bool) throws {
        try Self.run(Self.pmset, ["-a", "disablesleep", on ? "1" : "0"])
    }

    public func holdIdleAssertion(_ on: Bool) {
        let held = assertion != IOPMAssertionID(kIOPMNullAssertionID)
        if on, !held {
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            let r = IOPMAssertionCreateWithName(
                kIOPMAssertPreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Golem headless mode is on" as CFString,
                &id)
            if r == kIOReturnSuccess { assertion = id }
        } else if !on, held {
            IOPMAssertionRelease(assertion)
            assertion = IOPMAssertionID(kIOPMNullAssertionID)
        }
    }

    public func lidState() -> LidState {
        let (_, clamshell) = readClamshell()
        guard let closed = clamshell else { return .none }
        return closed ? .closed : .open
    }

    public func lidPresence() -> Presence {
        let (found, clamshell) = readClamshell()
        return GolemCore.lidPresence(rootDomainFound: found, clamshellState: clamshell)
    }

    /// The `IOPMrootDomain` registry read: whether the entry exists and its `AppleClamshellState`, if any.
    private func readClamshell() -> (rootDomainFound: Bool, clamshellState: Bool?) {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return (false, nil) }
        defer { IOObjectRelease(root) }
        let v = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString,
                                                kCFAllocatorDefault, 0)?.takeRetainedValue()
        return (true, v as? Bool)
    }

    public func autorestart() -> Bool? { settings().autorestart }

    public func setAutorestart(_ on: Bool) throws {
        try Self.run(Self.pmset, ["-a", "autorestart", on ? "1" : "0"])
    }

    public func sleepNow() throws {
        try Self.run(Self.pmset, ["sleepnow"])
    }

    public func scheduleWake(at date: Date) throws {
        cancelScheduledWake()
        let r = IOPMSchedulePowerEvent(date as CFDate, Self.wakeOwner as CFString, kIOPMAutoWake as CFString)
        guard r == kIOReturnSuccess else {
            throw PowerControlError("IOPMSchedulePowerEvent failed: \(String(format: "0x%08x", r))")
        }
        scheduledWake = date
    }

    public func cancelScheduledWake() {
        guard let d = scheduledWake else { return }
        _ = IOPMCancelScheduledPowerEvent(d as CFDate, Self.wakeOwner as CFString, kIOPMAutoWake as CFString)
        scheduledWake = nil
    }

    public func declareUserActivity() {
        _ = IOPMAssertionDeclareUserActivity("Golem wake" as CFString, kIOPMUserActiveLocal, &activityAssertion)
    }

    private func settings() -> PmsetSettings {
        PmsetSettings.parse((try? Self.run(Self.pmset, ["-g"])) ?? "")
    }

    /// Runs a tool and returns its stdout; throws on a non-zero exit.
    @discardableResult
    static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw PowerControlError("\(path) \(args.joined(separator: " ")) exited \(p.terminationStatus): \(text)")
        }
        return text
    }
}
