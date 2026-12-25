import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd
@testable import golem

private let me = getuid()
private let missingSocket = "/tmp/golem-check-missing-\(UUID().uuidString.prefix(8)).sock"

private let readyFacts = Facts(
    appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true,
    agent: AgentInfo(uid: me, inputMonitoringGranted: true), fileVault: true,
    autoLoginUID: me, ownerUID: me, autorestartSupported: true, powerAttachStart: true,
    versions: Versions(cli: "1.2.3", daemon: "1.2.3", agent: "1.2.3", homebrew: nil))

private func check(_ args: [String] = ["check"], facts: @escaping (String) -> Facts,
                   path: String = missingSocket) -> (code: Int32, out: String, err: String) {
    var out: [String] = [], err: [String] = []
    var env = CLIEnv(socketPath: path, out: { out.append($0) }, err: { err.append($0) }, timeZone: .gmt)
    env.facts = facts
    let code = CLI.run(args, env: env)
    return (code, out.joined(separator: "\n"), err.joined(separator: "\n"))
}

private func tempFile(_ contents: Data) throws -> String {
    let path = NSTemporaryDirectory() + "golem-\(UUID().uuidString)"
    try contents.write(to: URL(fileURLWithPath: path))
    return path
}

@Suite("Readiness check command and probes", .serialized)
struct CheckTests {
    // MARK: golem check

