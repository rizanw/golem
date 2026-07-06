import ArgumentParser
import HeadlessCore

/// `headless remote on|off [--yes]`.
struct Remote: HeadlessCommand {
    static let configuration = CommandConfiguration(abstract: "Turn Remote_Access on or off.")

    @Argument(help: "on or off.")
    var state: Switch

    @Flag(name: .long, help: "Confirm the warning for `off` without being asked.")
    var yes = false

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try CLI.command(.setRemoteAccess(state.isOn), summary: "Remote access: \(state.rawValue)", yes: yes, env: env)
    }
}
