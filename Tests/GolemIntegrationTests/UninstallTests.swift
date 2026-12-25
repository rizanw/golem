import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golemd
@testable import golem

/// `sudo golem uninstall [--yes] [--purge]` against a temp root, a real Controller on a temp socket backed by a
/// file StateStore in that root, and a fake launchctl.
@Suite("Uninstall", .serialized)
struct UninstallTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _items: [[String]] = []
        var items: [[String]] { lock.withLock { _items } }
        func add(_ c: [String]) { lock.withLock { _items.append(c) } }
    }

    final class Rig {
        let root: URL
        let dir: URL
        let sock = "/tmp/golem-un-\(UUID().uuidString.prefix(8)).sock"
        let calls = Calls()
        let queue = DispatchQueue(label: "test.uninstall")
        let power = FakePowerControl()
        var server: IPCServer?
        var out: [String] = []
        var err: [String] = []
        /// Run when the fake launchctl is asked to kickstart the agent.
        var onAgentKickstart: () -> Void = {}
        /// Exit status the fake pfctl returns.
        var pfctlStatus: Int32 = 0
        let tailscale = FakeTailscale()

        init(daemon: Bool = true, state: State? = nil, ledger: [LedgerEntry] = [], lid: LidState = .open) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("golem-uninstall-\(UUID().uuidString)")
            dir = root.appendingPathComponent(String(InstallPaths.directory.dropFirst()))
            let store = StateStore(directory: dir)
            if let state { try store.save(state) }
            if !ledger.isEmpty { try store.saveLedger(ledger) }
            try store.saveOwner(uid: getuid())
            for path in [InstallPaths.daemonPlist, InstallPaths.agentPlist] {
                try AtomicFile.write(Data("<plist/>".utf8), to: url(path))
            }
            let link = url(InstallPaths.link)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appendingPathComponent("golem").path)
            try Data("cli".utf8).write(to: dir.appendingPathComponent("golem"))
            try Data("daemon".utf8).write(to: dir.appendingPathComponent("golemd"))
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("\(InstallPaths.agentApp)/Contents"),
                                                    withIntermediateDirectories: true)
            try AtomicFile.write(Data("log\n".utf8), to: url(InstallPaths.logFile))

            power.lid = lid
            if daemon {
                let s = IPCServer(path: sock, queue: queue, log: { _ in })
                let c = Controller(store: StateStore(directory: dir), power: power, source: FakePowerSource(.mains),
                                   agent: s, stats: nil, log: { _ in })
                s.controller = c
                try queue.sync { try s.start() }
                server = s
            }
        }

        deinit { if let server { queue.sync { server.stop() } } }

        func url(_ abs: String) -> URL { root.appendingPathComponent(String(abs.dropFirst())) }
        func exists(_ abs: String) -> Bool {
            let p = url(abs).path
            return FileManager.default.fileExists(atPath: p) || (try? FileManager.default.destinationOfSymbolicLink(atPath: p)) != nil
        }
        var launchctl: [[String]] { calls.items.filter { $0[0] == "/bin/launchctl" }.map { Array($0.dropFirst()) } }
        var pfctl: [[String]] { calls.items.filter { $0[0] == PacketFilter.pfctl }.map { Array($0.dropFirst()) } }
        /// Every tool call in order, as `tool args…`, to check what ran before what.
        var order: [String] { calls.items.map { $0.joined(separator: " ") } }

        func send(_ r: Request) throws -> Response { try IPCClient(path: sock).send(r) }

        func run(_ args: [String] = ["uninstall", "--yes"], euid: uid_t = 0) -> Int32 {
            let calls = self.calls
            let kick = { [unowned self] in self.onAgentKickstart() }
            let pfctlStatus = self.pfctlStatus
            var o: [String] = [], e: [String] = []
            var env = CLIEnv(socketPath: sock, out: { o.append($0) }, err: { e.append($0) }, timeZone: .gmt)
            env.install = InstallEnv(
                euid: euid, environment: ["SUDO_UID": "\(getuid())"],
                source: root, root: root,
                run: { tool, args in
                    calls.add([tool] + args)
                    if tool == PacketFilter.pfctl { return (pfctlStatus, pfctlStatus == 0 ? "" : "pfctl: Operation not permitted") }
                    if args.first == "kickstart", args.last?.hasSuffix(InstallPaths.agentLabel) == true { kick() }
                    // A booted-out daemon: kickstart fails, as launchd does for an unknown service.
                    if args.first == "kickstart" { return (113, "Could not find service") }
                    return (0, "")
                },
                chownToRoot: false, pause: { _ in })
            let tailscale = self.tailscale
            env.install.tailscale = { _ in tailscale }
            let code = CLI.run(args, env: env)
            out = o
            err = e
            return code
        }

        /// Programs, plists and link gone; the owner's data kept, or with `purged` the whole directory and log gone.
        func assertRemoved(purged: Bool = false) {
            for p in InstallPaths.programs + [InstallPaths.daemonPlist, InstallPaths.agentPlist, InstallPaths.link] {
                #expect(!exists(p), "left behind: \(p)")
            }
            if purged {
                #expect(!exists(InstallPaths.directory) && !exists(InstallPaths.logFile))
            } else {
                #expect(exists(InstallPaths.ownerFile) && exists(InstallPaths.logFile))
            }
        }

        func assertNothingRemoved() {
            for p in [InstallPaths.directory, InstallPaths.daemonPlist, InstallPaths.agentPlist, InstallPaths.link] {
                #expect(exists(p), "removed: \(p)")
            }
            #expect(!launchctl.contains { $0.first == "bootout" })
            #expect(pfctl.isEmpty)
        }
    }

    @Test func withoutRootSaysRunWithSudo() throws {
        let rig = try Rig()
        #expect(rig.run(euid: 501) == 1)
        #expect(rig.err == ["run with sudo"])
        rig.assertNothingRemoved()
    }

    @Test func turnsModeOffRestoresTheLedgerThenRemovesEverything() throws {
        let rig = try Rig()
        guard case .ok = try rig.send(.command(.setMode(true), confirm: false)) else { Issue.record("on failed"); return }
        #expect(rig.power.sleepDisabledValue)

        #expect(rig.run() == 0)
        #expect(!rig.power.sleepDisabledValue)          // the ledger's `before` value is back
        #expect(rig.out.first == "Headless mode: off")
        #expect(rig.out.contains("Removed Golem."))
        #expect(rig.launchctl == [
            ["bootout", "gui/\(getuid())/\(InstallPaths.agentLabel)"],
            ["bootout", "system/\(InstallPaths.daemonLabel)"],
        ])
        rig.assertRemoved()
    }

    @Test func settingChangedByHandIsLeftAndNamed() throws {
        let rig = try Rig()
        guard case .ok = try rig.send(.command(.setMode(true), confirm: false)) else { Issue.record("on failed"); return }
        rig.power.autorestartValue = false               // the owner turned it off by hand while on
        #expect(rig.run() == 0)
        #expect(rig.out.contains { $0.hasPrefix("Left unchanged (changed by hand):") })
        #expect(rig.power.autorestartValue == false)
        rig.assertRemoved()
    }

    @Test func sleepRiskWithoutYesOffTerminalExits4AndRemovesNothing() throws {
        let rig = try Rig(lid: .closed)
        guard case .ok = try rig.send(.command(.setMode(true), confirm: true)) else { Issue.record("on failed"); return }
        #expect(rig.run(["uninstall"]) == 4)
        #expect(rig.err.last?.contains("--yes") == true)
        rig.assertNothingRemoved()
        #expect(rig.power.sleepDisabledValue)            // still on: nothing changed
    }

    @Test func pendingSnapshotWithNoAgentFailsAndRemovesNothing() throws {
        var st = State.initial
        st.headlessMode = true
        st.deviceSnapshots[.display] = .display(brightness: 0.6)
        let rig = try Rig(state: st)
        #expect(rig.run() == 1)
        #expect(rig.err.last?.contains("the agent did not restore: display") == true)
        #expect(rig.launchctl.contains(["kickstart", "gui/\(getuid())/\(InstallPaths.agentLabel)"]))
        rig.assertNothingRemoved()
    }

    @Test func agentRestoringAfterKickstartLetsRemovalFinish() throws {
        var st = State.initial
        st.headlessMode = true
        st.deviceSnapshots[.display] = .display(brightness: 0.6)
        let rig = try Rig(state: st)
        // The agent comes back, restores the display and clears its snapshot.
        rig.onAgentKickstart = { [unowned rig] in _ = try? rig.send(.snapshot(.display, nil)) }
        #expect(rig.run() == 0)
        rig.assertRemoved()
    }

    @Test func daemonDownIsStartedFirst() throws {
        let rig = try Rig(daemon: false, ledger: [LedgerEntry(setting: "SleepDisabled", before: "0", applied: "1")])
        #expect(rig.run() == 1)                          // the fake never brings it up
        #expect(rig.err.last?.hasPrefix("could not start golemd, so nothing was restored or removed") == true)
        #expect(Array(rig.launchctl.prefix(2)) == [
            ["kickstart", "system/\(InstallPaths.daemonLabel)"],
            ["bootstrap", "system", rig.url(InstallPaths.daemonPlist).path],
        ])
        rig.assertNothingRemoved()
    }

    @Test func daemonDownWithNothingToRestoreStillRemoves() throws {
        let rig = try Rig(daemon: false, state: .initial)
        #expect(rig.run() == 0)
        #expect(rig.out.contains("golemd is not running; nothing to restore"))
        rig.assertRemoved()
    }

    @Test func ownerDataIsKeptAndListedWithoutPurge() throws {
        let rig = try Rig()
        guard case .ok = try rig.send(.command(.setMode(true), confirm: false)) else { Issue.record("on failed"); return }
        let store = StateStore(directory: rig.dir)
        try store.saveHeartbeat("https://hc-ping.com/secret-uuid")
        #expect(rig.run() == 0)
        rig.assertRemoved()
        for name in ["owner.json", "state.json", "ledger.json", "heartbeat.json"] {
            #expect(FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent(name).path), "\(name)")
        }
        let kept = try #require(rig.out.firstIndex(of: "Kept your settings and logs in:"))
        let listed = rig.out[(kept + 1)...].prefix { $0.hasPrefix("  ") }.map { $0.trimmingCharacters(in: .whitespaces) }
        // Only the files that exist, in the order `InstallPaths.ownerData` lists them.
        #expect(listed == InstallPaths.ownerData.filter { rig.exists($0) })
        #expect(listed.contains(InstallPaths.ownerFile) && listed.contains(InstallPaths.logFile))
        #expect(!listed.contains(InstallPaths.directory + "/web-password.json"))
        #expect(rig.out.last?.hasPrefix("To delete them: sudo rm -rf") == true)
    }

    @Test func purgeDeletesStateLedgerHeartbeatAndTheLog() throws {
        let rig = try Rig()
        guard case .ok = try rig.send(.command(.setMode(true), confirm: false)) else { Issue.record("on failed"); return }
        try StateStore(directory: rig.dir).saveHeartbeat("https://hc-ping.com/secret-uuid")
        #expect(FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("state.json").path))
        #expect(rig.run(["uninstall", "--yes", "--purge"]) == 0)
        rig.assertRemoved(purged: true)
        #expect(rig.out.last == "Removed Golem.")
        #expect(!rig.out.contains("Kept your settings and logs in:"))
    }

    @Test func pathListsMatchTheDesign() {
        #expect(InstallPaths.programs.map { URL(fileURLWithPath: $0).lastPathComponent } == ["golemd", "golem", "GolemAgent.app"])
        #expect(InstallPaths.programs.allSatisfy { $0.hasPrefix(InstallPaths.directory + "/") })
        #expect(InstallPaths.ownerData.contains(InstallPaths.ownerFile))
        #expect(Set(InstallPaths.ownerData).isDisjoint(with: InstallPaths.programs))
    }

    @Test func helpOffersPurge() {
        #expect(Golem.helpMessage(for: Uninstall.self, columns: 1_000).contains("--purge"))
    }
}

