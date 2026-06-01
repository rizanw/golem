import ArgumentParser
import HeadlessCore

/// `headless on`.
struct On: HeadlessCommand {
    static let configuration = CommandConfiguration(abstract: "Turn Headless_Mode on.")

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try CLI.command(.setMode(true), summary: "Headless mode: on", env: env)
    }
}
