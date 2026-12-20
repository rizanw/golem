import ArgumentParser
import Foundation
import GolemCore
import GolemSystem

/// `sudo golem uninstall [--yes]`. Turns headless mode off through the daemon, so changed settings and
/// device snapshots are restored on the same path as `golem off`. Then it boots out both jobs, clears the
/// pf anchor and deletes the files, the link and the state. A daemon that is down is started first.
struct Uninstall: GolemCommand {
    static let configuration = CommandConfiguration(
        abstract: "Turn headless mode off and remove Golem (run with sudo).",
        discussion: ObtainText.paths
    )

    @Flag(name: .long, help: "Confirm the sleep warning without being asked.")
    var yes = false

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try Uninstaller(env: env, yes: yes).run()
    }
}

struct Uninstaller {
    static let logFile = "/var/log/golemd.log"
    static let pfctl = PacketFilter.pfctl
    /// Polls of 0.5 s: 15 s covers launchd's 10 s throttle plus the agent's 2 s reconnect.
    static let polls = 30

    let env: CLIEnv
    let yes: Bool
    var ins: InstallEnv { env.install }

    func at(_ path: String) -> URL {
        ins.root.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
    }

    private var dir: URL { at(InstallPaths.directory) }

    func run() throws(CLIFailure) {
        guard ins.euid == 0 else { throw .failed(Installer.notRoot) }

        // 1. A running daemon, so headless mode goes off on the same path as `golem off`.
        if !daemonReachable() {
            startDaemon()
            if !waitFor({ daemonReachable() }) {
                guard nothingToRestore() else {
                    throw .failed("could not start golemd, so nothing was restored or removed.\n"
                                  + "Run `golem check`, then try again.")
                }
                env.out("golemd is not running; nothing to restore")
            }
        }

        // 2. Off, under the same `--yes` / prompt / exit-4 rules as `golem off`.
        if daemonReachable() {
            let report = try Confirm.send(.setMode(false), yes: yes, env: env)
            env.out("Headless mode: off")
            for name in report.leftUnchanged {
                env.out("Left unchanged (changed by hand): \(name)")
            }
            try waitForDeviceRestore()
        }

        // 3. Jobs, then files. The agent first, so it is not left reconnecting to a vanished daemon.
        let owner = OwnerFile.read(at(InstallPaths.ownerFile))
            ?? ins.environment["SUDO_UID"].flatMap { UInt32($0) }
        if let owner {
            _ = ins.run(Installer.launchctl, ["bootout", "gui/\(owner)/\(InstallPaths.agentLabel)"])
        }
        _ = ins.run(Installer.launchctl, ["bootout", "system/\(InstallPaths.daemonLabel)"])

        // 4. The pf anchor, after the daemon is gone so nothing reloads it. pf keeps anchor rules in
        // memory, so with remote access closed, tailnet SSH would stay blocked until the next restart.
        let flush = ins.run(Self.pfctl, ["-a", pfAnchor, "-F", "rules"])
        if flush?.status != 0 {
            env.err("Warning: could not clear the pf anchor \(pfAnchor); it stays loaded until restart.\n"
                    + "Clear it with: sudo pfctl -a \(pfAnchor) -F rules")
        }

        var failures: [String] = []
        // Always the fixed socket directory: a GOLEM_SOCKET override must never point removal elsewhere.
        let socketDir = URL(fileURLWithPath: IPCClient.defaultPath).deletingLastPathComponent().path
        for path in [InstallPaths.link, InstallPaths.agentPlist, InstallPaths.daemonPlist, InstallPaths.directory, Self.logFile, socketDir] {
            let url = at(path)
            let fm = FileManager.default
            guard (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil || fm.fileExists(atPath: url.path) else { continue }
            do { try fm.removeItem(at: url) } catch { failures.append("\(path): \(error.localizedDescription)") }
        }
        guard failures.isEmpty else {
            throw .failed("could not remove:\n" + failures.joined(separator: "\n"))
        }
        env.out("Removed Golem.")
    }

    private func daemonReachable() -> Bool {
        (try? IPCClient(path: env.socketPath)) != nil
    }

    /// `kickstart` a loaded job; `bootstrap` it when launchd does not know it.
    private func startDaemon() {
        let kick = ins.run(Installer.launchctl, ["kickstart", "system/\(InstallPaths.daemonLabel)"])
        let plist = at(InstallPaths.daemonPlist)
        if kick?.status != 0, FileManager.default.fileExists(atPath: plist.path) {
            _ = ins.run(Installer.launchctl, ["bootstrap", "system", plist.path])
        }
    }

    private func waitFor(_ done: () -> Bool) -> Bool {
        for i in 0..<Self.polls {
            if done() { return true }
            if i < Self.polls - 1 { ins.pause(0.5) }
        }
        return done()
    }

    /// The protections whose device snapshots are still in `state.json`, i.e. not yet restored by the agent.
    private func pendingSnapshots() -> [Protection] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
              let s = try? State.decode(data) else { return [] }
        return s.deviceSnapshots.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// The agent restores the devices after the daemon pushes the off state. Removing it first would leave
    /// the screen dark or the mic muted, so wait; kick the agent once if it is not coming back by itself.
    private func waitForDeviceRestore() throws(CLIFailure) {
        if waitFor({ pendingSnapshots().isEmpty }) { return }
        if let owner = OwnerFile.read(at(InstallPaths.ownerFile)) {
            _ = ins.run(Installer.launchctl, ["kickstart", "gui/\(owner)/\(InstallPaths.agentLabel)"])
            if waitFor({ pendingSnapshots().isEmpty }) { return }
        }
        let names = pendingSnapshots().map(\.rawValue).joined(separator: ", ")
        throw .failed("the agent did not restore: \(names). Nothing was removed.\n"
                      + "Log in as the owner (or check `golem status`), then run uninstall again.")
    }

    /// True when a dead daemon has nothing left to put back: no ledger entries, no snapshots, mode off.
    private func nothingToRestore() -> Bool {
        if let data = try? Data(contentsOf: dir.appendingPathComponent("ledger.json")),
           let ledger = try? JSONDecoder().decode([LedgerEntry].self, from: data), !ledger.isEmpty {
            return false
        }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")) else { return true }
        guard let s = try? State.decode(data) else { return false }
        return !s.headlessMode && s.deviceSnapshots.isEmpty
    }
}
