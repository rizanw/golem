import ArgumentParser
import Foundation
import GolemCore
import GolemSystem

/// `sudo golem install`: copies the build output into place, writes both
/// launchd plists and `owner.json`, links `/usr/local/bin/golem` and loads both jobs.
/// It changes no system setting: settings change only when headless mode goes on.
/// Re-running it after a rebuild is safe: `state.json` and `ledger.json` are never touched.
struct Install: GolemCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install Golem from the build output (run with sudo).",
        discussion: "Run it from a Homebrew install (`sudo golem install`) or the build output (`sudo ./dist/golem install`).\n\(ObtainText.paths)"
    )

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try Installer(env: env.install, out: env.out, err: env.err).run()
    }
}

/// The two ways to obtain Golem, named in install and uninstall help and in every error that says to
/// obtain or reinstall it.
enum ObtainText {
    static let paths = "Get Golem with `brew install rizanw/tap/golem`, or build it from source: see CONTRIBUTING.md."
}

/// What install touches outside itself, so tests can run it against a temp root without root rights.
struct InstallEnv {
    var euid: uid_t
    var environment: [String: String]
    /// The directory holding the build output: `golemd`, `golem`, the agent app and both plists.
    var source: URL
    /// Prefix for every absolute install path; `/` on a real install.
    var root: URL
    /// Runs a tool; output holds stdout and stderr. nil when it cannot be launched.
    var run: Probes.Runner
    /// Whether to make everything install writes owned by root:wheel. Off in tests, which do not run as root.
    var chownToRoot: Bool
    var pause: (TimeInterval) -> Void
    /// Reads each program's code signature before anything is copied.
    var signatures: any CodeSignatureReading = CodeSignature()
    /// The release certificate's fingerprint; a set signed with another certificate installs with a warning.
    var releaseSHA256: String = ReleaseCertificate.sha256
    /// Tailscale for the given owner, used by uninstall. nil unless set, so no test reaches the real one by accident.
    var tailscale: ((UInt32?) -> any TailscaleControlling)?

    static func live() -> InstallEnv {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return InstallEnv(
            euid: geteuid(),
            environment: ProcessInfo.processInfo.environment,
            source: exe.resolvingSymlinksInPath().deletingLastPathComponent(),
            root: URL(fileURLWithPath: "/", isDirectory: true),
            run: InstallEnv.launch,
            chownToRoot: true,
            pause: { Thread.sleep(forTimeInterval: $0) },
            tailscale: { Tailscale(ownerUID: $0, webPort: webConsolePort) }
        )
    }

