import ArgumentParser
import GolemCore

/// `golem off [--yes]`.
struct Off: GolemCommand {
    static let configuration = CommandConfiguration(abstract: "Turn Headless_Mode off.")

    @Flag(name: .long, help: "Confirm the sleep warning without being asked.")
    var yes = false

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try CLI.command(.setMode(false), summary: "Headless mode: off", yes: yes, env: env)
    }
}
