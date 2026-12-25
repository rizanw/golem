import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd
@testable import golem

/// A report with nothing known and everything off; tests change the fields they are about.
private func bareReport() -> StatusReport {
    StatusReport(
        headlessMode: false, protections: [:], powerSource: .mains, batteryPercent: nil,
        batteryHealthPercent: nil, batteryCycles: nil, cpuLoadPercent: nil, memoryUsedBytes: nil,
        memoryTotalBytes: nil, temperatureC: nil, thermalState: "nominal", lastGuardSleep: nil,
        lowBatteryThreshold: 20, stateReset: false)
}

private func textLines(_ r: StatusReport) -> [String] {
    StatusText.render(r, timeZone: .gmt).components(separatedBy: "\n")
}

/// A real IPCServer and Controller on a temporary socket, driven by the CLI in-process.
private final class CLIRig {
    let path = "/tmp/golem-cli-\(UUID().uuidString.prefix(8)).sock"
    let queue = DispatchQueue(label: "test.cli")
    let store: FakeStore
    let power = FakePowerControl()
    let source: FakePowerSource
    let server: IPCServer
    let controller: Controller

    init(owner: UInt32? = getuid(), state: State? = nil, stats: SystemSample? = nil,
         source: PowerState = .mains, lid: LidState = .open, tailscale: FakeTailscale = FakeTailscale(),
         heartbeat: FakeHeartbeatClient? = nil, heartbeatNow: Date = Date()) throws {
        store = FakeStore(state)
        store.owner = owner
        power.lid = lid
        self.source = FakePowerSource(source)
        server = IPCServer(path: path, queue: queue, log: { _ in })
        controller = Controller(store: store, power: power, source: self.source,
                                agent: server, queue: queue, stats: stats.map { FakeStats($0) }, log: { _ in })
        controller.passwordRounds = 1_000
        controller.localHostName = { "studio-mac" }
        controller.remote = RemoteAccessService(tailscale: tailscale, filter: FakePacketFilter(), webPort: 8420,
                                                queue: DispatchQueue(label: "test.cli.remote"))
        controller.webConsoleEnabled = { true }
        controller.daemonVersion = "1.2.3"
        controller.homebrewVersion = { nil }
        if let heartbeat {
            // Wired as in Daemon.start: a HeartbeatService on its own queue, successes hopped onto `queue`.
            let service = HeartbeatService(client: heartbeat, timer: FakeHeartbeatTimer(),
                                           queue: DispatchQueue(label: "test.cli.heartbeat"),
                                           now: { heartbeatNow }, log: { _ in })
            let controller = controller, queue = queue
            service.onSuccess = { at, gen in queue.async { controller.heartbeatSucceeded(at: at, generation: gen) } }
            controller.heartbeat = service
            controller.onHeartbeatChanged = { url, gen in service.configure(url: url, generation: gen) }
        }
        server.controller = controller
        try queue.sync { try server.start() }
    }

    deinit { queue.sync { server.stop() } }

    func run(_ args: String...) -> CLIResult { runCLI(args, path: path) }
}

private struct CLIResult {
    var code: Int32
    var out: String
    var err: String
}

private func runCLI(_ args: [String], path: String) -> CLIResult {
    runCLI(args, path: path, terminal: nil).result
}

/// `terminal: nil` means stdin is not a terminal; otherwise each prompt is answered with the given line.
private func runCLI(_ args: [String], path: String, terminal answer: String??) -> (result: CLIResult, prompts: [String]) {
    var out: [String] = [], err: [String] = [], prompts: [String] = []
    var env = CLIEnv(socketPath: path, out: { out.append($0) }, err: { err.append($0) },
                     timeZone: TimeZone(identifier: "UTC")!)
    env.stdinIsTerminal = answer != nil
    env.ask = { prompts.append($0); return answer ?? nil }
    let code = CLI.run(args, env: env)
    return (CLIResult(code: code, out: out.joined(separator: "\n"), err: err.joined(separator: "\n")), prompts)
}

/// Runs `golem password`. `secrets` answers the echo-off prompts on a terminal; nil means stdin is
/// not a terminal and `stdin` is its one line.
private func runPassword(path: String, secrets: [String]? = nil, stdin: String? = nil)
    -> (result: CLIResult, secretPrompts: [String], stdinReads: Int) {
    var out: [String] = [], err: [String] = [], prompts: [String] = [], reads = 0
    var answers = secrets ?? []
    var env = CLIEnv(socketPath: path, out: { out.append($0) }, err: { err.append($0) },
                     timeZone: TimeZone(identifier: "UTC")!)
    env.stdinIsTerminal = secrets != nil
    env.ask = { _ in reads += 1; return stdin }
    env.readSecret = { prompts.append($0); return answers.isEmpty ? nil : answers.removeFirst() }
    let code = CLI.run(["password"], env: env)
    return (CLIResult(code: code, out: out.joined(separator: "\n"), err: err.joined(separator: "\n")), prompts, reads)
}

private let notRunning = "Golem is not running.\nRun `golem check` to see what is missing."
private let missingSocket = "/tmp/golem-cli-missing-\(UUID().uuidString.prefix(8)).sock"

@Suite("CLI", .serialized)
struct CLITests {
    // MARK: status

