import ArgumentParser
import Foundation
import GolemCore

struct Status: GolemCommand {
    static let configuration = CommandConfiguration(abstract: "Show how the Mac is doing.")

    @Flag(name: .long, help: "Print the status as one JSON object.")
    var json = false

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        var report = try CLI.send(.status, env: env)
        // The daemon cannot know which `golem` binary is asking, so the CLI fills in its own version.
        report.versions.cli = GolemVersion.current
        if json {
            // The wire encoding: sorted snake_case keys, schema_version, explicit nulls.
            guard let data = try? WireJSON.encoder().encode(report) else {
                throw .failed("could not encode the status")
            }
            env.out(String(decoding: data, as: UTF8.self))
        } else {
            env.out(StatusText.render(report, timeZone: env.timeZone, now: env.now()))
        }
    }
}

/// The human status report: one labelled line per field.
enum StatusText {
    /// Leaves out the lines for hardware the Mac does not have: a protection whose device is
    /// absent, and the four battery lines when there is no battery. Present or unknown hardware is always shown.
    static func render(_ r: StatusReport, timeZone: TimeZone, now: Date = Date()) -> String {
        let hw = r.hardware
        let battery = hw.battery != .absent
        var rows: [(String, String)] = [("Headless mode", r.headlessMode ? "on" : "off")]
        for p in Protection.allCases where device(p, hw) != .absent {
            rows.append(("\(label(p)) protection", protection(r.protections[p])))
        }
        rows.append(("Power source", r.powerSource == .mains ? "mains" : "battery"))
        if battery {
            rows.append(("Battery", r.batteryPercent.map { "\($0) %" } ?? "unavailable"))
            rows.append(("Battery health", health(r)))
        }
        rows.append(("Processor load", r.cpuLoadPercent.map { String(format: "%.1f %%", $0) } ?? "unavailable"))
        rows.append(("Memory", memory(r)))
        rows.append(("Temperature", temperature(r)))
        if battery {
            rows.append(("Low battery threshold", "\(r.lowBatteryThreshold) %"))
            rows.append(("Last guard sleep", guardSleep(r.lastGuardSleep, timeZone: timeZone)))
        }
        rows.append(("Remote access", remote(r.remoteAccess)))
        rows.append(("Heartbeat", heartbeat(r.heartbeat, timeZone: timeZone, now: now)))
        // The daemon answered, so it is up. A part whose version it could not learn is nil and prints as unknown.
        rows.append(("Versions", versionList(r.versions, daemonUp: true, agentUp: true)))

        let width = rows.map(\.0.count).max()! + 1
        var lines = rows.map { ($0.0 + ":").padding(toLength: width + 1, withPad: " ", startingAt: 0) + $0.1 }
        if r.stateReset {
            lines.append("Note: saved settings were unreadable and have been reset to defaults.")
        }
        return lines.joined(separator: "\n")
    }

    /// The built-in device a protection acts on.
    static func device(_ p: Protection, _ hw: HardwareProfile) -> Presence {
        switch p {
        case .display: hw.builtInDisplay
        case .input: hw.builtInInput
        case .mic: hw.builtInMic
        }
    }

    static func label(_ p: Protection) -> String {
        switch p {
        case .display: "Display"
        case .input: "Input"
        case .mic: "Microphone"
        }
    }

    static func protection(_ s: StatusReport.ProtectionStatus?) -> String {
        guard let s, s.enabled else { return "disabled" }
        guard s.active else { return "enabled, inactive" }
        // A reason is shown even when the protection is applied, e.g. "lid closed" or "trackpad held by macOS".
        if s.applied { return "enabled, active" + (s.reason.map { " (\($0))" } ?? "") }
        return "enabled, active, not applied" + (s.reason.map { " (\($0))" } ?? "")
    }

    /// The remote access line: off (with the failure, if any), on and reachable over SSH and the web console,
    /// reachable over SSH only, or not reachable at all.
    static func remote(_ s: RemoteAccessStatus) -> String {
        let reason = s.reason ?? "unknown"
        guard s.on else { return s.reason.map { "off — \($0)" } ?? "off" }
        guard s.sshReachable else { return "on — not reachable: \(reason)" }
        let ssh = "SSH \(s.sshHost ?? "unknown")"
        guard s.webReachable else { return "on — \(ssh); web console not reachable: \(reason)" }
        return "on — \(ssh), web console \(s.webConsoleURL ?? "unknown")"
    }

    /// The heartbeat line: the masked host only, never the path, query or user info.
    static func heartbeat(_ h: HeartbeatStatus, timeZone: TimeZone, now: Date) -> String {
        guard h.on else { return "off" }
        let last = h.lastSuccessAt.map { "last success \(localTime($0, timeZone: timeZone, now: now))" } ?? "no success yet"
        return "\(heartbeatState(h)) · \(last)"
    }

    /// "on (hc-ping.com)" or "off", as printed by `heartbeat set` and `heartbeat clear`. Only the host is shown.
    static func heartbeatState(_ h: HeartbeatStatus) -> String {
        guard h.on else { return "off" }
        let host = h.host ?? HeartbeatURL.hidden
        return host == HeartbeatURL.hidden ? "on \(host)" : "on (\(host))"
    }

    /// Local time: `HH:mm` when `date` is today in `timeZone`, otherwise `yyyy-MM-dd HH:mm`.
    static func localTime(_ date: Date, timeZone: TimeZone, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func health(_ r: StatusReport) -> String {
        switch (r.batteryHealthPercent, r.batteryCycles) {
        case let (h?, c?): "\(h) % (\(c) cycles)"
        case let (h?, nil): "\(h) %"
        case let (nil, c?): "unavailable (\(c) cycles)"
        case (nil, nil): "unavailable"
        }
    }

    static func memory(_ r: StatusReport) -> String {
        guard let used = r.memoryUsedBytes, let total = r.memoryTotalBytes else { return "unavailable" }
        let gb = { (b: UInt64) in String(format: "%.1f GB", Double(b) / 1_073_741_824) }
        return "\(gb(used)) of \(gb(total))"
    }

    static func temperature(_ r: StatusReport) -> String {
        let t = r.temperatureC.map { String(format: "%.1f °C", $0) } ?? "unavailable"
        return "\(t) (thermal state: \(r.thermalState))"
    }

    static func guardSleep(_ g: StatusReport.GuardSleep?, timeZone: TimeZone) -> String {
        guard let g else { return "never" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(f.string(from: g.at)) at \(g.batteryPercent) %"
    }
}
