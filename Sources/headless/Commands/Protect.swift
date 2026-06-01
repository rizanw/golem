import ArgumentParser
import HeadlessCore

/// `headless protect <display|input|mic> <on|off>`.
struct Protect: HeadlessCommand {
    static let configuration = CommandConfiguration(abstract: "Enable or disable one Protection.")

    @Argument(help: "The Protection: display, input or mic.")
    var protection: Protection

    @Argument(help: "on or off.")
    var state: Switch

    func execute(_ env: CLIEnv) throws(CLIFailure) {
        let summary = "\(StatusText.label(protection)) protection: \(state.isOn ? "enabled" : "disabled")"
        try CLI.command(.setProtection(protection, state.isOn), summary: summary, env: env)
    }
}