    @Test func statusGoldenForDefaultState() throws {
        // A fixed sample: without one the report reads this Mac's own thermal state.
        let rig = try CLIRig(stats: SystemSample(thermalState: "nominal"))
        let r = rig.run("status")
        #expect(r.code == 0)
        #expect(r.err == "")
        #expect(r.out == """
        🗿 Sleeps normally
           Headless mode is off

          Processor:        unavailable
          Memory:           unavailable
          Temperature:      unavailable (nominal)
          Power:            mains
          Battery:          unavailable
          Battery health:   unavailable

          Protections:      Not active
            - display       waiting for headless mode
            - input         waiting for headless mode
            - microphone    waiting for headless mode

          Heartbeat:        off

          Remote access:    off
          Local network
            ssh:            studio-mac.local
            web:            http://studio-mac.local:8420/
        """)
    }

    @Test func statusGoldenWithEveryField() throws {
        var s = State.initial
        s.headlessMode = true
        s.protections[.mic] = false
        s.lowBatteryThreshold = 15
        s.guardRecord = GuardRecord(at: Date(timeIntervalSince1970: 1_765_800_000), batteryPercent: 15)
        let sample = SystemSample(batteryHealthPercent: 91, batteryCycles: 212, cpuLoadPercent: 12.5,
                                  memoryUsedBytes: 8_589_934_592, memoryTotalBytes: 17_179_869_184,
                                  temperatureC: 47.3, thermalState: "fair")
        let rig = try CLIRig(state: s, stats: sample, source: .battery(percent: 64))
        let r = rig.run("status")
        #expect(r.code == 0)
        #expect(r.out == """
        🗿 Held awake

          Processor:        12.5 %
          Memory:           8.0 GB of 16.0 GB
          Temperature:      47.3 °C (fair)
          Power:            battery
          Battery:          64 %, sleeps at 15 %
          Battery health:   91 % (212 cycles)
          Last guard sleep: 2025-12-15 12:00 at 15 %

          Protections:      2 not applied
            ▲ display       no agent connected
            ▲ input         no agent connected
            - microphone    off

          Heartbeat:        off

          Remote access:    off
          Local network
            ssh:            studio-mac.local
            web:            http://studio-mac.local:8420/
        """)
    }

    @Test func theSummaryCountsShownProtections() {
        typealias P = StatusReport.ProtectionStatus
        let ok = P(enabled: true, active: true, applied: true, reason: nil)
        let bad = P(enabled: true, active: true, applied: false, reason: "x")
        let off = P(enabled: false, active: false, applied: false, reason: nil)
        func summary(_ d: P, _ i: P, _ m: P, input: Presence = .present) -> String {
            var r = bareReport()
            r.headlessMode = true
            r.protections = [.display: d, .input: i, .mic: m]
            r.hardware = HardwareProfile(battery: .present, lid: .present, builtInDisplay: .present,
                                         builtInInput: input, builtInMic: .present)
            let lines = textLines(r)
            #expect(lines[0] == "🗿 Held awake")
            return lines.first { $0.hasPrefix("  Protections:") } ?? ""
        }
        #expect(summary(ok, ok, ok) == "  Protections:      All applied")
        #expect(summary(ok, bad, ok) == "  Protections:      1 not applied")
        #expect(summary(bad, bad, off) == "  Protections:      2 not applied")
        #expect(summary(ok, off, off) == "  Protections:      1 applied")
        #expect(summary(off, off, off) == "  Protections:      All off")
        #expect(summary(ok, bad, ok, input: .absent) == "  Protections:      All applied")
    }

    @Test func theSleepChargeShowsOnlyWhileTheGuardActs() {
        var r = bareReport()
        r.batteryPercent = 64
        for (headless, source, expected) in [
            (true, StatusReport.Source.battery, "64 %, sleeps at 20 %"), (true, .mains, "64 %"),
            (false, .battery, "64 %"), (false, .mains, "64 %"),
        ] {
            r.headlessMode = headless
            r.powerSource = source
            #expect(textLines(r).contains("  Battery:          \(expected)"))
        }
    }

    @Test func stateResetAndVersionMismatchAreShownOnlyWhenTheyHappen() {
        var r = bareReport()
        r.versions = Versions(cli: "1.2.3", daemon: "1.2.3", agent: nil, homebrew: "1.2.4")
        #expect(!textLines(r).contains { $0.contains("Versions") || $0.contains("Saved settings") })
        r.versionSkew = true
        r.stateReset = true
        #expect(StatusText.render(r, timeZone: .gmt).hasSuffix("""
          Remote access:    off

          Versions:         do not match
            cli:            1.2.3
            daemon:         1.2.3
            agent:          unknown
            homebrew:       1.2.4

          ▲ Saved settings were unreadable and have been reset to defaults.
        """))
    }

    @Test func jsonIsTheWireEncodingOfTheReport() throws {
        let sample = SystemSample(batteryHealthPercent: 91, batteryCycles: 212, cpuLoadPercent: 12.5,
                                  memoryUsedBytes: 1, memoryTotalBytes: 2, temperatureC: nil)
        let rig = try CLIRig(stats: sample, source: .battery(percent: 64))
        let r = rig.run("status", "--json")
        #expect(r.code == 0)
        guard case .ok(var report) = try IPCClient(path: rig.path).send(.status) else {
            Issue.record("expected ok"); return
        }
        // Same bytes as the wire encoding: sorted snake_case keys, schema_version, explicit nulls,
        // with the command line's own version added.
        report.versions.cli = GolemVersion.current
        #expect(r.out == String(decoding: try WireJSON.encoder().encode(report), as: UTF8.self))
        #expect(!r.out.contains("\n"))
        #expect(try WireJSON.decode(StatusReport.self, from: Data(r.out.utf8)) == report)
        let obj = try JSONSerialization.jsonObject(with: Data(r.out.utf8)) as! [String: Any]
        #expect(obj["schema_version"] as? Int == StatusReport.currentSchemaVersion)
        #expect(obj["temperature_c"] is NSNull)
        #expect(obj["last_guard_sleep"] is NSNull)
    }

    // MARK: Remote access lines

    @Test(arguments: [
        (RemoteAccessStatus.off, ["  Remote access:    off"]),
        (RemoteAccessStatus(on: false, sshReachable: false, webReachable: false,
                            reason: "pfctl timed out", webConsoleURL: nil, sshHost: nil),
         ["  Remote access:    off", "    ▲ pfctl timed out"]),
        (RemoteAccessStatus(on: true, sshReachable: true, webReachable: true, reason: nil,
                            webConsoleURL: "https://mac.example.ts.net/", sshHost: "mac.example.ts.net"),
         ["  Remote access:    on", "    ssh:            mac.example.ts.net",
          "    web:            https://mac.example.ts.net/"]),
        (RemoteAccessStatus(on: true, sshReachable: true, webReachable: false, reason: RemoteReason.noOwnerPassword,
                            webConsoleURL: nil, sshHost: "mac.example.ts.net"),
         ["  Remote access:    on", "    ssh:            mac.example.ts.net",
          "    ▲ web           \(RemoteReason.noOwnerPassword)"]),
        (RemoteAccessStatus(on: true, sshReachable: false, webReachable: false, reason: RemoteGap.notConnected.nextStep,
                            webConsoleURL: nil, sshHost: nil),
         ["  Remote access:    on, not reachable", "    ▲ \(RemoteGap.notConnected.nextStep)"]),
    ] as [(RemoteAccessStatus, [String])])
    func remoteAccessCoversEveryForm(_ status: RemoteAccessStatus, _ expected: [String]) {
        #expect(StatusText.remote(status, .plain) == expected)
    }

    @Test func localWebConsoleIsOffWithoutAPassword() {
        var r = bareReport()
        #expect(!textLines(r).contains("  Local network"))
        r.localHost = "studio-mac.local"
        r.localWebURL = "http://studio-mac.local:8420/"
        #expect(textLines(r).contains("    web:            http://studio-mac.local:8420/"))
        r.remoteAccess = RemoteAccessStatus(on: true, sshReachable: true, webReachable: false,
                                            reason: RemoteReason.noOwnerPassword, webConsoleURL: nil, sshHost: "m")
        #expect(textLines(r).contains("    - web           off"))
        #expect(!textLines(r).contains { $0.contains("8420") })
    }

    @Test func remoteAccessLinesAfterTurningOnThroughTheCLI() throws {
        let rig = try CLIRig()
        try #require(rig.run("remote", "on").code == 0)
        #expect(rig.run("status").out.contains("""
          Remote access:    on
            ssh:            mac.example.ts.net
            web:            https://mac.example.ts.net/
        """))
    }

    // MARK: colour

    @Test func colourNeedsATerminalAndNoOptOut() {
        #expect(TextStyle.wantsColor(isTerminal: true, environment: ["TERM": "xterm-256color"]))
        #expect(TextStyle.wantsColor(isTerminal: true, environment: ["NO_COLOR": ""]))
        #expect(!TextStyle.wantsColor(isTerminal: false, environment: [:]))
        #expect(!TextStyle.wantsColor(isTerminal: true, environment: ["NO_COLOR": "1"]))
        #expect(!TextStyle.wantsColor(isTerminal: true, environment: ["TERM": "dumb"]))
    }

    @Test func jsonNeverHasColour() throws {
        let rig = try CLIRig()
        for (args, coloured) in [(["status"], true), (["status", "--json"], false)] {
            var out = ""
            var env = CLIEnv(socketPath: rig.path, out: { out += $0 }, err: { _ in }, timeZone: .gmt)
            env.color = true
            #expect(CLI.run(args, env: env) == 0)
            #expect(out.contains("\u{1B}") == coloured)
        }
    }

    // MARK: commands

    @Test func onOffProtectThresholdChangeTheDaemonState() throws {
        let rig = try CLIRig()
        #expect(rig.run("on").out == "Headless mode: on")
        #expect(rig.store.saved?.headlessMode == true)
        let p = rig.run("protect", "mic", "off")
        #expect(p.code == 0)
        #expect(p.out == "Microphone protection: disabled")
        #expect(rig.store.saved?.protections[.mic] == false)
        #expect(rig.run("protect", "display", "on").out == "Display protection: enabled")
        let t = rig.run("threshold", "35")
        #expect(t.code == 0)
        #expect(t.out == "Low battery threshold: 35 %")
        #expect(rig.store.saved?.lowBatteryThreshold == 35)
        let off = rig.run("off")
        #expect(off.code == 0)
        #expect(off.out == "Headless mode: off")
        #expect(rig.store.saved?.headlessMode == false)
    }

    @Test(arguments: [5, 50])
    func thresholdBoundsAreAccepted(_ n: Int) throws {
        let rig = try CLIRig()
        #expect(rig.run("threshold", "\(n)").code == 0)
        #expect(rig.store.saved?.lowBatteryThreshold == n)
    }

    // MARK: hardware refusal

    /// Sets the battery reading and sends an agent hello with the given mic reading, on the daemon queue.
    private func hardware(_ rig: CLIRig, battery: Presence, mic: Presence = .present) {
        rig.queue.sync {
            rig.source.batteryPresenceValue = battery
            _ = rig.controller.handle(.agentHello(AgentInfo(uid: 501, inputMonitoringGranted: true,
                                                            hardware: AgentHardware(builtInDisplay: .present,
                                                                                    builtInInput: .present,
                                                                                    builtInMic: mic))),
                                      peer: PeerIdentity(uid: 501))
        }
    }

    @Test func protectMicOnWithoutAMicExits1WithTheHardwareText() throws {
        let rig = try CLIRig()
        hardware(rig, battery: .present, mic: .absent)
        let r = rig.run("protect", "mic", "on")
        #expect(r.code == 1)
        #expect(r.out == "")
        #expect(r.err.contains("this Mac has no built-in microphone"))
        #expect(!r.err.contains("no_built_in_mic"))
        #expect(rig.store.saves == 0)
        // Off still passes, so a protection never gets stuck on.
        #expect(rig.run("protect", "mic", "off").code == 0)
    }

    @Test func threshold20WithoutABatteryExits1WithTheHardwareText() throws {
        let rig = try CLIRig()
        hardware(rig, battery: .absent)
        let r = rig.run("threshold", "20")
        #expect(r.code == 1)
        #expect(r.out == "")
        #expect(r.err.contains("this Mac has no battery"))
        #expect(!r.err.contains("no_battery"))
        #expect(rig.store.saves == 0)
    }

    @Test func outOfRangeThresholdWithoutABatteryGetsTheRangeMessage() throws {
        // The CLI checks 5–50 before sending, so the range message wins over the missing-battery refusal.
        let rig = try CLIRig()
        hardware(rig, battery: .absent)
        let r = rig.run("threshold", "60")
        #expect(r.code == 2)
        #expect(r.err.contains("threshold 60 is out of range (accepted values: 5–50)"))
        #expect(!r.err.contains("no battery"))
        #expect(rig.store.saves == 0)
    }

    @Test(arguments: [Presence.present, .unknown])
    func threshold20IsAcceptedWithABatteryPresentOrUnknown(_ battery: Presence) throws {
        let rig = try CLIRig()
        hardware(rig, battery: battery)
        let r = rig.run("threshold", "20")
        #expect(r.code == 0)
        #expect(r.out == "Low battery threshold: 20 %")
        #expect(rig.store.saved?.lowBatteryThreshold == 20)
    }

    // MARK: exit codes

    @Test(arguments: ["4", "51", "0"])
    func thresholdOutOfRangeIsBadUsageWithoutContactingTheDaemon(_ arg: String) throws {
        // No socket: exit 2 rather than 3 proves the daemon was never contacted.
        let r = runCLI(["threshold", arg], path: missingSocket)
        #expect(r.code == 2)
        #expect(r.out == "")
        #expect(r.err.hasPrefix("Error: threshold \(arg) is out of range (accepted values: 5–50)"))
        let rig = try CLIRig()
        #expect(rig.run("threshold", arg).code == 2)
        #expect(rig.store.saves == 0)
    }

    @Test(arguments: [
        ["protect", "camera", "on"],
        ["protect", "mic", "maybe"],
        ["protect", "mic"],
        ["threshold", "ten"],
        ["threshold"],
        ["status", "--yaml"],
        ["reboot"],
    ])
    func badUsageExitsTwoWithAcceptedValues(_ args: [String]) {
        let r = runCLI(args, path: missingSocket)
        #expect(r.code == 2)
        #expect(r.err.hasPrefix("Error:"))
        #expect(r.err.contains("Usage: golem"))
    }

    @Test func badProtectionNamesTheAcceptedValues() {
        let r = runCLI(["protect", "camera", "on"], path: missingSocket)
        #expect(r.err.contains("'display', 'input' or 'mic'"))
        let s = runCLI(["protect", "mic", "maybe"], path: missingSocket)
        #expect(s.err.contains("'on' and 'off'"))
    }

    @Test(arguments: [["status"], ["status", "--json"], ["on"], ["off"], ["protect", "input", "off"], ["threshold", "20"]])
    func notRunningSaysSoAndExitsThree(_ args: [String]) {
        let r = runCLI(args, path: missingSocket)
        #expect(r.code == 3)
        #expect(r.out == "")
        #expect(r.err == notRunning)
    }

    @Test func refusedConnectionIsNotRunning() throws {
        // A socket file with nobody listening refuses the connection.
        let path = "/tmp/golem-cli-dead-\(UUID().uuidString.prefix(8)).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = try #require(unixAddress(path))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        close(fd)
        defer { unlink(path) }
        let r = runCLI(["status"], path: path)
        #expect(r.code == 3)
        #expect(r.err == notRunning)
    }

    @Test func unauthorisedCommandFailsWithExitOne() throws {
        let me = getuid()
        try #require(me != 0, "run as a normal user")
        let rig = try CLIRig(owner: me + 1)
        let r = rig.run("on")
        #expect(r.code == 1)
        #expect(r.out == "")
        #expect(r.err == "not authorised: only the owner may control Golem")
        #expect(rig.run("status").code == 1)
    }

    @Test func daemonSystemErrorFailsWithExitOne() throws {
        let rig = try CLIRig()
        rig.store.failSave = NSError(domain: "disk", code: 28, userInfo: [NSLocalizedDescriptionKey: "disk full"])
        let r = rig.run("threshold", "30")
        #expect(r.code == 1)
        #expect(!r.err.isEmpty)
    }

    @Test func helpExitsZeroOnStdout() {
        let r = runCLI(["--help"], path: missingSocket)
        #expect(r.code == 0)
        #expect(r.err == "")
        for verb in ["status", "on", "off", "protect", "threshold"] {
            #expect(r.out.contains(verb))
        }
        let bare = runCLI([], path: missingSocket)
        #expect(bare.code == 0)
        #expect(bare.out == r.out)
        for args in [["help", "threshold"], ["threshold", "--help"]] {
            let h = runCLI(args, path: missingSocket)
            #expect(h.code == 0)
            #expect(h.err == "")
            #expect(h.out.contains("USAGE: golem threshold <percent>"))
        }
    }

    @Test func versionPrintsTheBuildVersionOnStdout() {
        let r = runCLI(["--version"], path: missingSocket)
        #expect(r.code == 0)
        #expect(r.err == "")
        #expect(r.out.trimmingCharacters(in: .newlines) == GolemVersion.current)
    }

    @Test func daemonThresholdOutOfRangeMapsToBadUsage() throws {
        // The CLI's own range check normally stops this first; the daemon's answer must map to exit 2 too.
        let rig = try CLIRig()
        let env = CLIEnv(socketPath: rig.path, out: { _ in }, err: { _ in }, timeZone: .gmt)
        #expect {
            _ = try CLI.send(.command(.setThreshold(99), confirm: false), env: env)
        } throws: { error in
            guard let f = error as? CLIFailure, case .usage(let m) = f else { return false }
            return f.exitCode == 2 && m.contains("5–50")
        }
    }

    // MARK: remote

    private let remoteWarning = Controller.remoteOffWarning

    /// Remote access turned on through the CLI, with Tailscale signed in and connected.
    private func remoteOnRig() throws -> CLIRig {
        let rig = try CLIRig()
        let r = rig.run("remote", "on")
        try #require(r.code == 0)
        #expect(r.out == "Remote access: on")
        try #require(rig.store.saved?.remoteAccess == true)
        return rig
    }

    @Test func remoteOnTurnsItOn() throws {
        _ = try remoteOnRig()
    }

    @Test func remoteOffAsksOnATerminalAndTurnsItOff() throws {
        let rig = try remoteOnRig()
        let (r, prompts) = runCLI(["remote", "off"], path: rig.path, terminal: .some("y"))
        #expect(prompts == ["Continue? [y/N] "])
        #expect(r.err == remoteWarning)
        #expect(r.code == 0)
        #expect(r.out == "Remote access: off")
        #expect(rig.store.saved?.remoteAccess == false)
    }

    @Test func remoteOffWithYesDoesNotPrompt() throws {
        let rig = try remoteOnRig()
        let (r, prompts) = runCLI(["remote", "off", "--yes"], path: rig.path, terminal: .some("n"))
        #expect(prompts.isEmpty)
        #expect(r.code == 0)
        #expect(r.out == "Remote access: off")
        #expect(rig.store.saved?.remoteAccess == false)
    }

    @Test func remoteOffDeclinedExitsOneAndStaysOn() throws {
        let rig = try remoteOnRig()
        let (r, prompts) = runCLI(["remote", "off"], path: rig.path, terminal: .some("n"))
        #expect(prompts == ["Continue? [y/N] "])
        #expect(r.code == 1)
        #expect(r.out == "")
        #expect(r.err == "\(remoteWarning)\nCancelled; nothing was changed.")
        #expect(rig.store.saved?.remoteAccess == true)
    }

    @Test func remoteOffWithoutYesFromANonTerminalExitsFour() throws {
        let rig = try remoteOnRig()
        let (r, prompts) = runCLI(["remote", "off"], path: rig.path, terminal: nil)
        #expect(r.code == 4)
        #expect(r.out == "")
        #expect(r.err == "\(remoteWarning)\nRun the command again with --yes to confirm.")
        #expect(prompts.isEmpty)
        #expect(rig.store.saved?.remoteAccess == true)
    }

    @Test func remoteOnWithMissingItemsExitsSixWithOneLinePerItem() throws {
        let rig = try CLIRig(tailscale: FakeTailscale(TailscaleFacts(installed: true, backend: .needsLogin,
                                                                     dnsName: nil, serve: .absent)))
        let r = rig.run("remote", "on")
        #expect(r.code == 6)
        #expect(r.out == "")
        #expect(r.err == """
        Remote access stays off; first fix:
        - not_signed_in: \(RemoteGap.notSignedIn.nextStep)
        - not_connected: \(RemoteGap.notConnected.nextStep)
        """)
        #expect(rig.store.saved?.remoteAccess != true)
    }

    // MARK: sleep warning

    /// Headless mode turned on through the CLI with the lid closed, so `off` would put the Mac to sleep.
    private func riskyRig() throws -> CLIRig {
        let rig = try CLIRig(lid: .closed)
        try #require(rig.run("on").code == 0)
        try #require(rig.store.saved?.headlessMode == true)
        return rig
    }

    @Test func riskyOffWithoutYesFromANonTerminalExitsFourAndChangesNothing() throws {
        let rig = try riskyRig()
        let (r, prompts) = runCLI(["off"], path: rig.path, terminal: nil)
        #expect(r.code == 4)
        #expect(r.out == "")
        #expect(r.err == "\(sleepWarning)\nRun the command again with --yes to confirm.")
        #expect(prompts.isEmpty)
        #expect(rig.store.saved?.headlessMode == true)
    }

    @Test(arguments: [nil, "n"] as [String?])
    func yesConfirmsWithoutPromptingWhateverStdinIs(_ answer: String?) throws {
        let rig = try riskyRig()
        let terminal: String?? = answer.map { .some($0) } ?? .none
        let (r, prompts) = runCLI(["off", "--yes"], path: rig.path, terminal: terminal)
        #expect(r.code == 0)
        #expect(r.out == "Headless mode: off")
        #expect(prompts.isEmpty)
        #expect(rig.store.saved?.headlessMode == false)
    }

    @Test(arguments: ["y", "Y", "yes", " yes "])
    func terminalPromptAcceptsYes(_ answer: String) throws {
        let rig = try riskyRig()
        let (r, prompts) = runCLI(["off"], path: rig.path, terminal: .some(answer))
        #expect(prompts == ["Continue? [y/N] "])
        #expect(r.err == sleepWarning)
        #expect(r.code == 0)
        #expect(r.out == "Headless mode: off")
        #expect(rig.store.saved?.headlessMode == false)
    }

    @Test(arguments: ["n", "", "no", "maybe", nil] as [String?])
    func terminalPromptDefaultsToNo(_ answer: String?) throws {
        let rig = try riskyRig()
        let (r, prompts) = runCLI(["off"], path: rig.path, terminal: .some(answer))
        #expect(prompts == ["Continue? [y/N] "])
        #expect(r.code == 1)
        #expect(r.out == "")
        #expect(r.err == "\(sleepWarning)\nCancelled; nothing was changed.")
        #expect(rig.store.saved?.headlessMode == true)
    }

    @Test func offWithoutRiskNeverPrompts() throws {
        let rig = try CLIRig(lid: .open)
        #expect(rig.run("on").code == 0)
        let (r, prompts) = runCLI(["off"], path: rig.path, terminal: .some("n"))
        #expect(r.code == 0)
        #expect(prompts.isEmpty)
        #expect(rig.store.saved?.headlessMode == false)
    }

    // MARK: password

    private let goodPassword = "correct horse battery"

    @Test func passwordOnATerminalAsksTwiceSavesAndPrintsTheAddress() throws {
        let rig = try CLIRig()
        let (r, prompts, reads) = runPassword(path: rig.path, secrets: [goodPassword, goodPassword])
        #expect(r.code == 0)
        #expect(r.err == "")
        #expect(r.out == "Owner password saved.\nWeb console: http://studio-mac.local:8420/")
        #expect(prompts.count == 2)
        #expect(reads == 0)
        let record = try #require(rig.store.password)
        #expect(OwnerPassword.verify(goodPassword, record))
    }

    @Test func passwordsThatDifferAreBadUsageWithoutContactingTheDaemon() {
        let (r, prompts, _) = runPassword(path: missingSocket, secrets: [goodPassword, goodPassword + "x"])
        #expect(r.code == 2)
        #expect(r.out == "")
        #expect(r.err == "passwords do not match")
        #expect(prompts.count == 2)
    }

    @Test(arguments: ["", "short", "elevenchars"])
    func shortPasswordIsBadUsageWithoutContactingTheDaemon(_ p: String) {
        // No socket: exit 2 rather than 3 proves the daemon was never contacted.
        let r = runPassword(path: missingSocket, secrets: [p, p]).result
        #expect(r.code == 2)
        #expect(r.err == "password too short: at least 12 characters")
        let piped = runPassword(path: missingSocket, stdin: p).result
        #expect(piped.code == 2)
        #expect(piped.err == "password too short: at least 12 characters")
    }

    @Test func passwordWithoutATerminalReadsOneStdinLineOnce() throws {
        let rig = try CLIRig()
        let (r, prompts, reads) = runPassword(path: rig.path, stdin: goodPassword)
        #expect(r.code == 0)
        #expect(r.out.hasSuffix("Web console: http://studio-mac.local:8420/"))
        #expect(prompts.isEmpty)
        #expect(reads == 1)
        #expect(OwnerPassword.verify(goodPassword, try #require(rig.store.password)))
        #expect(runPassword(path: missingSocket, stdin: nil).result.code == 2)
    }

    @Test func passwordSavedButListenerDownExitsFive() throws {
        let rig = try CLIRig()
        rig.controller.onPasswordChanged = { _ in throw NSError(domain: "net", code: 48, userInfo: [NSLocalizedDescriptionKey: "port 8420 in use"]) }
        let r = runPassword(path: rig.path, stdin: goodPassword).result
        #expect(r.code == 5)
        #expect(r.out == "")
        #expect(r.err.hasPrefix("saved, but the web console could not start: "))
        #expect(r.err.contains("port 8420 in use"))
        #expect(rig.store.passwordSaves == 1)
    }

    @Test func passwordErrorRepliesExitOne() throws {
        let rig = try CLIRig()
        rig.store.failSavePassword = NSError(domain: "disk", code: 28, userInfo: [NSLocalizedDescriptionKey: "disk full"])
        let r = runPassword(path: rig.path, stdin: goodPassword).result
        #expect(r.code == 1)
        #expect(r.err.contains("could not save the password"))
        #expect(rig.store.password == nil)

        let me = getuid()
        try #require(me != 0, "run as a normal user")
        let other = try CLIRig(owner: me + 1)
        let u = runPassword(path: other.path, stdin: goodPassword).result
        #expect(u.code == 1)
        #expect(u.err == "not authorised: only the owner may control Golem")
    }

    @Test func daemonPasswordTooShortPrintsTheSameLine() throws {
        // The CLI's own length check normally stops this first; the daemon's answer must read the same.
        let rig = try CLIRig()
        let env = CLIEnv(socketPath: rig.path, out: { _ in }, err: { _ in }, timeZone: .gmt)
        #expect {
            _ = try CLI.exchange(.setPassword("short"), env: env)
        } throws: { error in
            guard let f = error as? CLIFailure, case .usage(let m) = f else { return false }
            return f.exitCode == 2 && m == "password too short: at least 12 characters"
        }
    }

    @Test func passwordWhenNotRunningExitsThree() {
        let r = runPassword(path: missingSocket, stdin: goodPassword).result
        #expect(r.code == 3)
        #expect(r.err == notRunning)
    }

    @Test func passwordIsListedAndTakesNoArgument() {
        #expect(runCLI(["--help"], path: missingSocket).out.contains("password"))
        let r = runCLI(["password", goodPassword], path: missingSocket)
        #expect(r.code == 2)
    }
}

@Suite("Status text for protections")
struct StatusProtectionTextTests {
    private func line(_ enabled: Bool, active: Bool = true, applied: Bool = false, _ reason: String? = nil,
                      headless: Bool = true) -> String {
        StatusText.protection(.input, .init(enabled: enabled, active: active, applied: applied, reason: reason),
                              headless: headless, .plain)
    }

    /// An applied protection keeps its reason visible, so a partial lock is not shown as a full one.
    @Test func appliedReasonIsShown() {
        #expect(line(true, applied: true) == "    ✓ input")
        #expect(line(true, applied: true, "keyboard and trackpad held by macOS, not locked")
                == "    ✓ input         keyboard and trackpad held by macOS, not locked")
    }

    @Test func otherStatesSayWhyNothingIsLocked() {
        #expect(line(true, "x") == "    ▲ input         x")
        #expect(line(true, active: false) == "    ▲ input         not applied")
        #expect(line(true, active: false, headless: false) == "    - input         waiting for headless mode")
        #expect(line(false) == "    - input         off")
        #expect(StatusText.protection(.mic, nil, headless: true, .plain) == "    - microphone    off")
    }
}

/// `golem heartbeat …` and the status report's Heartbeat line.
@Suite("CLI: heartbeat", .serialized)
struct HeartbeatCLITests {
    /// A URL with user info, a secret path and a query: none of it may reach `golem status`.
    static let secretURL = "https://user:pw@hc-ping.com/0f3c-secret-uuid?token=abc"
    /// 2025-12-15 12:04 UTC.
    static let successAt = Date(timeIntervalSince1970: 1_765_800_240)

    private func run(_ rig: CLIRig, _ args: String..., now: Date = Date()) -> CLIResult {
        var out: [String] = [], err: [String] = []
        var env = CLIEnv(socketPath: rig.path, out: { out.append($0) }, err: { err.append($0) },
                         timeZone: TimeZone(identifier: "UTC")!)
        env.now = { now }
        let code = CLI.run(args, env: env)
        return CLIResult(code: code, out: out.joined(separator: "\n"), err: err.joined(separator: "\n"))
    }

    private func heartbeatLine(_ r: CLIResult) -> String? {
        r.out.split(separator: "\n").map(String.init).first { $0.hasPrefix("  Heartbeat:") }
    }

    @Test func showSetClearRoundTrip() throws {
        let rig = try CLIRig(heartbeat: FakeHeartbeatClient())
        #expect(run(rig, "heartbeat", "show").out == "Heartbeat: off")

        let set = run(rig, "heartbeat", "set", Self.secretURL)
        #expect(set.code == 0)
        #expect(set.err == "")
        #expect(set.out == "Heartbeat: on (hc-ping.com)")
        #expect(rig.store.heartbeat == Self.secretURL)

        let show = run(rig, "heartbeat", "show")
        #expect(show.code == 0)
        #expect(show.out == Self.secretURL)

        let clear = run(rig, "heartbeat", "clear")
        #expect(clear.code == 0)
        #expect(clear.out == "Heartbeat: off")
        #expect(rig.store.heartbeat == nil)
        #expect(run(rig, "heartbeat", "show").out == "Heartbeat: off")
    }

    @Test(arguments: [
        ("ftp://hc-ping.com/x", "Heartbeat URL must start with http:// or https://"),
        ("https://hc-ping.com/a b", "Heartbeat URL must not contain spaces"),
        ("https:///path-only", "Heartbeat URL must include a host name"),
    ])
    func refusedURLExitsOneWithItsFixedText(_ url: String, _ expected: String) throws {
        let rig = try CLIRig(heartbeat: FakeHeartbeatClient())
        let r = run(rig, "heartbeat", "set", url)
        #expect(r.code == 1)
        #expect(r.out == "")
        #expect(r.err == expected)
        #expect(!r.err.contains(url))
        #expect(rig.store.heartbeat == nil)
    }

    @Test func saveFailureExitsOne() throws {
        let rig = try CLIRig(heartbeat: FakeHeartbeatClient())
        rig.store.failSaveHeartbeat = NSError(domain: "disk", code: 28)
        let set = run(rig, "heartbeat", "set", Self.secretURL)
        #expect(set.code == 1)
        #expect(set.out == "")
        #expect(set.err == "could not save the heartbeat setting")
    }

    @Test func clearSaveFailureExitsOne() throws {
        let rig = try CLIRig(heartbeat: FakeHeartbeatClient())
        #expect(run(rig, "heartbeat", "set", Self.secretURL).code == 0)
        rig.store.failSaveHeartbeat = NSError(domain: "disk", code: 28)
        let clear = run(rig, "heartbeat", "clear")
        #expect(clear.code == 1)
        #expect(clear.err == "could not save the heartbeat setting")
    }

    @Test(arguments: [
        (HeartbeatOutcome.success(200), Int32(0), "Heartbeat sent: the service answered 200"),
        (.success(204), 0, "Heartbeat sent: the service answered 204"),
        (.httpStatus(404), 1, "HTTP 404"),
        (.redirectRefused(302), 1, "redirect not followed (HTTP 302)"),
        (.timedOut, 1, "timed out after 30 s"),
        (.failed("connection refused"), 1, "could not reach the service"),
    ])
    func testPrintsTheOutcomeAndExitsZeroOnlyOn2xx(_ outcome: HeartbeatOutcome, _ code: Int32, _ text: String) throws {
        let client = FakeHeartbeatClient()
        let rig = try CLIRig(heartbeat: client)
        #expect(run(rig, "heartbeat", "set", Self.secretURL).code == 0)
        client.autoReply = outcome
        let r = run(rig, "heartbeat", "test")
        #expect(r.code == code)
        if code == 0 {
            #expect(r.out == text)
            #expect(r.err == "")
        } else {
            #expect(r.out == "")
            #expect(r.err == text)
        }
        #expect(client.sends.last?.timeout == 30)
    }

    @Test func testAbandonedByAClearExitsOne() throws {
        let client = FakeHeartbeatClient()
        let rig = try CLIRig(heartbeat: client)
        #expect(run(rig, "heartbeat", "set", Self.secretURL).code == 0)
        // The test send (the second send) stays pending; a clear on the daemon's queue abandons it.
        let controller = rig.controller, queue = rig.queue
        client.onSend = { count in
            guard count == 2 else { return }
            queue.async { _ = controller.handleHeartbeatURL(nil, peer: PeerIdentity(uid: getuid())) }
        }
        let r = run(rig, "heartbeat", "test")
        #expect(r.code == 1)
        #expect(r.err == "the heartbeat URL changed or was cleared; test abandoned")
    }

    @Test func testWhenOffExitsOne() throws {
        let rig = try CLIRig(heartbeat: FakeHeartbeatClient())
        let r = run(rig, "heartbeat", "test")
        #expect(r.code == 1)
        #expect(r.err == "Heartbeat is off")
    }

    @Test func heartbeatWhenNotRunningExitsThree() {
        for args in [["heartbeat", "show"], ["heartbeat", "set", Self.secretURL], ["heartbeat", "clear"], ["heartbeat", "test"]] {
            let r = runCLI(args, path: missingSocket)
            #expect(r.code == 3)
            #expect(r.err == notRunning)
        }
    }

    @Test func heartbeatIsListedInHelp() {
        #expect(runCLI(["--help"], path: missingSocket).out.contains("heartbeat"))
        let h = runCLI(["heartbeat", "--help"], path: missingSocket)
        #expect(h.code == 0)
        for verb in ["show", "set", "clear", "test"] { #expect(h.out.contains(verb)) }
        #expect(runCLI(["heartbeat", "set"], path: missingSocket).code == 2)
    }

    @Test func statusShowsOnlyTheHostAndTheLastSuccess() throws {
        let client = FakeHeartbeatClient()
        let rig = try CLIRig(heartbeat: client, heartbeatNow: Self.successAt)
        #expect(run(rig, "heartbeat", "set", Self.secretURL).code == 0)
        // The send at set time is still pending.
        #expect(heartbeatLine(run(rig, "status")) == "  Heartbeat:        on (hc-ping.com), no success yet")

        client.autoReply = .success(200)
        #expect(run(rig, "heartbeat", "test").code == 0)
        let today = run(rig, "status", now: Self.successAt.addingTimeInterval(3_600))
        #expect(heartbeatLine(today) == "  Heartbeat:        on (hc-ping.com), last success 12:04")
        let later = run(rig, "status", now: Self.successAt.addingTimeInterval(86_400))
        #expect(heartbeatLine(later) == "  Heartbeat:        on (hc-ping.com), last success 2025-12-15 12:04")

        for r in [today, later, run(rig, "status", "--json")] {
            for secret in ["0f3c-secret-uuid", "token", "abc", "user", "pw@", Self.secretURL] {
                #expect(!r.out.contains(secret), "status leaked \(secret)")
            }
        }
    }

    @Test func todayRuleUsesTheLocalTimeZone() {
        let jakarta = TimeZone(identifier: "Asia/Jakarta")!   // UTC+7: 12:04 UTC is 19:04 local
        let h = HeartbeatStatus(on: true, host: "hc-ping.com", lastSuccessAt: Self.successAt)
        // 2025-12-16 02:00 local is the next day there, though still the same day in UTC.
        let nextDayLocal = Self.successAt.addingTimeInterval(6 * 3_600 + 56 * 60)
        #expect(StatusText.heartbeat(h, timeZone: jakarta, now: nextDayLocal)
                == "on (hc-ping.com), last success 2025-12-15 19:04")
        #expect(StatusText.heartbeat(h, timeZone: .gmt, now: nextDayLocal)
                == "on (hc-ping.com), last success 12:04")
        #expect(StatusText.heartbeat(.off, timeZone: .gmt, now: nextDayLocal) == "off")
        #expect(StatusText.heartbeat(HeartbeatStatus(on: true, host: nil, lastSuccessAt: nil), timeZone: .gmt,
                                     now: nextDayLocal) == "on (hidden), no success yet")
    }
}

// MARK: - Hidden hardware lines

/// The text form differs from the all-present rendering only by the hidden lines.
@Suite("Text output differs only by the hidden lines")
struct StatusTextHiddenLinesTests {
    private static let presences: [Presence] = [.present, .absent, .unknown]

    private static func pick<T>(_ xs: [T], _ g: inout SplitMix) -> T { xs[Int(g.next() % UInt64(xs.count))] }
    private static func maybe<T>(_ g: inout SplitMix, _ make: (inout SplitMix) -> T) -> T? {
        g.next() % 3 == 0 ? nil : make(&g)
    }

    private static func randomReport(_ g: inout SplitMix) -> StatusReport {
        var protections: [Protection: StatusReport.ProtectionStatus] = [:]
        for p in Protection.allCases where g.next() % 5 != 0 {
            protections[p] = .init(enabled: g.next() % 2 == 0, active: g.next() % 2 == 0, applied: g.next() % 2 == 0,
                                   reason: pick([nil, "lid closed", "no agent connected"], &g))
        }
        let hw = HardwareProfile(battery: pick(presences, &g), lid: pick(presences, &g),
                                 builtInDisplay: pick(presences, &g), builtInInput: pick(presences, &g),
                                 builtInMic: pick(presences, &g))
        return StatusReport(
            headlessMode: g.next() % 2 == 0, protections: protections,
            powerSource: g.next() % 2 == 0 ? .mains : .battery,
            batteryPercent: maybe(&g) { Int($0.next() % 101) },
            batteryHealthPercent: maybe(&g) { Int($0.next() % 101) },
            batteryCycles: maybe(&g) { Int($0.next() % 2000) },
            cpuLoadPercent: maybe(&g) { Double($0.next() % 1000) / 10 },
            memoryUsedBytes: maybe(&g) { $0.next() % 17_179_869_184 },
            memoryTotalBytes: maybe(&g) { _ in 17_179_869_184 },
            temperatureC: maybe(&g) { Double($0.next() % 1000) / 10 },
            thermalState: pick(["nominal", "fair", "serious", "critical"], &g),
            lastGuardSleep: maybe(&g) {
                StatusReport.GuardSleep(at: Date(timeIntervalSince1970: Double($0.next() % 2_000_000_000)),
                                        batteryPercent: Int($0.next() % 51))
            },
            lowBatteryThreshold: 5 + Int(g.next() % 46), stateReset: g.next() % 4 == 0, hardware: hw)
    }

    /// The lines of `text` for hardware `hw` does not have, by how each one starts.
    private static func hiddenPrefixes(_ hw: HardwareProfile) -> [String] {
        var hidden: [String] = []
        for p in Protection.allCases where StatusText.device(p, hw) == .absent {
            hidden += ["✓", "▲", "-"].map { "    \($0) \(StatusText.label(p).lowercased())" }
        }
        if hw.battery == .absent { hidden += ["  Battery:", "  Battery health:", "  Last guard sleep:"] }
        return hidden
    }

    @Test(arguments: 0..<300)
    func renderingIsTheAllPresentOneMinusHiddenLines(_ seed: Int) {
        var g = SplitMix(UInt64(seed) &+ 4_000)
        let report = Self.randomReport(&g)
        var allPresent = report
        allPresent.hardware = HardwareProfile(battery: .present, lid: .present, builtInDisplay: .present,
                                              builtInInput: .present, builtInMic: .present)
        let now = Date(timeIntervalSince1970: 1_765_800_000)
        // The Protections heading sums up the shown protections, so it may differ and is left out.
        let hidden = Self.hiddenPrefixes(report.hardware) + ["  Protections:"]
        let body = { (r: StatusReport) in
            StatusText.render(r, timeZone: .gmt, now: now).components(separatedBy: "\n\n").map { block in
                block.components(separatedBy: "\n").filter { line in !hidden.contains { line.hasPrefix($0) } }
                    .joined(separator: "\n")
            }.filter { !$0.isEmpty }
        }
        let text = StatusText.render(report, timeZone: .gmt, now: now)
        for prefix in Self.hiddenPrefixes(report.hardware) { #expect(!text.contains("\n\(prefix)")) }
        #expect(body(report) == body(allPresent))
    }

    @Test(arguments: 0..<100)
    func colourOnlyAddsCodes(_ seed: Int) {
        var g = SplitMix(UInt64(seed) &+ 9_000)
        let report = Self.randomReport(&g)
        let plain = StatusText.render(report, timeZone: .gmt)
        let coloured = StatusText.render(report, timeZone: .gmt, style: TextStyle(color: true))
        #expect(!plain.contains("\u{1B}"))
        #expect(coloured.replacingOccurrences(of: "\u{1B}\\[[0-9]+m", with: "", options: .regularExpression) == plain)
    }

    @Test func noBatteryNoBuiltInsGolden() {
        var report = bareReport()
        report.headlessMode = true
        report.cpuLoadPercent = 3.0
        report.hardware = HardwareProfile(battery: .absent, lid: .absent, builtInDisplay: .absent,
                                          builtInInput: .absent, builtInMic: .absent)
        #expect(StatusText.render(report, timeZone: .gmt) == """
        🗿 Held awake

          Processor:        3.0 %
          Memory:           unavailable
          Temperature:      unavailable (nominal)
          Power:            mains

          Heartbeat:        off

          Remote access:    off
        """)
    }

    @Test func unknownHardwareIsShownLikePresentHardware() {
        let texts = [Presence.present, .unknown].map { presence in
            var report = bareReport()
            report.hardware = HardwareProfile(battery: presence, lid: presence, builtInDisplay: presence,
                                              builtInInput: presence, builtInMic: presence)
            return StatusText.render(report, timeZone: .gmt)
        }
        #expect(texts[0] == texts[1])
        #expect(texts[0].contains("    - display       off\n    - input         off\n    - microphone    off"))
        #expect(texts[0].contains("  Battery:          unavailable"))
    }
}

// MARK: - Unknown items and version skew in `golem check`

@Suite("Check output for unknown items and version skew")
struct CheckUnknownAndSkewTests {
    private let noAgentItems = [Item(name: "Input Monitoring granted", state: .unknown(reason: Readiness.grantUnknownReason))]

    @Test func unknownItemPrintsReasonAndKeepsExitZero() {
        #expect(CheckText.render(items: noAgentItems, warnings: []) == """
        🗿 Ready
           Nothing to fix

          ? Input Monitoring granted
              Unknown: \(Readiness.grantUnknownReason)
        """)
        #expect(readinessExitCode(noAgentItems) == 0)
    }

    @Test func unknownItemJSONHasStateAndReason() throws {
        let data = try WireJSON.encoder().encode(CheckReport(items: noAgentItems, warnings: []))
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["ready"] as? Bool == true)
        let item = try #require((obj["items"] as? [[String: Any]])?.first)
        #expect(item["state"] as? String == "unknown")
        #expect(item["reason"] as? String == Readiness.grantUnknownReason)
        #expect(item["action"] is NSNull)
        #expect(item["needs"] is NSNull)
    }

    @Test func skewPrintsUnmetVersionsAndExitsOne() {
        let me = getuid()
        let facts = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true,
                          agent: AgentInfo(uid: me, inputMonitoringGranted: true, version: "1.2.3"), fileVault: true,
                          autoLoginUID: me, ownerUID: me, autorestartSupported: true, powerAttachStart: true,
                          versions: Versions(cli: "1.2.3", daemon: "1.2.3", agent: "1.2.3", homebrew: "1.2.4"))
        var out: [String] = []
        var env = CLIEnv(socketPath: "/tmp/golem-unused.sock", out: { out.append($0) }, err: { _ in }, timeZone: .gmt)
        env.facts = { _ in facts }
        #expect(CLI.run(["check"], env: env) == 1)
        #expect(out.joined(separator: "\n").contains("""
          ▲ Versions match
              Versions differ (cli 1.2.3, daemon 1.2.3, agent 1.2.3, homebrew 1.2.4). \(Readiness.reinstallAction)
              Needs: Remote Login (SSH) only
        """))
    }
}

// MARK: - Obtain text in install and uninstall

@Suite("Obtain text")
struct ObtainTextTests {
    private func namesBothPaths(_ text: String) -> Bool {
        text.contains("brew install rizanw/tap/golem") && text.contains("build it from source: see CONTRIBUTING.md")
    }

    @Test func obtainTextNamesBothPaths() {
        #expect(namesBothPaths(ObtainText.paths))
    }

    @Test(arguments: ["install", "uninstall"])
    func helpNamesBothPaths(_ command: String) {
        let help = Golem.helpMessage(for: command == "install" ? Install.self : Uninstall.self, columns: 1_000)
        #expect(namesBothPaths(help))
    }

    @Test func missingFilesErrorNamesBothPaths() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("golem-obtain-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let env = InstallEnv(euid: 0, environment: ["SUDO_UID": "501"], source: tmp, root: tmp,
                             run: { _, _ in (0, "") }, chownToRoot: false, pause: { _ in })
        var message = ""
        do throws(CLIFailure) {
            try Installer(env: env, out: { _ in }, err: { _ in }).run()
        } catch {
            if case .failed(let m) = error { message = m }
        }
        #expect(message.hasPrefix("missing golemd"))
        #expect(namesBothPaths(message))
    }
}