    @Test func readyMacExitsZeroAndPrintsWarnings() {
        let r = check(facts: { _ in readyFacts })
        #expect(r.code == 0)
        #expect(r.err == "")
        #expect(r.out == """
        🗿 Ready
           Nothing to fix

          ✓ Daemon running
          ✓ Agent running
          ✓ Input Monitoring granted
          ✓ Supported platform
          ✓ Automatic login user is the owner
          ✓ Versions match

          Warnings
            ! \(Readiness.cannotRecoverWarning)
        """)
    }

    @Test func unmetItemsPrintActionAndNeedsAndExitOne() {
        let facts = Facts(appleSilicon: false, macOSMajor: 14, daemonUp: false, agent: nil, fileVault: false,
                          autoLoginUID: me + 1, ownerUID: me, autorestartSupported: false, powerAttachStart: false)
        let r = check(facts: { _ in facts })
        #expect(r.code == 1)
        #expect(r.err == "")
        let platform = readiness(facts).items[3]
        guard case .cannotBeMet(let reason) = platform.state else { Issue.record("expected cannotBeMet"); return }
        #expect(r.out == """
        🗿 Not ready
           3 things to fix

          ▲ Daemon running
              Run `sudo /opt/homebrew/bin/golem install` to load the daemon (xyz.rzndwb.golem.daemon).
              Needs: Remote Login (SSH) only
          ▲ Agent running
              Log in as the owner so launchd starts the agent (xyz.rzndwb.golem.agent).
              Needs: Remote Login (SSH) only
          ? Input Monitoring granted
              Unknown: \(Readiness.grantUnknownReason)
          - Supported platform
              Cannot be met on this Mac: \(reason)
          ▲ Automatic login user is the owner
              Set automatic login to the owner: `sudo sysadminctl -autologin set -userName <owner>`.
              Needs: Remote Login (SSH) only
          ✓ Versions match

          Warnings
            ! \(Readiness.manualPowerOnWarning)
            ! \(Readiness.diskReadableWarning)
        """)
    }

    @Test func cannotBeMetAloneDoesNotFailTheCheck() {
        let facts = Facts(appleSilicon: false, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true,
                          agent: readyFacts.agent, fileVault: true, autoLoginUID: me, ownerUID: me,
                          autorestartSupported: true, powerAttachStart: false, versions: readyFacts.versions)
        let r = check(facts: { _ in facts })
        #expect(r.code == 0)
        #expect(r.out.contains("  - Supported platform"))
    }

    @Test func jsonListsEveryItemWithExplicitNulls() throws {
        let facts = Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: true,
                          agent: AgentInfo(uid: me, inputMonitoringGranted: false), fileVault: false,
                          autoLoginUID: nil, ownerUID: me, autorestartSupported: true, powerAttachStart: true)
        let r = check(["check", "--json"], facts: { _ in facts })
        #expect(r.code == 1)
        #expect(!r.out.contains("\n"))
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(r.out.utf8)) as? [String: Any])
        #expect(obj["schema_version"] as? Int == 1)
        #expect(obj["ready"] as? Bool == false)
        #expect(obj["warnings"] as? [String] == [Readiness.cannotRecoverWarning, Readiness.diskReadableWarning])
        let items = try #require(obj["items"] as? [[String: Any]])
        #expect(items.map { $0["name"] as? String } == readiness(facts).items.map(\.name))
        for item in items { #expect(item.count == 5) }
        let input = items[2]
        #expect(input["state"] as? String == "unmet")
        #expect(input["needs"] as? String == "screen")
        #expect(input["reason"] is NSNull)
        #expect(items[0]["state"] as? String == "met")
        #expect(items[0]["action"] is NSNull)
    }

    @Test func worksWithTheDaemonDown() {
        // Real daemon probe against a missing socket: no "not running" exit 3, just an unmet item.
        let r = check(facts: { path in
            let d = Probes.daemon(socketPath: path)
            return Facts(appleSilicon: true, macOSMajor: Readiness.currentMacOSMajor, daemonUp: d.up, agent: d.agent,
                         fileVault: true, autoLoginUID: me, ownerUID: me, autorestartSupported: true,
                         powerAttachStart: true)
        })
        #expect(r.code == 1)
        #expect(r.err == "")
        #expect(r.out.contains("  ▲ Daemon running"))
        #expect(r.out.contains("  ▲ Agent running"))
    }

    @Test func liveProbesRunWithTheDaemonDown() {
        let f = Probes().facts(socketPath: missingSocket)
        #expect(f.daemonUp == false)
        #expect(f.agent == nil)
        #expect(f.versions.cli == GolemVersion.current)
        #expect(f.versions.daemon == nil && f.versions.agent == nil)
        #expect(f.versions.homebrew == Homebrew.installedVersion())
        #expect(f.macOSMajor == ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
        #expect(f.ownerUID != nil)
        #expect(Probes.appleSilicon() == Self.arm64())
    }

    private static func arm64() -> Bool {
        Probes.launch("/usr/sbin/sysctl", ["-n", "hw.optional.arm64"])?.output.hasPrefix("1") == true
    }

    // MARK: daemon reachability

    @Test func daemonProbeReportsUpAndTheAgent() throws {
        let path = "/tmp/golem-check-\(UUID().uuidString.prefix(8)).sock"
        let queue = DispatchQueue(label: "test.check")
        let store = FakeStore()
        store.owner = me
        let server = IPCServer(path: path, queue: queue, log: { _ in })
        let controller = Controller(store: store, power: FakePowerControl(), source: FakePowerSource(.mains),
                                    agent: server, log: { _ in })
        controller.daemonVersion = "1.2.3"
        server.controller = controller
        try queue.sync { try server.start() }
        defer { queue.sync { server.stop() } }

        #expect(Probes.daemon(socketPath: path) == (true, nil, "1.2.3"))
        let hello = AgentInfo(uid: me, inputMonitoringGranted: true, version: "1.2.3")
        _ = try IPCClient(path: path).send(.agentHello(hello))
        // Current only while the agent's subscribe connection is open.
        #expect(Probes.daemon(socketPath: path) == (true, nil, "1.2.3"))
        let sub = try IPCClient(path: path)
        _ = try sub.subscribe()
        #expect(Probes.daemon(socketPath: path) == (true, hello, "1.2.3"))
        // Another user's daemon refuses `readiness` but is still up.
        store.owner = me + 1
        #expect(Probes.daemon(socketPath: path) == (true, nil, nil))
        #expect(Probes.daemon(socketPath: missingSocket) == (false, nil, nil))
    }

    // MARK: system probes

    @Test(arguments: [
        (nil, true),
        ("BootPreference\t%00\n", false),
        ("BootPreference\t%01\n", true),
        ("BootPreference\t%02\n", false),
    ] as [(String?, Bool)])
    func bootPreferenceDecidesPowerAttachStart(_ output: String?, _ expected: Bool) {
        #expect(Probes.powerAttachStart(bootPreference: output) == expected)
    }

    @Test func toolProbesParseTheirOutput() {
        func probes(_ table: [String: (Int32, String)]) -> Probes {
            Probes(run: { path, args in table[([path] + args).joined(separator: " ")] })
        }
        let on = probes([
            "/usr/bin/fdesetup isactive": (0, "true\n"),
            "/usr/sbin/pmset -g": (0, "System-wide power settings:\n autorestart          0\n sleep 1\n"),
            "/usr/sbin/nvram BootPreference": (0, "BootPreference\t%00\n"),
        ])
        #expect(on.fileVault())
        #expect(on.autorestartSupported())
        #expect(!on.powerAttachStart())

        let off = probes([
            "/usr/bin/fdesetup isactive": (1, "false\n"),
            "/usr/sbin/pmset -g": (0, " sleep 1\n"),
            "/usr/sbin/nvram BootPreference": (1, ""),
        ])
        #expect(!off.fileVault())
        #expect(!off.autorestartSupported())
        #expect(off.powerAttachStart())

        let missing = probes([:])
        #expect(!missing.fileVault())
        #expect(!missing.autorestartSupported())
        #expect(!missing.powerAttachStart())
    }

    @Test func autoLoginUserIsReadFromLoginWindowPreferences() throws {
        let name = try #require(getpwuid(me).map { String(cString: $0.pointee.pw_name) })
        let withUser = try tempFile(try PropertyListSerialization.data(
            fromPropertyList: ["autoLoginUser": name], format: .binary, options: 0))
        let without = try tempFile(try PropertyListSerialization.data(
            fromPropertyList: ["lastUser": "loggedIn"], format: .xml, options: 0))
        let unknown = try tempFile(try PropertyListSerialization.data(
            fromPropertyList: ["autoLoginUser": "no-such-user-\(UUID().uuidString.prefix(6))"], format: .xml, options: 0))
        // Typed: Swift 6.3 infers the literal's element type from unlink's pointer parameter.
        let files: [String] = [withUser, without, unknown]
        defer { files.forEach { unlink($0) } }
        #expect(Probes(loginWindowPlist: withUser).autoLoginUID() == me)
        #expect(Probes(loginWindowPlist: without).autoLoginUID() == nil)
        #expect(Probes(loginWindowPlist: unknown).autoLoginUID() == nil)
        #expect(Probes(loginWindowPlist: "/nonexistent.plist").autoLoginUID() == nil)
    }

    @Test func ownerComesFromOwnerFileElseTheCurrentUser() throws {
        let file = try tempFile(Data(#"{"ownerUID":4242}"#.utf8))
        defer { unlink(file) }
        #expect(Probes(ownerFile: file).ownerUID() == 4242)
        #expect(Probes(ownerFile: "/nonexistent.json").ownerUID() == me)
    }
}
