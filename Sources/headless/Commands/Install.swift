import ArgumentParser
import Foundation
import HeadlessSystem

/// `sudo headless install`: copies the build output into place, writes both
/// launchd plists and `owner.json`, links `/usr/local/bin/headless` and loads both jobs.
/// It changes no system setting: settings change only when headless mode goes on.
/// Re-running it after a rebuild is safe: `state.json` and `ledger.json` are never touched.
struct Install: HeadlessCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install Headless_Mac from the build output (run with sudo).",
        discussion: "Run it from the build output: `sudo ./dist/headless install`."
    )

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try Installer(env: env.install, out: env.out, err: env.err).run()
    }
}

/// What install touches outside itself, so tests can run it against a temp root without root rights.
struct InstallEnv {
    var euid: uid_t
    var environment: [String: String]
    /// The directory holding the build output: `headlessd`, `headless`, the agent app and both plists.
    var source: URL
    /// Prefix for every absolute install path; `/` on a real install.
    var root: URL
    /// Runs a tool; output holds stdout and stderr. nil when it cannot be launched.
    var run: Probes.Runner
    /// Sets owner root:wheel on what install writes. Off in tests, which do not run as root.
    var chownToRoot: Bool
    var pause: (TimeInterval) -> Void

    static func live() -> InstallEnv {
        let exe = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return InstallEnv(
            euid: geteuid(),
            environment: ProcessInfo.processInfo.environment,
            source: exe.resolvingSymlinksInPath().deletingLastPathComponent(),
            root: URL(fileURLWithPath: "/", isDirectory: true),
            run: InstallEnv.launch,
            chownToRoot: true,
            pause: { Thread.sleep(forTimeInterval: $0) }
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
    static let codesign = "/usr/bin/codesign"
    static let socketfilterfw = "/usr/libexec/ApplicationFirewall/socketfilterfw"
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
        // Under sudo the real user is in SUDO_UID; getuid() is 0 and must not become the Owner.
        guard let raw = env.environment["SUDO_UID"], let owner = UInt32(raw), owner != 0 else {
            throw .failed("\(Self.notRoot) from the Owner's account: SUDO_UID is not set, so the Owner is unknown")
        }

        let dir = at(InstallPaths.directory)
        let items = ["headlessd", "headless", InstallPaths.agentApp]
        let plists = [(InstallPaths.daemonLabel, InstallPaths.daemonPlist), (InstallPaths.agentLabel, InstallPaths.agentPlist)]
        let fm = FileManager.default
        for name in items + plists.map({ "\($0.0).plist" }) where !fm.fileExists(atPath: env.source.appendingPathComponent(name).path) {
            throw .failed("missing \(name) in \(env.source.path); run scripts/build.sh, then `sudo ./dist/headless install`")
        }
        if env.source.resolvingSymlinksInPath().standardizedFileURL.path == dir.resolvingSymlinksInPath().standardizedFileURL.path {
            throw .failed("install runs from the build output, not the installed copy: `sudo ./dist/headless install`")
        }

        do {
            // 1. Program files. Only these are replaced; state.json and ledger.json stay.
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try setMode(dir, 0o755)
            for name in items {
                let dst = dir.appendingPathComponent(name)
                try replace(dst, with: env.source.appendingPathComponent(name))
                try ownRoot(dst)
            }
            try ownRoot(dir, recursive: false)
            let app = dir.appendingPathComponent(InstallPaths.agentApp).path
            guard env.run(Self.codesign, ["--verify", "--deep", "--strict", app])?.status == 0 else {
                throw CLIFailure.failed("the copied \(InstallPaths.agentApp) does not pass `codesign --verify`; rebuild with scripts/build.sh")
            }
            out("Installed to \(InstallPaths.directory)")

            // 2. Owner.
            let ownerURL = at(InstallPaths.ownerFile)
            try OwnerFile.write(uid: owner, to: ownerURL)
            try ownRoot(ownerURL)
            out("Owner: \(Self.userName(owner)) (uid \(owner))")

            // 3. launchd plists: launchd refuses ones that are not root:wheel 0644.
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
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: dir.appendingPathComponent("headless").path)
            out("Linked \(InstallPaths.link)")
        } catch let failure as CLIFailure {
            throw failure
        } catch {
            throw .failed("install failed: \(error.localizedDescription)")
        }

        // 5. Application firewall: allow headlessd, so a prompt nobody can answer on a headless Mac never
        // blocks the web console port. Harmless when the firewall is off; a failure only warns.
        allowThroughFirewall(at(InstallPaths.directory).appendingPathComponent("headlessd").path)

        // 6. Jobs. A reinstall boots out the running job first so bootstrap does not fail as already loaded.
        let daemon = load(domain: "system", label: InstallPaths.daemonLabel, plist: at(InstallPaths.daemonPlist))
        guard daemon.ok else {
            throw .failed("could not load \(InstallPaths.daemonLabel): \(daemon.detail)")
        }
        out("Loaded \(InstallPaths.daemonLabel)")
        let agent = load(domain: "gui/\(owner)", label: InstallPaths.agentLabel, plist: at(InstallPaths.agentPlist))
        if agent.ok {
            out("Loaded \(InstallPaths.agentLabel)")
        } else {
            // Over SSH with nobody logged in there is no GUI session yet; launchd starts the agent at login.
            err("Note: \(InstallPaths.agentLabel) starts at the Owner's next login (\(agent.detail))")
        }
        out("Next: run `headless check`.")
    }

    /// `socketfilterfw --add` then `--unblockapp` for `path`.
    private func allowThroughFirewall(_ path: String) {
        for args in [["--add", path], ["--unblockapp", path]] {
            guard let r = env.run(Self.socketfilterfw, args), r.status == 0 else {
                err("Note: could not add headlessd to the application firewall's allowed list; "
                    + "allow it in System Settings > Network > Firewall if the web console is blocked")
                return
            }
        }
        out("Allowed headlessd through the application firewall")
    }

    /// `launchctl bootout` (ignored when not loaded), then `bootstrap`, retried briefly while
    /// the old job is still going away.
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

    /// root:wheel on `url` and, for a directory, everything under it.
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