@Suite("Uninstall pf anchor", .serialized)
struct UninstallPacketFilterTests {
    typealias Rig = UninstallTests.Rig

    private func served(_ s: TailscaleFacts.Serve?) -> TailscaleFacts {
        TailscaleFacts(installed: true, backend: .running, dnsName: "mac.example.ts.net", serve: s)
    }

    @Test func removesOurTailscaleAddress() throws {
        let rig = try Rig()
        rig.tailscale.state = served(.ours)
        #expect(rig.run() == 0)
        #expect(rig.tailscale.calls == [.facts, .closeServe])
        #expect(rig.err.isEmpty)
        rig.assertRemoved()
    }

    @Test(arguments: [TailscaleFacts.Serve.foreign, .absent])
    func leavesAnyOtherServeConfigAlone(_ serve: TailscaleFacts.Serve) throws {
        let rig = try Rig()
        rig.tailscale.state = served(serve)
        #expect(rig.run() == 0)
        #expect(rig.tailscale.calls == [.facts])
        #expect(rig.err.isEmpty)
    }

    @Test func failedServeRemovalWarnsAndStillRemoves() throws {
        let rig = try Rig()
        rig.tailscale.state = served(.ours)
        rig.tailscale.failClose = TailscaleError.timedOut(command: "serve")
        #expect(rig.run() == 0)
        #expect(rig.err.contains { $0.contains("sudo tailscale serve --https=443 off") })
        rig.assertRemoved()
    }

