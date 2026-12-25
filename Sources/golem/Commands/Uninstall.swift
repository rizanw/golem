import ArgumentParser
import Foundation
import GolemCore
import GolemSystem

/// `sudo golem uninstall [--yes] [--purge]`. Turns headless mode off through the daemon, so changed system
/// settings and device state are restored exactly as `golem off` would restore them, starting the daemon first
/// if it is down. Then it unloads both launchd jobs, removes our `tailscale serve` handler, clears the pf anchor and deletes the programs, plists and
/// link. The owner's settings and logs are kept unless `--purge` is given. It needs nothing from Homebrew,
/// so it still works after `brew uninstall`.
struct Uninstall: GolemCommand {
    static let configuration = CommandConfiguration(
        abstract: "Turn headless mode off and remove Golem (run with sudo).",
        discussion: ObtainText.paths
    )

    @Flag(name: .long, help: "Confirm the sleep warning without being asked.")
    var yes = false

    @Flag(name: .long, help: "Also delete configuration, logs and web console data.")
    var purge = false

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try Uninstaller(env: env, yes: yes, purge: purge).run()
    }
}

struct Uninstaller {
    static let pfctl = PacketFilter.pfctl
    /// Number of 0.5 s polls when waiting. 15 s covers launchd's 10 s restart throttle plus the agent's 2 s reconnect.
    static let polls = 30

    let env: CLIEnv
    let yes: Bool
    var purge = false
    var ins: InstallEnv { env.install }

    func at(_ path: String) -> URL {
        ins.root.appendingPathComponent(String(path.drop(while: { $0 == "/" })))
    }

    private var dir: URL { at(InstallPaths.directory) }

    func run() throws(CLIFailure) {
        guard ins.euid == 0 else { throw .failed(Installer.notRoot) }

        // 1. Make sure the daemon is running, so headless mode is turned off the same way `golem off` does it.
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

        // 2. Turn headless mode off, with the same `--yes`, prompt and exit-code-4 behaviour as `golem off`.
        if daemonReachable() {
            let report = try Confirm.send(.setMode(false), yes: yes, env: env)
            env.out("Headless mode: off")
            for name in report.leftUnchanged {
                env.out("Left unchanged (changed by hand): \(name)")
            }
            try waitForDeviceRestore()
        }

        // 3. Unload the jobs. The agent goes first, so it is not left trying to reconnect to a daemon that is gone.
        let owner = OwnerFile.read(at(InstallPaths.ownerFile))
            ?? ins.environment["SUDO_UID"].flatMap { UInt32($0) }
        if let owner {
            _ = ins.run(Installer.launchctl, ["bootout", "gui/\(owner)/\(InstallPaths.agentLabel)"])
        }
        _ = ins.run(Installer.launchctl, ["bootout", "system/\(InstallPaths.daemonLabel)"])

        // 4. Take down the web console's Tailscale address, now that no daemon is left to publish it again.
        closeServe(owner: owner)

        // 5. Clear the pf anchor, now that the daemon is gone and cannot reload it. pf keeps anchor rules in
        // memory, so leaving them would keep tailnet SSH blocked until the next restart.
        let flush = ins.run(Self.pfctl, ["-a", pfAnchor, "-F", "rules"])
        if flush?.status != 0 {
            env.err("Warning: could not clear the pf anchor \(pfAnchor); it stays loaded until restart.\n"
                    + "Clear it with: sudo pfctl -a \(pfAnchor) -F rules")
        }

        // 6. Delete the files.
        var failures: [String] = []
        // Always the fixed socket directory: a GOLEM_SOCKET override must never point removal elsewhere.
        let socketDir = URL(fileURLWithPath: IPCClient.defaultPath).deletingLastPathComponent().path
        let fm = FileManager.default
        func present(_ path: String) -> Bool {
            let url = at(path)
            return (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil || fm.fileExists(atPath: url.path)
        }
        let data = purge ? [InstallPaths.directory, InstallPaths.logFile] : InstallPaths.programs
        for path in [InstallPaths.link, InstallPaths.agentPlist, InstallPaths.daemonPlist, socketDir] + data {
            guard present(path) else { continue }
            do { try fm.removeItem(at: at(path)) } catch { failures.append("\(path): \(error.localizedDescription)") }
        }
        guard failures.isEmpty else {
            throw .failed("could not remove:\n" + failures.joined(separator: "\n"))
        }
        env.out("Removed Golem.")
        let kept = purge ? [] : InstallPaths.ownerData.filter(present)
        if !kept.isEmpty {
            env.out("Kept your settings and logs in:")
            for path in kept { env.out("  \(path)") }
            // `golem` itself is gone now, so the owner has to delete these by hand.
            env.out("To delete them: sudo rm -rf \"\(InstallPaths.directory)\" \(InstallPaths.logFile)")
        }
    }

    /// Removes the :443 handler only when it is ours; another app's is left alone. Never stops the uninstall:
    /// a failure, or an unreadable serve config while remote access was on, only prints a warning.
    private func closeServe(owner: UInt32?) {
        guard let tailscale = ins.tailscale?(owner) else { return }
        let facts = tailscale.facts()
        guard facts.installed else { return }
        switch facts.serve {
        case .ours:
            do { try tailscale.closeServe() } catch { warnServeLeft() }
        case nil where remoteAccessWasOn():
            warnServeLeft()
        case nil, .absent, .foreign:
            break
        }
    }

    private func warnServeLeft() {
        env.err("Warning: could not remove the web console's Tailscale address.\n"
                + "If `tailscale serve status` shows a proxy to 127.0.0.1:\(webConsolePort), remove it with: "
                + "sudo tailscale serve --https=443 off")
    }

    private func remoteAccessWasOn() -> Bool {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
              let s = try? State.decode(data) else { return false }
        return s.remoteAccess
    }

    private func daemonReachable() -> Bool {
        (try? IPCClient(path: env.socketPath)) != nil
    }

    /// Starts the daemon with `kickstart`, or loads it with `bootstrap` when launchd does not know the job.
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

    /// The protections whose device snapshots are still in `state.json`, meaning the agent has not restored them yet.
    private func pendingSnapshots() -> [Protection] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("state.json")),
              let s = try? State.decode(data) else { return [] }
        return s.deviceSnapshots.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// Waits for the agent to restore the devices after the daemon tells it headless mode is off. Removing the
    /// agent before that would leave the screen dark or the mic muted. If it does not finish in time, the agent
    /// is restarted once before giving up.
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
