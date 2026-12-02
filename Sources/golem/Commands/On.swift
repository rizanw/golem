import ArgumentParser
import GolemCore

struct On: GolemCommand {
    static let configuration = CommandConfiguration(abstract: "Turn headless mode on.")

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        try CLI.command(.setMode(true), summary: "Headless mode: on", env: env)
    }
}
