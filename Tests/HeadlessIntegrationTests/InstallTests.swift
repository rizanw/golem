import Foundation
import Testing
import HeadlessSystem
@testable import headless

/// `sudo headless install` against a temp root with a fake launchctl.
@Suite("Install")
struct InstallTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _items: [[String]] = []
        var items: [[String]] { lock.withLock { _items } }
        func add(_ c: [String]) { lock.withLock { _items.append(c) } }
    }

    struct Rig {
        let source: URL
        let root: URL
        let calls = Calls()
        var out: [String] = []
        var err: [String] = []
        /// Exit status per "tool verb domain", e.g. "launchctl bootstrap gui/501".
        var status: [String: Int32] = [:]

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("hm-install-\(UUID().uuidString)")
            source = base.appendingPathComponent("dist")
            root = base.appendingPathComponent("root")
            let fm = FileManager.default
            try fm.createDirectory(at: source.appendingPathComponent("HeadlessMacAgent.app/Contents/MacOS"), withIntermediateDirectories: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("daemon".utf8).write(to: source.appendingPathComponent("headlessd"))
            try Data("cli".utf8).write(to: source.appendingPathComponent("headless"))
            try Data("agent".utf8).write(to: source.appendingPathComponent("HeadlessMacAgent.app/Contents/MacOS/headless-agent"))
            try Data("<plist daemon/>".utf8).write(to: source.appendingPathComponent("com.headlessmac.daemon.plist"))
            try Data("<plist agent/>".utf8).write(to: source.appendingPathComponent("com.headlessmac.agent.plist"))
        }

        func path(_ abs: String) -> URL { root.appendingPathComponent(String(abs.dropFirst())) }

        mutating func run(euid: uid_t = 0, sudoUID: String? = "501", source: URL? = nil) -> Int32 {
            let calls = self.calls, status = self.status
            var outLines: [String] = [], errLines: [String] = []
            var env = CLIEnv(socketPath: "/nonexistent.sock", out: { outLines.append($0) },
                             err: { errLines.append($0) }, timeZone: .gmt)
            env.install = InstallEnv(
                euid: euid,
                environment: sudoUID.map { ["SUDO_UID": $0] } ?? [:],
                source: source ?? self.source,
                root: root,
                run: { tool, args in
                    calls.add([tool] + args)
                    let key = ([URL(fileURLWithPath: tool).lastPathComponent] + args.prefix(2)).joined(separator: " ")
                    return (status[key] ?? 0, status[key].map { _ in "Bootstrap failed: 5: Input/output error" } ?? "")
                },
                chownToRoot: false,
                pause: { _ in }
            )
            let code = CLI.run(["install"], env: env)
            out = outLines
            err = errLines
            return code
        }
    }

    @Test func withoutRootSaysRunWithSudo() throws {
        var rig = try Rig()
        #expect(rig.run(euid: 501) == 1)
        #expect(rig.err == ["run with sudo"])
        #expect(rig.calls.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.path(InstallPaths.directory).path))
    }

    @Test func rootShellWithoutSudoUIDIsRefused() throws {
        var rig = try Rig()
        #expect(rig.run(sudoUID: nil) == 1)
        #expect(rig.err.first?.hasPrefix("run with sudo from the Owner's account") == true)
        #expect(rig.run(sudoUID: "0") == 1)
        #expect(rig.calls.items.isEmpty)
    }

    @Test func missingBuildOutputIsNamed() throws {
        var rig = try Rig()
        try FileManager.default.removeItem(at: rig.source.appendingPathComponent("com.headlessmac.agent.plist"))
        #expect(rig.run() == 1)
        #expect(rig.err.first?.contains("missing com.headlessmac.agent.plist") == true)
    }

    @Test func installsFilesOwnerPlistsAndLink() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let fm = FileManager.default
        let dir = rig.path(InstallPaths.directory)
        #expect(try Data(contentsOf: dir.appendingPathComponent("headlessd")) == Data("daemon".utf8))
        #expect(try Data(contentsOf: dir.appendingPathComponent("headless")) == Data("cli".utf8))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("HeadlessMacAgent.app/Contents/MacOS/headless-agent").path))
        #expect(OwnerFile.read(rig.path(InstallPaths.ownerFile)) == 501)
        // The daemon and `headless check` read the same file.
        #expect(Probes(ownerFile: rig.path(InstallPaths.ownerFile).path).ownerUID() == 501)

        for (plist, body) in [(InstallPaths.daemonPlist, "<plist daemon/>"), (InstallPaths.agentPlist, "<plist agent/>")] {
            let url = rig.path(plist)
            #expect(try Data(contentsOf: url) == Data(body.utf8))
            #expect((try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) == 0o644)
        }
        #expect(try fm.destinationOfSymbolicLink(atPath: rig.path(InstallPaths.link).path)
                == dir.appendingPathComponent("headless").path)
        #expect(rig.out.last == "Next: run `headless check`.")
        #expect(rig.err.isEmpty)
    }

    @Test func bootsOutThenBootstrapsBothJobsAndChangesNoSetting() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let daemonPlist = rig.path(InstallPaths.daemonPlist).path
        let agentPlist = rig.path(InstallPaths.agentPlist).path
        let launchctl = rig.calls.items.filter { $0[0] == "/bin/launchctl" }.map { Array($0.dropFirst()) }
        #expect(launchctl == [
            ["bootout", "system/com.headlessmac.daemon"],
            ["bootstrap", "system", daemonPlist],
            ["bootout", "gui/501/com.headlessmac.agent"],
            ["bootstrap", "gui/501", agentPlist],
        ])
        // Only launchctl, the signature check and the firewall allow-list run: no pmset, defaults or nvram
        // (no power setting changes).
        #expect(Set(rig.calls.items.map { $0[0] }) == ["/bin/launchctl", "/usr/bin/codesign", Installer.socketfilterfw])
    }

    @Test func addsHeadlessdToTheFirewallAllowedListBeforeLoadingTheDaemon() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let headlessd = rig.path(InstallPaths.directory).appendingPathComponent("headlessd").path
        let items = rig.calls.items
        let fw = items.filter { $0[0] == Installer.socketfilterfw }.map { Array($0.dropFirst()) }
        #expect(fw == [["--add", headlessd], ["--unblockapp", headlessd]])
        let firstFW = try #require(items.firstIndex { $0[0] == Installer.socketfilterfw })
        let bootstrap = try #require(items.firstIndex { $0.count > 1 && $0[1] == "bootstrap" })
        #expect(firstFW < bootstrap)
        #expect(rig.out.contains("Allowed headlessd through the application firewall"))
    }

    @Test func firewallFailureOnlyWarns() throws {
        var rig = try Rig()
        rig.status["socketfilterfw --add \(rig.path(InstallPaths.directory).appendingPathComponent("headlessd").path)"] = 1
        #expect(rig.run() == 0)
        #expect(rig.err.count == 1)
        #expect(rig.err[0].hasPrefix("Note: could not add headlessd to the application firewall"))
        // --unblockapp is not tried after --add failed; the daemon still loads.
        #expect(!rig.calls.items.contains { $0.dropFirst().first == "--unblockapp" })
        #expect(rig.out.contains("Loaded com.headlessmac.daemon"))
    }

    @Test func reinstallKeepsStateAndLedgerAndReplacesBinaries() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let dir = rig.path(InstallPaths.directory)
        try Data("{\"state\":1}".utf8).write(to: dir.appendingPathComponent("state.json"))
        try Data("[\"ledger\"]".utf8).write(to: dir.appendingPathComponent("ledger.json"))
        try Data("daemon v2".utf8).write(to: rig.source.appendingPathComponent("headlessd"))

        #expect(rig.run() == 0)
        #expect(try Data(contentsOf: dir.appendingPathComponent("state.json")) == Data("{\"state\":1}".utf8))
        #expect(try Data(contentsOf: dir.appendingPathComponent("ledger.json")) == Data("[\"ledger\"]".utf8))
        #expect(try Data(contentsOf: dir.appendingPathComponent("headlessd")) == Data("daemon v2".utf8))
    }

    @Test func noGUISessionOnlyWarnsAboutTheAgent() throws {
        var rig = try Rig()
        rig.status["launchctl bootstrap gui/501"] = 5
        #expect(rig.run() == 0)
        #expect(rig.err.count == 1)
        #expect(rig.err[0].hasPrefix("Note: com.headlessmac.agent starts at the Owner's next login"))
        #expect(rig.out.contains("Loaded com.headlessmac.daemon"))
    }

    @Test func daemonLoadFailureFailsInstall() throws {
        var rig = try Rig()
        rig.status["launchctl bootstrap system"] = 5
        #expect(rig.run() == 1)
        #expect(rig.err.last?.hasPrefix("could not load com.headlessmac.daemon") == true)
        // Retried before giving up.
        #expect(rig.calls.items.filter { $0.dropFirst().first == "bootstrap" }.count == 3)
    }

    @Test func refusesToInstallFromTheInstalledCopy() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let installed = rig.path(InstallPaths.directory)
        for name in ["com.headlessmac.daemon.plist", "com.headlessmac.agent.plist"] {
            try FileManager.default.copyItem(at: rig.source.appendingPathComponent(name), to: installed.appendingPathComponent(name))
        }
        #expect(rig.run(source: installed) == 1)
        #expect(rig.err.last?.contains("not the installed copy") == true)
    }
}
