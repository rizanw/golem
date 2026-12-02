import ArgumentParser
import GolemCore

struct Protect: GolemCommand {
    static let configuration = CommandConfiguration(abstract: "Enable or disable one protection.")

    @Argument(help: "The protection: display, input or mic.")
    var protection: Protection

    @Argument(help: "on or off.")
    var state: Switch

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        let summary = "\(StatusText.label(protection)) protection: \(state.isOn ? "enabled" : "disabled")"
        try CLI.command(.setProtection(protection, state.isOn), summary: summary, env: env)
    }
}