    static func launch(_ path: String, _ args: [String]) -> (status: Int32, output: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

struct Installer {
    static let launchctl = "/bin/launchctl"
    static let socketfilterfw = "/usr/libexec/ApplicationFirewall/socketfilterfw"
    /// The Homebrew release's `golem`, present when Homebrew installed Golem.
    static let kegGolem = "/opt/homebrew/opt/golem/libexec/golem"
    static let notRoot = "run with sudo"

    let env: InstallEnv
    let out: (String) -> Void
    let err: (String) -> Void

    /// An absolute install path under `env.root`.
    func at(_ path: String) -> URL {
        env.root.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
    }

    func run() throws(CLIFailure) {
        guard env.euid == 0 else { throw .failed(Self.notRoot) }
        // Under sudo the real user is in SUDO_UID; getuid() is 0 and must not become the owner.
        guard let raw = env.environment["SUDO_UID"], let owner = UInt32(raw), owner != 0 else {
            throw .failed("\(Self.notRoot) from the owner's account: SUDO_UID is not set, so the owner is unknown")
        }

        let dir = at(InstallPaths.directory)
        let items = ["golemd", "golem", InstallPaths.agentApp]
        let plists = [(InstallPaths.daemonLabel, InstallPaths.daemonPlist), (InstallPaths.agentLabel, InstallPaths.agentPlist)]
        let fm = FileManager.default
        // Check where we are running from first: the installed copy has no plists, so running install from
        // it would otherwise fail below with a misleading "missing file" error.
        let keg = at(Self.kegGolem)
        let kegGolem = fm.fileExists(atPath: keg.path) ? keg.path : nil
        if case .refuse(let reason) = installSource(running: env.source.resolvingSymlinksInPath().standardizedFileURL.path,
                                                    installedDir: dir.resolvingSymlinksInPath().standardizedFileURL.path,
                                                    kegGolem: kegGolem) {
            throw .failed(kegGolem == nil ? "\(reason).\n\(ObtainText.paths)" : reason)
        }
        for name in items + plists.map({ "\($0.0).plist" }) where !fm.fileExists(atPath: env.source.appendingPathComponent(name).path) {
            throw .failed("missing \(name) in \(env.source.path); reinstall Golem.\n\(ObtainText.paths)")
        }

        // 0. Signatures. Checked before anything is copied, so a refused build leaves the installed copy untouched.
        let facts = items.map { env.signatures.facts(at: env.source.appendingPathComponent($0)) }
        switch signatureVerdict(facts, release: env.releaseSHA256) {
        case .install:
            break
        case .installWithWarning(let warning):
            err("Warning: \(warning).")
        case .refuse(let reason):
            throw .failed("not installed: \(reason). Nothing was changed.\n\(ObtainText.paths)")
        }

        do {
            // 1. Program files. Only these are replaced; state.json and ledger.json are kept.
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try setMode(dir, 0o755)
            for name in items {
                let dst = dir.appendingPathComponent(name)
                try replace(dst, with: env.source.appendingPathComponent(name))
                try ownRoot(dst)
            }
            try ownRoot(dir, recursive: false)
            out("Installed to \(InstallPaths.directory)")

            // 2. Owner record.
            let ownerURL = at(InstallPaths.ownerFile)
            try OwnerFile.write(uid: owner, to: ownerURL)
            try ownRoot(ownerURL)
            out("Owner: \(Self.userName(owner)) (uid \(owner))")

            // 3. launchd plists. launchd refuses to load a plist that is not root:wheel 0644.
            for (label, path) in plists {
                let dst = at(path)
                try AtomicFile.write(try Data(contentsOf: env.source.appendingPathComponent("\(label).plist")), to: dst)
                try ownRoot(dst)
            }

            // 4. Command link.
            let link = at(InstallPaths.link)
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil || fm.fileExists(atPath: link.path) {
                try fm.removeItem(at: link)
            }
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appendingPathComponent("golem").path)
            out("Linked \(InstallPaths.link)")
        } catch let failure as CLIFailure {
            throw failure
        } catch {
            throw .failed("install failed: \(error.localizedDescription)")
        }

        // 5. Application firewall. Allow golemd up front, because on a headless Mac nobody is there to answer
        // the "accept incoming connections?" prompt and the web console port would stay blocked. This is
        // harmless when the firewall is off, and a failure only prints a warning.
        allowThroughFirewall(at(InstallPaths.directory).appendingPathComponent("golemd").path)

        // 6. launchd jobs. On a reinstall the running job is booted out first, otherwise bootstrap fails
        // because the job is already loaded.
        let daemon = load(domain: "system", label: InstallPaths.daemonLabel, plist: at(InstallPaths.daemonPlist))
        guard daemon.ok else {
            throw .failed("could not load \(InstallPaths.daemonLabel): \(daemon.detail)")
        }
        out("Loaded \(InstallPaths.daemonLabel)")
        let agent = load(domain: "gui/\(owner)", label: InstallPaths.agentLabel, plist: at(InstallPaths.agentPlist))
        if agent.ok {
            out("Loaded \(InstallPaths.agentLabel)")
        } else {
            // Over SSH with nobody logged in there is no GUI session to load into yet; launchd will start the
            // agent when the owner logs in, so this is only a note.
            err("Note: \(InstallPaths.agentLabel) starts at the owner's next login (\(agent.detail))")
        }
        out("Next: run `golem check`.")
    }

    /// Adds `path` to the application firewall and marks it allowed (`socketfilterfw --add`, then `--unblockapp`).
    private func allowThroughFirewall(_ path: String) {
        for args in [["--add", path], ["--unblockapp", path]] {
            guard let r = env.run(Self.socketfilterfw, args), r.status == 0 else {
                err("Note: could not add golemd to the application firewall's allowed list; "
                    + "allow it in System Settings > Network > Firewall if the web console is blocked")
                return
            }
        }
        out("Allowed golemd through the application firewall")
    }

    /// Unloads the job if it is loaded (`launchctl bootout`, errors ignored), then loads it with `bootstrap`.
    /// Bootstrap is retried a few times because the old job can take a moment to go away.
    private func load(domain: String, label: String, plist: URL) -> (ok: Bool, detail: String) {
        _ = env.run(Self.launchctl, ["bootout", "\(domain)/\(label)"])
        var detail = ""
        for attempt in 0..<3 {
            if attempt > 0 { env.pause(1) }
            guard let r = env.run(Self.launchctl, ["bootstrap", domain, plist.path]) else {
                return (false, "cannot run \(Self.launchctl)")
            }
            if r.status == 0 { return (true, "") }
            let text = r.output.trimmingCharacters(in: .whitespacesAndNewlines)
            detail = text.isEmpty ? "launchctl bootstrap exited \(r.status)" : text
        }
        return (false, detail)
    }

    private func replace(_ dst: URL, with src: URL) throws {
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: dst.path)) != nil || fm.fileExists(atPath: dst.path) {
            try fm.removeItem(at: dst)
        }
        try fm.copyItem(at: src, to: dst)
    }

    private func setMode(_ url: URL, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// Makes `url` owned by root:wheel and, unless `recursive` is false, everything under it too.
    private func ownRoot(_ url: URL, recursive: Bool = true) throws {
        guard env.chownToRoot else { return }
        var paths = [url.path]
        if recursive, let e = FileManager.default.enumerator(atPath: url.path) {
            while let rel = e.nextObject() as? String { paths.append(url.appendingPathComponent(rel).path) }
        }
        for p in paths where lchown(p, 0, 0) != 0 {
            throw AtomicFile.posixError("chown", URL(fileURLWithPath: p))
        }
    }

    static func userName(_ uid: UInt32) -> String {
        guard let pw = getpwuid(uid) else { return "uid \(uid)" }
        return String(cString: pw.pointee.pw_name)
    }
}
