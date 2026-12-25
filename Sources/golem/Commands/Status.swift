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
            env.out(StatusText.render(report, timeZone: env.timeZone, now: env.now(),
                                      style: TextStyle(color: env.color)))
        }
    }
}

/// The human status report: whether the Mac is held awake, then the details in groups.
enum StatusText {
    /// Where every value starts. Fixed, so a hidden line never moves the others.
    private static let valueColumn = 20

    /// Leaves out the lines for hardware the Mac does not have: a protection whose device is
    /// absent, and the battery lines when there is no battery. Present or unknown hardware is always shown.
    static func render(_ r: StatusReport, timeZone: TimeZone, now: Date = Date(), style: TextStyle = .plain) -> String {
        let shown = Protection.allCases.filter { device($0, r.hardware) != .absent }
        var blocks = [r.headlessMode ? ["🗿 Held awake"] : ["🗿 Sleeps normally", "   Headless mode is off"]]
        blocks.append(machine(r, timeZone: timeZone))
        if !shown.isEmpty {
            blocks.append([row("Protections:", summary(r, shown, style))]
                          + shown.map { protection($0, r.protections[$0], headless: r.headlessMode, style) })
        }
        blocks.append([row("Heartbeat:", heartbeat(r.heartbeat, timeZone: timeZone, now: now))])
        blocks.append(remote(r.remoteAccess, style) + localNetwork(r, style))
        if r.versionSkew { blocks.append(versions(r.versions, style)) }
        if r.stateReset {
            blocks.append(["  " + style.warn("▲ Saved settings were unreadable and have been reset to defaults.")])
        }
        return blocks.map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    /// `label` padded so that `value` starts in the value column.
    private static func row(_ label: String, _ value: String, indent: Int = 2) -> String {
        String(repeating: " ", count: indent) + pad(label, valueColumn - indent) + value
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        s.padding(toLength: max(width, s.count), withPad: " ", startingAt: 0)
    }

    /// How the shown protections are doing as a whole.
    private static func summary(_ r: StatusReport, _ shown: [Protection], _ style: TextStyle) -> String {
        let enabled = shown.compactMap { r.protections[$0] }.filter(\.enabled)
        if enabled.isEmpty { return "All off" }
        guard r.headlessMode else { return "Not active" }
        let missing = enabled.filter { !$0.applied }.count
        if missing > 0 { return style.warn("\(missing) not applied") }
        return enabled.count == shown.count ? "All applied" : "\(enabled.count) applied"
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    /// One protection. A reason is shown even when the protection is applied, e.g. "lid closed" or
    /// "trackpad held by macOS", so a partial lock is not shown as a full one.
    static func protection(_ p: Protection, _ s: StatusReport.ProtectionStatus?, headless: Bool, _ style: TextStyle) -> String {
        let name = label(p).lowercased()
        guard let s, s.enabled else { return style.faint(item("-", name, "off")) }
        guard headless else { return style.faint(item("-", name, "waiting for headless mode")) }
        guard s.applied else { return style.warn(item("▲", name, s.reason ?? "not applied")) }
        return "    " + style.good("✓") + item("✓", name, s.reason).dropFirst(5)
    }

    /// `    ✓ name          note`, with the note in the value column.
    private static func item(_ symbol: String, _ name: String, _ note: String?) -> String {
        guard let note else { return "    \(symbol) \(name)" }
        return row("\(symbol) \(name)", note, indent: 4)
    }

    private static func machine(_ r: StatusReport, timeZone: TimeZone) -> [String] {
        var lines = [
            row("Processor:", r.cpuLoadPercent.map { String(format: "%.1f %%", $0) } ?? "unavailable"),
            row("Memory:", memory(r)),
            row("Temperature:", temperature(r)),
            row("Power:", r.powerSource == .mains ? "mains" : "battery"),
        ]
        guard r.hardware.battery != .absent else { return lines }
        // The guard acts only while headless mode is on and the Mac runs on battery.
        let guarding = r.headlessMode && r.powerSource == .battery
        lines.append(row("Battery:", (r.batteryPercent.map { "\($0) %" } ?? "unavailable")
                         + (guarding ? ", sleeps at \(r.lowBatteryThreshold) %" : "")))
        lines.append(row("Battery health:", health(r)))
        if let g = r.lastGuardSleep {
            lines.append(row("Last guard sleep:", guardSleep(g, timeZone: timeZone)))
        }
        return lines
    }

    /// Remote access: off (with the failure, if any), on and reachable over SSH and the web console,
    /// reachable over SSH only, or not reachable at all.
    static func remote(_ s: RemoteAccessStatus, _ style: TextStyle) -> [String] {
        let problem = { (reason: String) in "    " + style.warn("▲ \(reason)") }
        guard s.on else { return [row("Remote access:", "off")] + (s.reason.map { [problem($0)] } ?? []) }
        let reason = s.reason ?? "reason unknown"
        guard s.sshReachable else { return [row("Remote access:", "on, not reachable"), problem(reason)] }
        return [
            row("Remote access:", "on"),
            row("ssh:", s.sshHost ?? "unknown", indent: 4),
            s.webReachable ? row("web:", s.webConsoleURL ?? "unknown", indent: 4) : style.warn(item("▲", "web", reason)),
        ]
    }

    /// The addresses on the local network, which work without remote access. The report does not say whether
    /// Remote Login is on, and knows about a missing console password only while remote access is on.
    private static func localNetwork(_ r: StatusReport, _ style: TextStyle) -> [String] {
        guard let host = r.localHost else { return [] }
        var lines = ["  Local network", row("ssh:", host, indent: 4)]
        if r.remoteAccess.reason == RemoteReason.noOwnerPassword {
            lines.append(style.faint(item("-", "web", "off")))
        } else if let url = r.localWebURL {
            lines.append(row("web:", url, indent: 4))
        }
        return lines
    }

    private static func versions(_ v: Versions, _ style: TextStyle) -> [String] {
        [row("Versions:", style.warn("do not match"))]
            + [("cli:", v.cli), ("daemon:", v.daemon), ("agent:", v.agent), ("homebrew:", v.homebrew)]
                .map { row($0.0, $0.1 ?? "unknown", indent: 4) }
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

    /// The heartbeat line: the masked host only, never the path, query or user info.
    static func heartbeat(_ h: HeartbeatStatus, timeZone: TimeZone, now: Date) -> String {
        guard h.on else { return "off" }
        let last = h.lastSuccessAt.map { "last success \(localTime($0, timeZone: timeZone, now: now))" } ?? "no success yet"
        return "\(heartbeatState(h)), \(last)"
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
        "\(r.temperatureC.map { String(format: "%.1f °C", $0) } ?? "unavailable") (\(r.thermalState))"
    }

    static func guardSleep(_ g: StatusReport.GuardSleep, timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return "\(f.string(from: g.at)) at \(g.batteryPercent) %"
    }
}