    @Test(arguments: [true, false])
    func unreadableServeWarnsOnlyWhenRemoteAccessWasOn(_ on: Bool) throws {
        var st = State.initial
        st.remoteAccess = on
        let rig = try Rig(state: st)
        rig.tailscale.failFacts = "timed out"
        #expect(rig.run() == 0)
        #expect(rig.tailscale.calls == [.facts])
        #expect(rig.err.contains { $0.contains("Tailscale address") } == on)
        rig.assertRemoved()
    }

    @Test func refusedUninstallLeavesServeAlone() throws {
        let rig = try Rig()
        rig.tailscale.state = served(.ours)
        #expect(rig.run(euid: 501) == 1)
        #expect(rig.tailscale.calls.isEmpty)
    }

    @Test func clearsTheAnchorAfterTheDaemonIsBootedOut() throws {
        let rig = try Rig()
        #expect(rig.run() == 0)
        #expect(rig.pfctl == [["-a", pfAnchor, "-F", "rules"]])
        let bootout = rig.order.firstIndex(of: "/bin/launchctl bootout system/\(InstallPaths.daemonLabel)")
        let flush = rig.order.firstIndex(of: "\(PacketFilter.pfctl) -a \(pfAnchor) -F rules")
        #expect(bootout != nil && flush != nil && bootout! < flush!)
        #expect(rig.err.isEmpty)
        rig.assertRemoved()
    }

    @Test func failedClearWarnsAndStillRemoves() throws {
        let rig = try Rig()
        rig.pfctlStatus = 1
        #expect(rig.run() == 0)
        #expect(rig.err.contains { $0.hasPrefix("Warning: could not clear the pf anchor \(pfAnchor)") })
        #expect(rig.out.contains("Removed Golem."))
        rig.assertRemoved()
    }

    @Test func refusedUninstallLeavesPfAlone() throws {
        let rig = try Rig()
        #expect(rig.run(euid: 501) == 1)
        #expect(rig.pfctl.isEmpty)
    }
}
