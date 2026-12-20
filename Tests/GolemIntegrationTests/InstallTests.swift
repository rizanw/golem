import Foundation
import Testing
import GolemCore
import GolemSystem
@testable import golem

/// `sudo golem install` against a temp root with a fake launchctl.
@Suite("Install")
struct InstallTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var _items: [[String]] = []
        var items: [[String]] { lock.withLock { _items } }
        func add(_ c: [String]) { lock.withLock { _items.append(c) } }
    }

    static let releaseSHA = String(repeating: "ab", count: 32)
    static let localSHA = String(repeating: "cd", count: 32)

    /// Signature facts by program name; a program not listed is release-signed.
    struct FakeSignatures: CodeSignatureReading {
        var byName: [String: (valid: Bool, adHoc: Bool, sha: String?)] = [:]
        func facts(at path: URL) -> SignatureFacts {
            let f = byName[path.lastPathComponent] ?? (true, false, InstallTests.releaseSHA)
            return SignatureFacts(path: path.path, valid: f.valid, adHoc: f.adHoc, leafSHA256: f.sha)
        }
    }

    struct Rig {
        let source: URL
        let root: URL
        let calls = Calls()
        var out: [String] = []
        var err: [String] = []
        /// Exit status per "tool verb domain", e.g. "launchctl bootstrap gui/501".
        var status: [String: Int32] = [:]
        var signatures = FakeSignatures()
        /// When set, used instead of `signatures`, e.g. the live reader.
        var reader: (any CodeSignatureReading)?

        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("golem-install-\(UUID().uuidString)")
            source = base.appendingPathComponent("dist")
            root = base.appendingPathComponent("root")
            let fm = FileManager.default
            try fm.createDirectory(at: source.appendingPathComponent("GolemAgent.app/Contents/MacOS"), withIntermediateDirectories: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("daemon".utf8).write(to: source.appendingPathComponent("golemd"))
            try Data("cli".utf8).write(to: source.appendingPathComponent("golem"))
            try Data("agent".utf8).write(to: source.appendingPathComponent("GolemAgent.app/Contents/MacOS/golem-agent"))
            try Data("<plist daemon/>".utf8).write(to: source.appendingPathComponent("xyz.rzndwb.golem.daemon.plist"))
            try Data("<plist agent/>".utf8).write(to: source.appendingPathComponent("xyz.rzndwb.golem.agent.plist"))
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
                pause: { _ in },
                signatures: reader ?? signatures,
                releaseSHA256: InstallTests.releaseSHA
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
        #expect(rig.err.first?.hasPrefix("run with sudo from the owner's account") == true)
        #expect(rig.run(sudoUID: "0") == 1)
        #expect(rig.calls.items.isEmpty)
    }

    @Test func missingBuildOutputIsNamed() throws {
        var rig = try Rig()
        try FileManager.default.removeItem(at: rig.source.appendingPathComponent("xyz.rzndwb.golem.agent.plist"))
        #expect(rig.run() == 1)
        #expect(rig.err.first?.contains("missing xyz.rzndwb.golem.agent.plist") == true)
    }

    @Test func installsFilesOwnerPlistsAndLink() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let fm = FileManager.default
        let dir = rig.path(InstallPaths.directory)
        #expect(try Data(contentsOf: dir.appendingPathComponent("golemd")) == Data("daemon".utf8))
        #expect(try Data(contentsOf: dir.appendingPathComponent("golem")) == Data("cli".utf8))
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("GolemAgent.app/Contents/MacOS/golem-agent").path))
        #expect(OwnerFile.read(rig.path(InstallPaths.ownerFile)) == 501)
        // The daemon and `golem check` read the same file.
        #expect(Probes(ownerFile: rig.path(InstallPaths.ownerFile).path).ownerUID() == 501)

        for (plist, body) in [(InstallPaths.daemonPlist, "<plist daemon/>"), (InstallPaths.agentPlist, "<plist agent/>")] {
            let url = rig.path(plist)
            #expect(try Data(contentsOf: url) == Data(body.utf8))
            #expect((try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) == 0o644)
        }
        #expect(try fm.destinationOfSymbolicLink(atPath: rig.path(InstallPaths.link).path)
                == dir.appendingPathComponent("golem").path)
        #expect(rig.out.last == "Next: run `golem check`.")
        #expect(rig.err.isEmpty)
    }

    @Test func bootsOutThenBootstrapsBothJobsAndChangesNoSetting() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let daemonPlist = rig.path(InstallPaths.daemonPlist).path
        let agentPlist = rig.path(InstallPaths.agentPlist).path
        let launchctl = rig.calls.items.filter { $0[0] == "/bin/launchctl" }.map { Array($0.dropFirst()) }
        #expect(launchctl == [
            ["bootout", "system/xyz.rzndwb.golem.daemon"],
            ["bootstrap", "system", daemonPlist],
            ["bootout", "gui/501/xyz.rzndwb.golem.agent"],
            ["bootstrap", "gui/501", agentPlist],
        ])
        // Only launchctl and the firewall allow-list run: no pmset, defaults, nvram or codesign
        // (no power setting changes; signatures are read before the copy, not checked after it).
        #expect(Set(rig.calls.items.map { $0[0] }) == ["/bin/launchctl", Installer.socketfilterfw])
    }

    @Test func addsGolemdToTheFirewallAllowedListBeforeLoadingTheDaemon() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let golemd = rig.path(InstallPaths.directory).appendingPathComponent("golemd").path
        let items = rig.calls.items
        let fw = items.filter { $0[0] == Installer.socketfilterfw }.map { Array($0.dropFirst()) }
        #expect(fw == [["--add", golemd], ["--unblockapp", golemd]])
        let firstFW = try #require(items.firstIndex { $0[0] == Installer.socketfilterfw })
        let bootstrap = try #require(items.firstIndex { $0.count > 1 && $0[1] == "bootstrap" })
        #expect(firstFW < bootstrap)
        #expect(rig.out.contains("Allowed golemd through the application firewall"))
    }

    @Test func firewallFailureOnlyWarns() throws {
        var rig = try Rig()
        rig.status["socketfilterfw --add \(rig.path(InstallPaths.directory).appendingPathComponent("golemd").path)"] = 1
        #expect(rig.run() == 0)
        #expect(rig.err.count == 1)
        #expect(rig.err[0].hasPrefix("Note: could not add golemd to the application firewall"))
        // --unblockapp is not tried after --add failed; the daemon still loads.
        #expect(!rig.calls.items.contains { $0.dropFirst().first == "--unblockapp" })
        #expect(rig.out.contains("Loaded xyz.rzndwb.golem.daemon"))
    }

    @Test func reinstallKeepsStateAndLedgerAndReplacesBinaries() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let dir = rig.path(InstallPaths.directory)
        try Data("{\"state\":1}".utf8).write(to: dir.appendingPathComponent("state.json"))
        try Data("[\"ledger\"]".utf8).write(to: dir.appendingPathComponent("ledger.json"))
        try Data("daemon v2".utf8).write(to: rig.source.appendingPathComponent("golemd"))

        #expect(rig.run() == 0)
        #expect(try Data(contentsOf: dir.appendingPathComponent("state.json")) == Data("{\"state\":1}".utf8))
        #expect(try Data(contentsOf: dir.appendingPathComponent("ledger.json")) == Data("[\"ledger\"]".utf8))
        #expect(try Data(contentsOf: dir.appendingPathComponent("golemd")) == Data("daemon v2".utf8))
    }

    @Test func noGUISessionOnlyWarnsAboutTheAgent() throws {
        var rig = try Rig()
        rig.status["launchctl bootstrap gui/501"] = 5
        #expect(rig.run() == 0)
        #expect(rig.err.count == 1)
        #expect(rig.err[0].hasPrefix("Note: xyz.rzndwb.golem.agent starts at the owner's next login"))
        #expect(rig.out.contains("Loaded xyz.rzndwb.golem.daemon"))
    }

    @Test func daemonLoadFailureFailsInstall() throws {
        var rig = try Rig()
        rig.status["launchctl bootstrap system"] = 5
        #expect(rig.run() == 1)
        #expect(rig.err.last?.hasPrefix("could not load xyz.rzndwb.golem.daemon") == true)
        // Retried before giving up.
        #expect(rig.calls.items.filter { $0.dropFirst().first == "bootstrap" }.count == 3)
    }

    /// The installed copy holds no plists; the refusal still comes first and names both obtain paths.
    @Test func refusesToInstallFromTheInstalledCopy() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let calls = rig.calls.items.count
        #expect(rig.run(source: rig.path(InstallPaths.directory)) == 1)
        let message = try #require(rig.err.last)
        #expect(message.contains("not the installed copy"))
        #expect(message.contains(ObtainText.paths))
        #expect(rig.calls.items.count == calls)
    }

    /// With a Homebrew release present, the refusal names the command that installs it, and runs nothing.
    @Test func installedCopyNamesTheKegCommandWhenHomebrewHasGolem() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let keg = rig.path(Installer.kegGolem)
        try FileManager.default.createDirectory(at: keg.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("cli".utf8).write(to: keg)
        let calls = rig.calls.items.count
        #expect(rig.run(source: rig.path(InstallPaths.directory)) == 1)
        #expect(rig.err.last == "install runs from the Homebrew release, not the installed copy: run `sudo /opt/homebrew/bin/golem install`")
        #expect(rig.calls.items.count == calls)
    }

    // MARK: signatures

    @Test(arguments: [
        ("golemd", (false, false, InstallTests.releaseSHA as String?), "golemd has an invalid code signature"),
        ("GolemAgent.app", (true, true, nil), "GolemAgent.app is ad-hoc signed"),
        ("golem", (true, false, nil), "golem is signed without a certificate"),
        ("golem", (true, false, InstallTests.localSHA), "signed with different certificates"),
    ] as [(String, (Bool, Bool, String?), String)])
    func refusedSetCopiesNothing(name: String, facts: (Bool, Bool, String?), reason: String) throws {
        var rig = try Rig()
        rig.signatures.byName[name] = (facts.0, facts.1, facts.2)
        #expect(rig.run() == 1)
        let message = try #require(rig.err.last)
        #expect(message.hasPrefix("not installed: "))
        #expect(message.contains(reason))
        #expect(message.contains(ObtainText.paths))
        #expect(rig.calls.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: rig.path(InstallPaths.directory).path))
        #expect(!FileManager.default.fileExists(atPath: rig.path(InstallPaths.link).path))
    }

    @Test func refusedReinstallLeavesTheInstalledCopyUnchanged() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        let golemd = rig.path(InstallPaths.directory).appendingPathComponent("golemd")
        try Data("new daemon".utf8).write(to: rig.source.appendingPathComponent("golemd"))
        rig.signatures.byName["golemd"] = (true, true, nil)
        #expect(rig.run() == 1)
        #expect(try Data(contentsOf: golemd) == Data("daemon".utf8))
    }

    @Test func localCertificateInstallsWithAWarning() throws {
        var rig = try Rig()
        for name in ["golemd", "golem", "GolemAgent.app"] { rig.signatures.byName[name] = (true, false, InstallTests.localSHA) }
        #expect(rig.run() == 0)
        #expect(rig.err.contains { $0.hasPrefix("Warning: ") && $0.contains("Input Monitoring") })
        #expect(FileManager.default.fileExists(atPath: rig.path(InstallPaths.directory).appendingPathComponent("golemd").path))
    }

    @Test func releaseCertificateInstallsWithoutAWarning() throws {
        var rig = try Rig()
        #expect(rig.run() == 0)
        #expect(!rig.err.contains { $0.hasPrefix("Warning: ") })
    }

    /// `dist/` from `scripts/build.sh`, when it has been built.
    static let dist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("dist")
    static let hasDist = FileManager.default.fileExists(atPath: dist.appendingPathComponent("GolemAgent.app").path)

    /// The live reader against the real build output: a locally signed `dist/` installs with the warning,
    /// and the same set with one or every program re-signed ad hoc is refused before anything is copied.
    @Test(.enabled(if: InstallTests.hasDist, "run scripts/build.sh first"), .serialized,
          arguments: [[], ["golem"], ["golemd", "golem", "GolemAgent.app"]])
    func liveReaderOnTheBuildOutput(adHoc: [String]) throws {
        var rig = try Rig()
        let fm = FileManager.default
        try fm.removeItem(at: rig.source)
        try fm.copyItem(at: InstallTests.dist, to: rig.source)
        for name in adHoc {
            let sign = try #require(InstallEnv.launch("/usr/bin/codesign",
                                                      ["--force", "--deep", "--sign", "-", rig.source.appendingPathComponent(name).path]))
            #expect(sign.status == 0, "\(sign.output)")
        }
        rig.reader = CodeSignature()
        let installed = rig.path(InstallPaths.directory).appendingPathComponent("golemd")
        if adHoc.isEmpty {
            #expect(rig.run() == 0, "\(rig.err)")
            #expect(rig.err.contains { $0.hasPrefix("Warning: ") && $0.contains("Input Monitoring") })
            #expect(fm.fileExists(atPath: installed.path))
        } else {
            #expect(rig.run() == 1)
            let message = try #require(rig.err.last)
            #expect(message.hasPrefix("not installed: ") && message.contains("ad-hoc signed"))
            #expect(rig.calls.items.isEmpty)
            #expect(!fm.fileExists(atPath: rig.path(InstallPaths.directory).path))
        }
    }

    /// The live reader against real files: an Apple-signed tool and an unsigned file.
    @Test func liveReaderReadsRealSignatures() throws {
        let ls = CodeSignature().facts(at: URL(fileURLWithPath: "/bin/ls"))
        #expect(ls.valid && !ls.adHoc)
        let sha = try #require(ls.leafSHA256)
        #expect(sha.count == 64 && sha.allSatisfy { "0123456789abcdef".contains($0) })

        let rig = try Rig()
        let unsigned = CodeSignature().facts(at: rig.source.appendingPathComponent("golemd"))
        #expect(!unsigned.valid && unsigned.leafSHA256 == nil)

        // An ad-hoc signature is valid but has no certificate behind it.
        let adHoc = rig.source.appendingPathComponent("adhoc")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: adHoc)
        let sign = try #require(InstallEnv.launch("/usr/bin/codesign", ["--force", "--sign", "-", adHoc.path]))
        #expect(sign.status == 0, "\(sign.output)")
        let facts = CodeSignature().facts(at: adHoc)
        #expect(facts.adHoc && facts.leafSHA256 == nil)
    }
}
